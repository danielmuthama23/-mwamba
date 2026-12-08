package arbiter

// All chain-API-specific calls live in this file so a Gno version bump
// only needs edits here.

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

// requireExactSend: caller must be a direct user call that attached exactly `amount` ugnot.
func requireExactSend(amount int64, caller realm) {
	if !caller.IsUserCall() {
		panic("Stake must be a direct user call")
	}
	sent := int64(0)
	for _, c := range unsafe.OriginSend() {
		if c.Denom != "ugnot" {
			panic("only ugnot is accepted, got " + c.Denom)
		}
		sent += c.Amount
	}
	if sent != amount {
		panic(ufmt.Sprintf("must send exactly %d ugnot (sent %d)", amount, sent))
	}
}

func payout(to address, amt int64) {
	if amt <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend)
	b.SendCoins(unsafe.CurrentRealm().Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amt)))
}

// RealmBalance lets anyone verify solvency: it must be >= sum of every agreement's Held.
func RealmBalance() int64 {
	b := banker.NewBanker(banker.BankerTypeReadonly)
	return b.GetCoins(unsafe.CurrentRealm().Address()).AmountOf("ugnot")
}
