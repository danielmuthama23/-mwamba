package escrowcore

import "testing"

func TestTransitions(t *testing.T) {
	ok := [][2]State{{Created, Funded}, {Funded, InProgress}, {InProgress, Submitted}, {Submitted, Approved},
		{Approved, Released}, {Submitted, Disputed}, {Disputed, Resolved}, {Resolved, PartiallyReleased}, {Funded, Refunded}}
	for _, p := range ok {
		if !CanTransition(p[0], p[1]) {
			t.Fatalf("%s -> %s should be legal", p[0], p[1])
		}
	}
	bad := [][2]State{{Created, Released}, {Funded, Released}, {Released, Refunded}, {Refunded, Released},
		{Submitted, Refunded}, {Disputed, Released}, {Cancelled, Funded}, {Released, Released}, {InProgress, Approved}}
	for _, p := range bad {
		if CanTransition(p[0], p[1]) {
			t.Fatalf("%s -> %s should be illegal (double release/refund guard)", p[0], p[1])
		}
	}
}

func TestTally(t *testing.T) {
	r := Vote{Release, 0}
	f := Vote{Refund, 0}
	s := Vote{Split, 3000}
	if o, ok := Tally([]Vote{r, r}, 3, false); !ok || o.Decision != Release {
		t.Fatal("2/3 release should be decisive")
	}
	if _, ok := Tally([]Vote{r}, 3, false); ok {
		t.Fatal("1/3 must wait")
	}
	if o, ok := Tally([]Vote{r, f, s}, 3, false); !ok || !o.Fallback || o.BuyerBps != 5000 {
		t.Fatal("full disagreement must fall back to 50/50")
	}
	if o, ok := Tally([]Vote{s, s}, 3, false); !ok || o.BuyerBps != 3000 {
		t.Fatal("split average wrong")
	}
	if o, ok := Tally(nil, 3, true); !ok || !o.Fallback {
		t.Fatal("expired without votes must fall back")
	}
	if _, ok := Tally(nil, 0, false); ok {
		t.Fatal("empty panel waits for deadline")
	}
}

func TestSplitNoDust(t *testing.T) {
	b, f := SplitAmounts(1001, 3333)
	if b+f != 1001 {
		t.Fatal("split must conserve funds")
	}
	if b, f = SplitAmounts(500, 99999); b != 500 || f != 0 {
		t.Fatal("bps must clamp")
	}
}

func TestLedgerInvariant(t *testing.T) {
	var l Ledger
	l.Deposit(1000)
	l.Release(400, 10)
	l.Refund(300)
	if !l.Check() || l.Held != 290 {
		t.Fatal("invariant broken")
	}
	defer func() {
		if recover() == nil {
			t.Fatal("overdraw must panic")
		}
	}()
	l.Refund(291)
}
