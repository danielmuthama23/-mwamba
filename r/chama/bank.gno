package chama

// All chain-API-specific calls live in this file so a Gno version bump
// only needs edits here.

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// received: ugnot attached to a direct user call.
func received(caller realm) int64 {
	if !caller.IsUserCall() {
		panic("must be a direct user call")
	}
	sent := int64(0)
	for _, c := range unsafe.OriginSend() {
		if c.Denom != "ugnot" {
			panic("only ugnot is accepted, got " + c.Denom)
		}
		sent += c.Amount
	}
	return sent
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
