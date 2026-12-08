// Package arbiter runs disputes for the vault: staked arbitrator pool,
// conflict-free panel selection, one-vote-each, deadlines and a no-quorum fallback.
package arbiter

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/p/mwamba/escrowcore"
	"gno.land/r/mwamba/vault"
)

const (
	MinStake   = int64(1_000_000) // 1 GNOT: raises the cost of sybil arbitrators
	PanelSize  = 3
	VotingTime = int64(3 * 24 * 3600)
	MaxStrikes = 3
)

type Arbitrator struct {
	Addr      address
	Stake     int64
	Strikes   int // missed votes
	Cases     int
	Active    int
	Withdrawn bool
}

type CastVote struct {
	Voter address
	escrowcore.Vote
}

type Dispute struct {
	ID       uint64
	EscrowID uint64
	Index    int
	Opener   address
	Reason   string
	Panel    []address
	Votes    []CastVote
	Deadline int64
	Done     bool
	Result   string
}

var (
	pool     []*Arbitrator
	disputes []*Dispute
)

func now() int64 { return time.Now().Unix() }

func find(a address) *Arbitrator {
	for _, x := range pool {
		if x.Addr == a {
			return x
		}
	}
	return nil
}

func RegisterArbitrator(cur realm) {
	who := cur.Previous().Address()
	if find(who) != nil {
		panic("already registered")
	}
	requireExactSend(MinStake, cur.Previous())
	pool = append(pool, &Arbitrator{Addr: who, Stake: MinStake})
	chain.Emit("ARBITRATOR_REGISTERED", "addr", string(who))
}

func WithdrawStake(cur realm) {
	a := find(cur.Previous().Address())
	if a == nil || a.Withdrawn || a.Active > 0 {
		panic("not registered, already withdrawn, or still on an open case")
	}
	a.Withdrawn = true
	s := a.Stake
	a.Stake = 0
	payout(a.Addr, s)
}

// OpenDispute: either party, while the milestone is Submitted.
func OpenDispute(cur realm, escrowID uint64, idx int, reason string) uint64 {
	opener := cur.Previous().Address()
	buyer, free := vault.Parties(escrowID)
	if opener != buyer && opener != free {
		panic("only a party may open a dispute")
	}
	if len(reason) == 0 || len(reason) > 500 {
		panic("reason required, max 500 chars")
	}
	d := &Dispute{ID: uint64(len(disputes) + 1), EscrowID: escrowID, Index: idx, Opener: opener,
		Reason: reason, Deadline: now() + VotingTime}
	d.Panel = selectPanel(buyer, free, d.ID, escrowID)
	for _, p := range d.Panel {
		find(p).Active++
	}
	vault.MarkDisputed(cross, escrowID, idx, opener, reason) // reverts unless milestone is Submitted
	disputes = append(disputes, d)
	chain.Emit("DISPUTE_PANEL", "dispute", strconv.Itoa(int(d.ID)), "panel", strconv.Itoa(len(d.Panel)))
	return d.ID
}

// selectPanel: excludes both parties and struck-out arbitrators; pseudo-random from chain height + ids.
// Parties cannot choose arbitrators. See README "Threat model" for residual risks.
func selectPanel(buyer, free address, did, eid uint64) []address {
	var elig []*Arbitrator
	for _, a := range pool {
		if !a.Withdrawn && a.Strikes < MaxStrikes && a.Addr != buyer && a.Addr != free {
			elig = append(elig, a)
		}
	}
	seed := sha256.Sum256([]byte(strconv.FormatInt(runtime.ChainHeight(), 10) + ":" +
		strconv.Itoa(int(did)) + ":" + strconv.Itoa(int(eid))))
	var panel []address
	for i := 0; i < PanelSize && len(elig) > 0; i++ {
		r := (int(seed[i])<<8 | int(seed[i+8])) % len(elig)
		panel = append(panel, elig[r].Addr)
		elig = append(elig[:r], elig[r+1:]...)
	}
	return panel
}

func getDispute(id uint64) *Dispute {
	if id == 0 || int(id) > len(disputes) {
		panic("unknown dispute")
	}
	return disputes[id-1]
}

// Vote: decision 1=Release (freelancer), 2=Refund (buyer), 3=Split (buyerBps = buyer's share, 0..10000).
func Vote(cur realm, did uint64, decision int, buyerBps int64) {
	d := getDispute(did)
	who := cur.Previous().Address()
	if d.Done || now() > d.Deadline {
		panic("voting closed")
	}
	onPanel := false
	for _, p := range d.Panel {
		if p == who {
			onPanel = true
		}
	}
	if !onPanel {
		panic("not on this panel")
	}
	for _, v := range d.Votes {
		if v.Voter == who {
			panic("already voted")
		}
	}
	if decision < 1 || decision > 3 || buyerBps < 0 || buyerBps > escrowcore.BpsDenom {
		panic("invalid vote")
	}
	d.Votes = append(d.Votes, CastVote{who, escrowcore.Vote{Decision: escrowcore.Decision(decision), BuyerBps: buyerBps}})
	chain.Emit("ARBITRATOR_VOTED", "dispute", strconv.Itoa(int(did)))
}

// Finalize: anyone may call once the outcome is decisive, all voted, or the deadline passed.
func Finalize(cur realm, did uint64) {
	d := getDispute(did)
	if d.Done {
		panic("already finalised")
	}
	votes := make([]escrowcore.Vote, len(d.Votes))
	for i, v := range d.Votes {
		votes[i] = v.Vote
	}
	out, ready := escrowcore.Tally(votes, len(d.Panel), now() > d.Deadline)
	if !ready {
		panic("not decisive yet")
	}
	d.Done = true // mark first: no double execution
	for _, p := range d.Panel {
		a := find(p)
		a.Active--
		a.Cases++
		voted := false
		for _, v := range d.Votes {
			if v.Voter == p {
				voted = true
			}
		}
		if !voted {
			a.Strikes++
		}
	}
	d.Result = "buyerBps=" + strconv.FormatInt(out.BuyerBps, 10)
	if out.Fallback {
		d.Result += " (no quorum: 50/50 fallback)"
	}
	vault.ApplyResolution(cross, d.EscrowID, d.Index, out.BuyerBps)
}

func Render(path string) string {
	out := "# MwambaEscrow Arbiter\n\nArbitrators: " + strconv.Itoa(len(pool)) + " | Disputes: " + strconv.Itoa(len(disputes)) + "\n\n"
	for _, d := range disputes {
		status := "open"
		if d.Done {
			status = "closed " + d.Result
		}
		out += "- Dispute #" + strconv.Itoa(int(d.ID)) + " escrow " + strconv.Itoa(int(d.EscrowID)) + "/" + strconv.Itoa(d.Index) +
			" panel " + strconv.Itoa(len(d.Panel)) + " votes " + strconv.Itoa(len(d.Votes)) + ": " + status + "\n"
	}
	return out
}
