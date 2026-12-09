# Mwamba Escrow

Mwamba is Swahili for “rock.” Mwamba Escrow is a Gno.land application for milestone-based freelance payments, dispute resolution, and community savings. Funds move only through the transitions allowed by the on-chain code.

## What’s included

- **Escrow** — milestone agreements, funding, submissions, approval, release, refund, and an audit trail.
- **Dispute resolution** — a staked arbitrator pool, selected panels, voting, deadlines, and finalisation.
- **Chama** — group contributions and withdrawals that require a member vote.
- **Market** — job listings and proposals that link completed work to escrow state.
- **Advisor** — an optional AI summary of an agreement and dispute. Its recommendation is advisory; arbitrators make the on-chain decision.
- **MCP server** — read-only chain queries and unsigned transaction preparation for MCP clients.

## How escrow works

Milestones progress through `Created → Funded → InProgress → Submitted → Approved → Released`. A submitted milestone can instead be disputed and resolved as released, refunded, or partially released. Each milestone has its own state, so a dispute does not freeze unrelated milestones.

`AutoRelease` lets a freelancer receive payment after the review window. `TimeoutRefund` lets a buyer reclaim funds for milestones that were never submitted. The ledger tracks deposits, releases, refunds, fees, and held funds; the vault also exposes `SolvencyOK()` to compare ledger totals with its realm balance.

## Project layout

| Path | Purpose |
| --- | --- |
| `p/escrowcore/` | Shared milestone state machine, arbitration tally, split calculations, and accounting ledger |
| `r/vault/` | Escrow agreements, milestone actions, payouts, audit records, and solvency checks |
| `r/arbiter/` | Arbitrator registration, panel selection, voting, and dispute finalisation |
| `r/chama/` | Group membership, contributions, proposals, votes, and withdrawals |
| `r/market/` | Profiles, job listings, proposals, escrow links, and completion checks |
| `frontend/` | Three.js dashboard and Adena wallet interface |
| `mcp/` | MCP server for live realm reads and unsigned transaction payloads |
| `assets/screenshots/` | Screenshots embedded below |

## Screenshots

These are all four screenshots currently included in `assets/screenshots/`. Their captions reflect the tab shown in each image.

### Escrow

![Mwamba Escrow screen](assets/screenshots/escrow.png)

### Dispute

![Mwamba Dispute screen](assets/screenshots/dispute.png)

### Chama

![Mwamba Chama screen](assets/screenshots/chama.png)

### Advisor

![Mwamba Advisor screen](assets/screenshots/advisor.png)

## Run the frontend

From the project directory, run:

```sh
sh serve.sh
```

Then open [http://localhost:8080](http://localhost:8080). The included script serves `frontend/` using Python’s built-in HTTP server. Use a local HTTP server because Adena may not connect reliably to pages opened with `file://`.

In Adena, unlock the wallet, select an account, and choose the same network as the dashboard’s Chain ID. The default settings are the `test12` testnet, its public RPC endpoint, and the `mwamba` namespace. The realm paths are `gno.land/r/<namespace>/<realm>`; update the dashboard settings if you deploy to a different namespace or network.

## MCP server

The MCP server defaults to the same `test12` RPC and `mwamba` namespace. To configure or run it:

```sh
cd mcp
npm install
npm start
```

Optional environment variables are `GNO_RPC`, `GNO_CHAIN_ID`, and `GNO_NS`. The server exposes `read_realm`, `get_agreement`, `check_solvency`, and `prepare_transaction`, plus the `review_dispute` prompt. `prepare_transaction` returns a command and Adena payload for review; it does not sign or submit transactions and does not handle private keys.

## Tests and deployment

The shared escrow logic has tests in `p/escrowcore/escrowcore_test.gno`. Run them with:

```sh
gno test ./p/escrowcore -v
```

Deploy the packages in dependency order: `escrowcore`, `vault`, `arbiter`, `chama`, then `market`. The shared package path is `gno.land/p/mwamba/escrowcore`; realm paths use `gno.land/r/mwamba/<realm>`. Use your chain’s `gnokey maketx addpkg` workflow and the matching chain ID and RPC endpoint when deploying.

## Security notes

- Arbitrators are staked, and the parties to a dispute are excluded from its panel. The current panel seed uses chain height and IDs, so it is not unpredictable against a validator-level adversary.
- Votes are public while a dispute is open. Later voters can see earlier votes, which can influence decisions.
- Non-voting arbitrators receive strikes, but the current implementation does not slash stake.
- The ledger supports fees, but the configured fee rate is zero. The contracts use native GNOT.
- The AI advisor provides analysis only. It does not vote or resolve disputes.
