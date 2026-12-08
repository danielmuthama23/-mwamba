# MwambaEscrow: escrow, dispute resolution and community savings on Gno.land

Mwamba is Swahili for "rock". Money held by MwambaEscrow only moves along paths the code allows.

## Problem
Freelancers get stiffed after delivering; clients pay upfront and get nothing. Savings groups (chamas) run on WhatsApp and trust. Both need money that moves only by rule, plus an honest tiebreaker.

## Architecture
| Package | Role |
|---|---|
| `p/mwamba/escrowcore` | Pure logic: milestone state machine, quorum/tally, split maths, accounting ledger (reused by vault **and** chama) |
| `r/mwamba/vault` | Custody: agreements, per-milestone lifecycle, release, refund, audit trail |
| `r/mwamba/arbiter` | Staked arbitrator pool, panel selection, voting, finalisation; only realm allowed to resolve vault disputes (`cur.Previous().PkgPath()` check) |
| `r/mwamba/chama` | Goal-based group savings with vote-gated withdrawals |
| `r/mwamba/market` | Freelance marketplace that integrates the vault with zero custody: verifies agreement on-chain, awards reputation only from vault state |
| `frontend/index.html` | Adena wallet dashboard + live `Render()` reader |

## What makes it different
1. **Per-milestone lifecycle**: a dispute on milestone 2 never freezes milestone 3.
2. **Silent-party protection both ways**: `AutoRelease` after a 7-day review window protects freelancers; `TimeoutRefund` protects buyers (only never-submitted milestones).
3. **Arbitration with a threat model**: staked pool (sybil cost), parties excluded from their own panel, parties cannot pick arbitrators, one vote each, deadline, strikes for non-voters, 50/50 fallback if no quorum.
4. **Real composability**: `market` consumes the vault via `Summary`/`AllReleased`; any realm can do the same.
5. **Provable solvency**: `Ledger` enforces `Deposited = Released + Refunded + Fees + Held` on every mutation; `vault.SolvencyOK()` compares it to the realm's actual balance.
6. **State-first payouts**: state flips before coins move, so no double release/refund.

## Milestone lifecycle
`Created → Funded → InProgress → Submitted → Approved → Released`
`Submitted → Disputed → Resolved → Released | Refunded | PartiallyReleased`; also `Cancelled`, `Refunded` (timeout).

## Demo script (testnet)
1. 3 wallets register as arbitrators (`arbiter.RegisterArbitrator`, 1 GNOT each) plus buyer and freelancer wallets.
2. Market: freelancer `SetProfile` → client `PostJob` → freelancer `Propose` → client `Award`.
3. Client `vault.CreateAgreement(..., ref="market:1")` → `Fund` → market `LinkEscrow`.
4. Freelancer `StartMilestone` → `SubmitMilestone`. Buyer approves milestone 0 (happy path). On milestone 1 the buyer rejects by `arbiter.OpenDispute`.
5. Arbitrators `Vote`; anyone `Finalize`; vault pays out. `market.Complete` after all milestones settle.
6. Show `vault` Render: audit trail with tx references; call `SolvencyOK()`.

## Deploy
```
gnokey maketx addpkg -pkgdir p/escrowcore -pkgpath gno.land/p/mwamba/escrowcore ...
# order: escrowcore, vault, arbiter, chama, market
```
Test the core: `gno test ./p/escrowcore -v`.

## Threat model (honest)
- Panel selection uses chain height + ids as seed: not unpredictable against a validator-level adversary; a commit-reveal seed is the next step.
- Stake deters sybils but there is no slashing yet; strikes only bar repeat no-shows.
- Votes are not secret; later voters can see earlier ones (herding). Commit-reveal voting is a listed upgrade.
- Fees are modelled in the ledger but set to 0.
- Native GNOT only; no token integrations by design.

## Status
Written against the current `chain`, `chain/banker`, `chain/runtime/unsafe` and `cur realm` APIs. **Not compiled or run by me**: the sandbox has no Gno toolchain. Chain-specific calls are isolated in each realm's `bank.gno`; expect small import-path fixes on first `gno test`/`addpkg`.

## AI and MCP integration
- **MCP server (`mcp/`)**: `cd mcp && npm i && node server.mjs`. Tools: `read_realm`, `get_agreement`, `check_solvency`, `prepare_transaction` (returns gnokey/Adena payloads, never signs); prompt: `review_dispute`. Env: `GNO_RPC`, `GNO_CHAIN_ID`, `GNO_NS`.
  Claude Desktop config: `{"mcpServers":{"mwamba":{"command":"node","args":["/path/to/mwamba/mcp/server.mjs"]}}}`
- **AI dispute advisor** (frontend tab): Claude reads the live agreement from chain and recommends Release/Refund/Split. Advisory only; arbitrators still vote on-chain.
- **3D frontend**: three.js scene where milestone slabs change colour and slide away on release/refund; each tab morphs the scene (escrow stack, arbitrator pillars, chama ring, market tiles).

## Run the frontend (needed for Adena)
`./serve.sh` then open `http://localhost:8080`. Adena does not reliably attach to `file://` pages. In Adena: unlock, select an account, switch to the same network as the Chain ID in "Network settings". Realm paths are `gno.land/r/<namespace>/...`; if you deploy under a different namespace, change the Namespace field and the `gno.land/r/mwamba/...` imports and `ArbiterPath` in the Gno code.
# -mwamba git init git add . git commit -m first commit git branch -M main git remote add origin https://github.com/danielmuthama23/-mwamba.git git push -u origin main
# -mwamba git init git add . git commit -m first commit git branch -M main git remote add origin https://github.com/danielmuthama23/-mwamba.git git push -u origin main
# -mwamba
