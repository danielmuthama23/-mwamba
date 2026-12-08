// Package escrowcore holds the pure, reusable logic behind MwambaEscrow:
// milestone state machine, quorum/tally rules, split maths and the
// accounting ledger. It stores nothing; realms own the state.
package escrowcore

type State uint8

const (
	Created State = iota
	Funded
	InProgress
	Submitted
	Approved
	Released
	Disputed
	Resolved
	Refunded
	PartiallyReleased
	Cancelled
)

var names = []string{"Created", "Funded", "InProgress", "Submitted", "Approved", "Released",
	"Disputed", "Resolved", "Refunded", "PartiallyReleased", "Cancelled"}

func (s State) String() string {
	if int(s) < len(names) {
		return names[s]
	}
	return "Unknown"
}

func (s State) IsTerminal() bool {
	return s == Released || s == Refunded || s == PartiallyReleased || s == Cancelled
}

// CanTransition is the single source of truth for legal milestone moves.
func CanTransition(from, to State) bool {
	switch from {
	case Created:
		return to == Funded || to == Cancelled
	case Funded:
		return to == InProgress || to == Refunded
	case InProgress:
		return to == Submitted || to == Refunded
	case Submitted:
		return to == Approved || to == Disputed || to == Released // Released = auto-release after review window
	case Approved:
		return to == Released
	case Disputed:
		return to == Resolved
	case Resolved:
		return to == Released || to == Refunded || to == PartiallyReleased
	}
	return false
}

// ---- Arbitration rules ----

type Decision uint8

const (
	None Decision = iota
	Release
	Refund
	Split
)

const BpsDenom = int64(10000)

type Vote struct {
	Decision Decision
	BuyerBps int64 // buyer's share when Decision == Split
}

type Outcome struct {
	Decision Decision
	BuyerBps int64 // buyer's share in basis points (Release=0, Refund=10000)
	Fallback bool  // true when no quorum was reached
}

// Quorum is a strict majority of the panel.
func Quorum(panel int) int { return panel/2 + 1 }

// Tally decides whether a dispute can be finalised.
// ready=false means keep waiting for votes.
func Tally(votes []Vote, panel int, expired bool) (Outcome, bool) {
	fallback := Outcome{Decision: Split, BuyerBps: BpsDenom / 2, Fallback: true}
	if panel == 0 {
		return fallback, expired
	}
	q := Quorum(panel)
	var counts [4]int
	var splitSum int64
	for _, v := range votes {
		if v.Decision < Release || v.Decision > Split {
			continue
		}
		counts[v.Decision]++
		if v.Decision == Split {
			splitSum += v.BuyerBps
		}
	}
	if counts[Release] >= q {
		return Outcome{Decision: Release, BuyerBps: 0}, true
	}
	if counts[Refund] >= q {
		return Outcome{Decision: Refund, BuyerBps: BpsDenom}, true
	}
	if counts[Split] >= q {
		return Outcome{Decision: Split, BuyerBps: splitSum / int64(counts[Split])}, true
	}
	if expired || len(votes) >= panel {
		return fallback, true
	}
	return Outcome{}, false
}

// SplitAmounts divides amount; the freelancer gets the remainder so nothing is lost to rounding.
func SplitAmounts(amount, buyerBps int64) (toBuyer, toFreelancer int64) {
	if buyerBps < 0 {
		buyerBps = 0
	}
	if buyerBps > BpsDenom {
		buyerBps = BpsDenom
	}
	toBuyer = amount * buyerBps / BpsDenom
	return toBuyer, amount - toBuyer
}

func Fee(amount, feeBps int64) int64 { return amount * feeBps / BpsDenom }

// ---- Accounting ----

// Ledger enforces: Deposited == Released + Refunded + Fees + Held.
type Ledger struct {
	Deposited, Released, Refunded, Fees, Held int64
}

func (l *Ledger) Deposit(n int64) {
	if n <= 0 {
		panic("deposit must be positive")
	}
	l.Deposited += n
	l.Held += n
	l.mustHold()
}

func (l *Ledger) take(n int64) {
	if n < 0 || n > l.Held {
		panic("insufficient escrow balance")
	}
	l.Held -= n
}

// Release pays net to the payee and fee to the treasury.
func (l *Ledger) Release(net, fee int64) {
	l.take(net + fee)
	l.Released += net
	l.Fees += fee
	l.mustHold()
}

func (l *Ledger) Refund(n int64) {
	l.take(n)
	l.Refunded += n
	l.mustHold()
}

func (l *Ledger) Check() bool {
	return l.Held >= 0 && l.Deposited == l.Released+l.Refunded+l.Fees+l.Held
}

func (l *Ledger) mustHold() {
	if !l.Check() {
		panic("ledger invariant violated")
	}
}
