// Package chama is goal-based community savings: tracked contributions and
// withdrawals that only happen after a member vote.
package chama

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/mwamba/escrowcore"
)

type Member struct {
	Addr        address
	Contributed int64
}

type Contribution struct {
	Who    address
	Amount int64
	At     int64
}

type Proposal struct {
	To       address
	Amount   int64
	Reason   string
	Deadline int64
	Yes, No  []address
	Executed bool
}

type Group struct {
	ID              uint64
	Name            string
	Admin           address
	Goal            int64
	MinContribution int64
	MaxContribution int64 // per transaction
	QuorumPct       int64 // % of members that must vote yes
	Members         []*Member
	History         []Contribution
	Proposals       []*Proposal
	Ledger          escrowcore.Ledger // same invariant as the vault
}

var groups []*Group

func now() int64 { return time.Now().Unix() }

func grp(id uint64) *Group {
	if id == 0 || int(id) > len(groups) {
		panic("unknown group")
	}
	return groups[id-1]
}

func member(g *Group, a address) *Member {
	for _, m := range g.Members {
		if m.Addr == a {
			return m
		}
	}
	return nil
}

func CreateGroup(cur realm, name string, goal, minC, maxC, quorumPct int64) uint64 {
	if goal <= 0 || minC <= 0 || maxC < minC || quorumPct < 51 || quorumPct > 100 {
		panic("invalid parameters (quorum must be 51..100)")
	}
	who := cur.Previous().Address()
	g := &Group{ID: uint64(len(groups) + 1), Name: name, Admin: who, Goal: goal, MinContribution: minC,
		MaxContribution: maxC, QuorumPct: quorumPct, Members: []*Member{{Addr: who}}}
	groups = append(groups, g)
	chain.Emit("CHAMA_CREATED", "group", strconv.Itoa(int(g.ID)))
	return g.ID
}

func AddMember(cur realm, gid uint64, who address) {
	g := grp(gid)
	if cur.Previous().Address() != g.Admin {
		panic("only admin can invite")
	}
	if !who.IsValid() || member(g, who) != nil {
		panic("invalid or existing member")
	}
	g.Members = append(g.Members, &Member{Addr: who})
}

// Contribute: attach ugnot between the group's min and max.
func Contribute(cur realm, gid uint64) {
	g := grp(gid)
	who := cur.Previous().Address()
	m := member(g, who)
	if m == nil {
		panic("not a member")
	}
	amt := received(cur.Previous())
	if amt < g.MinContribution || amt > g.MaxContribution {
		panic("contribution outside configured limits")
	}
	g.Ledger.Deposit(amt)
	m.Contributed += amt
	g.History = append(g.History, Contribution{who, amt, now()})
	chain.Emit("CHAMA_CONTRIBUTION_RECORDED", "group", strconv.Itoa(int(gid)), "amount", strconv.FormatInt(amt, 10))
}

func Propose(cur realm, gid uint64, to address, amount int64, reason string, days int64) int {
	g := grp(gid)
	if member(g, cur.Previous().Address()) == nil {
		panic("not a member")
	}
	if amount <= 0 || amount > g.Ledger.Held || days < 1 || days > 30 || !to.IsValid() {
		panic("invalid proposal (amount must not exceed group funds)")
	}
	g.Proposals = append(g.Proposals, &Proposal{To: to, Amount: amount, Reason: reason, Deadline: now() + days*24*3600})
	return len(g.Proposals) - 1
}

func Vote(cur realm, gid uint64, pid int, yes bool) {
	g := grp(gid)
	who := cur.Previous().Address()
	if member(g, who) == nil {
		panic("not a member")
	}
	if pid < 0 || pid >= len(g.Proposals) {
		panic("unknown proposal")
	}
	p := g.Proposals[pid]
	if p.Executed || now() > p.Deadline {
		panic("voting closed")
	}
	for _, a := range append(append([]address{}, p.Yes...), p.No...) {
		if a == who {
			panic("already voted")
		}
	}
	if yes {
		p.Yes = append(p.Yes, who)
	} else {
		p.No = append(p.No, who)
	}
}

// Execute pays out an approved proposal exactly once.
func Execute(cur realm, gid uint64, pid int) {
	g := grp(gid)
	if member(g, cur.Previous().Address()) == nil {
		panic("not a member")
	}
	if pid < 0 || pid >= len(g.Proposals) {
		panic("unknown proposal")
	}
	p := g.Proposals[pid]
	if p.Executed {
		panic("already executed")
	}
	if int64(len(p.Yes))*100 < int64(len(g.Members))*g.QuorumPct || len(p.Yes) <= len(p.No) {
		panic("quorum not reached")
	}
	p.Executed = true // before paying
	g.Ledger.Release(p.Amount, 0)
	chain.Emit("WITHDRAWAL_APPROVED", "group", strconv.Itoa(int(gid)), "proposal", strconv.Itoa(pid))
	payout(p.To, p.Amount)
}

func Render(path string) string {
	out := "# MwambaEscrow Chama\n\n"
	for _, g := range groups {
		out += "- **#" + strconv.Itoa(int(g.ID)) + " " + g.Name + "**: " + strconv.FormatInt(g.Ledger.Held, 10) + "/" +
			strconv.FormatInt(g.Goal, 10) + " ugnot, " + strconv.Itoa(len(g.Members)) + " members, " +
			strconv.Itoa(len(g.Proposals)) + " proposals\n"
	}
	return out
}
