// MwambaEscrow MCP server: lets any MCP client (Claude Desktop, Claude Code, ...) read
// the protocol live from Gno.land and prepare transactions. It NEVER holds keys or signs.
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";

const RPC = process.env.GNO_RPC || "https://rpc.test12.testnet.gno.land";
const CHAIN = process.env.GNO_CHAIN_ID || "test12";
const NS = process.env.GNO_NS || "mwamba";
const REALMS = ["vault", "arbiter", "chama", "market"];
const pkg = (r) => `gno.land/r/${NS}/${r}`;
const text = (t) => ({ content: [{ type: "text", text: t }] });

async function abci(path, data) {
  const res = await fetch(RPC, { method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "abci_query", params: { path, data: Buffer.from(data).toString("base64") } }) });
  const j = await res.json();
  const r = j.result?.response;
  if (r?.ResponseBase?.Error) throw new Error(JSON.stringify(r.ResponseBase.Error));
  return Buffer.from(r?.ResponseBase?.Data || "", "base64").toString();
}

const server = new McpServer({ name: "mwamba-escrow", version: "1.0.0" });

server.tool("read_realm", "Read a MwambaEscrow realm's live Render() output (markdown).",
  { realm: z.enum(REALMS), path: z.string().default("") },
  async ({ realm, path }) => text(await abci("vm/qrender", `${pkg(realm)}:${path}`)));

server.tool("get_agreement", "Get one escrow agreement: parties, balances, milestone states and evidence.",
  { id: z.number().int().positive() },
  async ({ id }) => text(await abci("vm/qrender", `${pkg("vault")}:${id}`)));

server.tool("check_solvency", "Verify on-chain that the vault's real balance covers all escrowed funds and every ledger balances.",
  {}, async () => text(await abci("vm/qeval", `${pkg("vault")}.SolvencyOK()`)));

server.tool("prepare_transaction",
  "Prepare (not sign) a call to a MwambaEscrow realm. Returns a gnokey command and an Adena DoContract message for the user to sign.",
  { realm: z.enum(REALMS), func: z.string(), args: z.array(z.string()).default([]),
    send_ugnot: z.number().int().nonnegative().default(0), caller: z.string().default("<YOUR_ADDRESS>") },
  async ({ realm, func, args, send_ugnot, caller }) => {
    const a = args.map((x) => `-args ${JSON.stringify(x)}`).join(" ");
    const cmd = `gnokey maketx call -pkgpath ${pkg(realm)} -func ${func} ${a} -send "${send_ugnot ? send_ugnot + "ugnot" : ""}" ` +
      `-gas-fee 1000000ugnot -gas-wanted 30000000 -chainid ${CHAIN} -remote ${RPC} ${caller}`;
    const adena = { messages: [{ type: "/vm.m_call", value: { caller, send: send_ugnot ? `${send_ugnot}ugnot` : "", pkg_path: pkg(realm), func, args } }], gasFee: 1000000, gasWanted: 30000000 };
    return text(`Review before signing.\n\n${cmd}\n\nAdena:\n${JSON.stringify(adena, null, 2)}`);
  });

server.prompt("review_dispute", "Neutral analysis of a disputed milestone to help an arbitrator.",
  { escrow_id: z.string(), dispute_note: z.string().optional() },
  ({ escrow_id, dispute_note }) => ({ messages: [{ role: "user", content: { type: "text",
    text: `Use get_agreement for escrow ${escrow_id}. Summarise what was promised, what evidence was submitted, and the strongest argument for each side. Recommend Release, Refund or Split (with the buyer's share in basis points) and state your uncertainty. You are advisory only; a human arbitrator votes. ${dispute_note || ""}` } }] }));

await server.connect(new StdioServerTransport());
