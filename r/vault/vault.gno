// Package vault is MwambaEscrow's custody realm: agreements, per-milestone
// lifecycle, releases, refunds. Disputes are delegated to r/mwamba/arbiter.
package vault

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/mwamba/escrowcore"
)

const (
	ReviewWindow = int64(7 * 24 * 3600) // buyer has 7 days to approve/dispute a submission
	ArbiterPath  = "gno.land/r/mwamba/arbiter"
	MaxMilestone = 20
)

type Milestone struct {
	Title       string
	Amount      int64
	State       escrowcore.State
	Evidence    string
	SubmittedAt int64
	Dispute     string
}

type Agreement struct {
	ID         uint64
	Buyer      address
	Freelancer address
	Title      string
	Ref        string // external integration key, e.g. "market:3"
	Total      int64
	Deadline   int64
	Funded     bool
	Cancelled  bool
	Milestones []*Milestone
	Ledger     escrowcore.Ledger
}

var (
	agreements []*Agreement
	audit      []string // on-chain audit trail, newest last
)

func now() int64 { return time.Now().Unix() }

func get(id uint64) *Agreement {
	if id == 0 || int(id) > len(agreements) {
		panic("unknown agreement")
	}
	return agreements[id-1]
}

func ms(a *Agreement, i int) *Milestone {
	if i < 0 || i >= len(a.Milestones) {
		panic("unknown milestone")
	}
	return a.Milestones[i]
}

func move(m *Milestone, to escrowcore.State) {
	if !escrowcore.CanTransition(m.State, to) {
		panic("invalid transition " + m.State.String() + " -> " + to.String())
	}
	m.State = to
}

func log(event string, a *Agreement, idx int, who address, amt int64) {
	audit = append(audit, event+" escrow="+strconv.Itoa(int(a.ID))+" ms="+strconv.Itoa(idx)+
		" by="+string(who)+" amount="+strconv.FormatInt(amt, 10)+" t="+strconv.FormatInt(now(), 10))
	chain.Emit(event, "escrow", strconv.Itoa(int(a.ID)), "milestone", strconv.Itoa(idx))
}

func onlyBuyer(a *Agreement, who address)      { if who != a.Buyer { panic("only buyer") } }
func onlyFreelancer(a *Agreement, who address) { if who != a.Freelancer { panic("only freelancer") } }
func onlyArbiter(cur realm) {
	if cur.Previous().PkgPath() != ArbiterPath {
		panic("only the arbiter realm may call this")
	}
}

// CreateAgreement: titles "Design|Build|Launch", amounts "100000,300000,600000" (ugnot).
func CreateAgreement(cur realm, freelancer address, title, msTitles, msAmounts string, durationDays int64, ref string) uint64 {
	buyer := cur.Previous().Address()
	if freelancer == buyer || !freelancer.IsValid() {
		panic("freelancer must be a different valid address")
	}
	if durationDays < 1 || durationDays > 365 {
		panic("duration must be 1..365 days")
	}
	titles, amts := strings.Split(msTitles, "|"), strings.Split(msAmounts, ",")
	if len(titles) != len(amts) || len(titles) == 0 || len(titles) > MaxMilestone {
		panic("milestone titles and amounts must match (1.." + strconv.Itoa(MaxMilestone) + ")")
	}
	a := &Agreement{ID: uint64(len(agreements) + 1), Buyer: buyer, Freelancer: freelancer, Title: title,
		Ref: ref, Deadline: now() + durationDays*24*3600}
	for i, s := range amts {
		n, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
		if err != nil || n <= 0 {
			panic("bad milestone amount")
		}
		a.Total += n
		a.Milestones = append(a.Milestones, &Milestone{Title: strings.TrimSpace(titles[i]), Amount: n, State: escrowcore.Created})
	}
	agreements = append(agreements, a)
	log("ESCROW_CREATED", a, -1, buyer, a.Total)
	return a.ID
}

// Fund: attach exactly the agreement total in ugnot.
func Fund(cur realm, id uint64) {
	a := get(id)
	who := cur.Previous().Address()
	onlyBuyer(a, who)
	if a.Funded || a.Cancelled {
		panic("already funded or cancelled")
	}
	requireExactSend(a.Total, cur.Previous())
	a.Funded = true
	a.Ledger.Deposit(a.Total)
	for _, m := range a.Milestones {
		move(m, escrowcore.Funded)
	}
	log("FUNDS_DEPOSITED", a, -1, who, a.Total)
}

func Cancel(cur realm, id uint64) {
	a := get(id)
	onlyBuyer(a, cur.Previous().Address())
	if a.Funded || a.Cancelled {
		panic("cannot cancel")
	}
	for _, m := range a.Milestones {
		move(m, escrowcore.Cancelled)
	}
	a.Cancelled = true
	log("ESCROW_CANCELLED", a, -1, a.Buyer, 0)
}

func StartMilestone(cur realm, id uint64, idx int) {
	a := get(id)
	who := cur.Previous().Address()
	onlyFreelancer(a, who)
	if now() > a.Deadline {
		panic("agreement expired")
	}
	move(ms(a, idx), escrowcore.InProgress)
	log("MILESTONE_STARTED", a, idx, who, 0)
}

func SubmitMilestone(cur realm, id uint64, idx int, evidence string) {
	a := get(id)
	who := cur.Previous().Address()
	onlyFreelancer(a, who)
	if now() > a.Deadline {
		panic("agreement expired")
	}
	if len(evidence) == 0 || len(evidence) > 500 {
		panic("evidence (link or hash) required, max 500 chars")
	}
	m := ms(a, idx)
	move(m, escrowcore.Submitted)
	m.Evidence, m.SubmittedAt = evidence, now()
	log("MILESTONE_SUBMITTED", a, idx, who, 0)
}

func ApproveMilestone(cur realm, id uint64, idx int) {
	a := get(id)
	who := cur.Previous().Address()
	onlyBuyer(a, who)
	m := ms(a, idx)
	move(m, escrowcore.Approved)
	log("MILESTONE_APPROVED", a, idx, who, m.Amount)
	release(a, m, idx)
}

// AutoRelease protects freelancers from a silent buyer.
func AutoRelease(cur realm, id uint64, idx int) {
	a := get(id)
	onlyFreelancer(a, cur.Previous().Address())
	m := ms(a, idx)
	if m.State != escrowcore.Submitted || now() <= m.SubmittedAt+ReviewWindow {
		panic("review window still open or nothing submitted")
	}
	release(a, m, idx)
}

// TimeoutRefund returns every never-submitted milestone to the buyer after the deadline.
// Submitted/Disputed milestones stay protected.
func TimeoutRefund(cur realm, id uint64) {
	a := get(id)
	onlyBuyer(a, cur.Previous().Address())
	if now() <= a.Deadline {
		panic("deadline not reached")
	}
	var sum int64
	for i, m := range a.Milestones {
		if m.State == escrowcore.Funded || m.State == escrowcore.InProgress {
			move(m, escrowcore.Refunded)
			sum += m.Amount
			log("FUNDS_REFUNDED", a, i, a.Buyer, m.Amount)
		}
	}
	if sum == 0 {
		panic("nothing to refund")
	}
	a.Ledger.Refund(sum)
	payout(a.Buyer, sum)
}

func release(a *Agreement, m *Milestone, idx int) {
	move(m, escrowcore.Released) // state first: no re-entrancy / double release
	a.Ledger.Release(m.Amount, 0)
	log("FUNDS_RELEASED", a, idx, a.Freelancer, m.Amount)
	payout(a.Freelancer, m.Amount)
}

// ---- Called only by r/mwamba/arbiter ----

func MarkDisputed(cur realm, id uint64, idx int, opener address, reason string) {
	onlyArbiter(cur)
	a := get(id)
	if opener != a.Buyer && opener != a.Freelancer {
		panic("opener is not a party")
	}
	m := ms(a, idx)
	move(m, escrowcore.Disputed)
	m.Dispute = reason
	log("DISPUTE_OPENED", a, idx, opener, m.Amount)
}

func ApplyResolution(cur realm, id uint64, idx int, buyerBps int64) {
	onlyArbiter(cur)
	a := get(id)
	m := ms(a, idx)
	move(m, escrowcore.Resolved)
	toBuyer, toFree := escrowcore.SplitAmounts(m.Amount, buyerBps)
	switch {
	case toBuyer == 0:
		move(m, escrowcore.Released)
	case toFree == 0:
		move(m, escrowcore.Refunded)
	default:
		move(m, escrowcore.PartiallyReleased)
	}
	a.Ledger.Release(toFree, 0)
	a.Ledger.Refund(toBuyer)
	log("DISPUTE_RESOLVED", a, idx, a.Buyer, toBuyer)
	payout(a.Freelancer, toFree)
	payout(a.Buyer, toBuyer)
}

// ---- Read API (used by arbiter, market and the frontend) ----

func Parties(id uint64) (buyer, freelancer address) {
	a := get(id)
	return a.Buyer, a.Freelancer
}

func Summary(id uint64) (buyer, freelancer address, total int64, ref string, funded bool) {
	a := get(id)
	return a.Buyer, a.Freelancer, a.Total, a.Ref, a.Funded
}

func MilestoneInfo(id uint64, idx int) (state string, amount int64) {
	m := ms(get(id), idx)
	return m.State.String(), m.Amount
}

func AllReleased(id uint64) bool {
	for _, m := range get(id).Milestones {
		if m.State != escrowcore.Released && m.State != escrowcore.PartiallyReleased && m.State != escrowcore.Refunded {
			return false
		}
	}
	return true
}

// SolvencyOK: realm balance covers everything still held, and every ledger balances.
func SolvencyOK() bool {
	var held int64
	for _, a := range agreements {
		if !a.Ledger.Check() {
			return false
		}
		held += a.Ledger.Held
	}
	return RealmBalance() >= held
}

func Render(path string) string {
	if path == "" {
		out := "# MwambaEscrow Vault\n\nAgreements: " + strconv.Itoa(len(agreements)) + "\n\n"
		for _, a := range agreements {
			out += "- [#" + strconv.Itoa(int(a.ID)) + " " + a.Title + "](/r/mwamba/vault:" + strconv.Itoa(int(a.ID)) + ") held " +
				strconv.FormatInt(a.Ledger.Held, 10) + " ugnot\n"
		}
		out += "\n## Audit trail\n"
		start := 0
		if len(audit) > 30 {
			start = len(audit) - 30
		}
		for _, e := range audit[start:] {
			out += "- " + e + "\n"
		}
		return out
	}
	id, err := strconv.ParseUint(path, 10, 64)
	if err != nil || id == 0 || int(id) > len(agreements) {
		return "not found"
	}
	a := agreements[id-1]
	out := "# #" + path + " " + a.Title + "\n\nBuyer: " + string(a.Buyer) + "\n\nFreelancer: " + string(a.Freelancer) +
		"\n\nTotal: " + strconv.FormatInt(a.Total, 10) + " ugnot | Held: " + strconv.FormatInt(a.Ledger.Held, 10) +
		" | Released: " + strconv.FormatInt(a.Ledger.Released, 10) + " | Refunded: " + strconv.FormatInt(a.Ledger.Refunded, 10) + "\n\n"
	for i, m := range a.Milestones {
		out += "- **" + strconv.Itoa(i) + ". " + m.Title + "** " + strconv.FormatInt(m.Amount, 10) + " ugnot: " + m.State.String()
		if m.Evidence != "" {
			out += " (evidence: " + m.Evidence + ")"
		}
		out += "\n"
	}
	return out
}
