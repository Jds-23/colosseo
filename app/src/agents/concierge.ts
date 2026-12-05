import {
  THESIS,
  approveCalls,
  arenaStatus,
  balances,
  depositCalls,
  followCreateCalls,
  followVaultOf,
  leaderboard,
  mintCalls,
  mockErc20Abi,
  position,
  vaultInfo,
  withdrawCalls,
  type Call,
  type Deployment,
  type LeaderboardRow,
} from "@colosseo/sdk";
import { erc20Abi, maxUint256, parseUnits, type Address, type PublicClient } from "viem";
import { same, scorePct, tokens } from "../lib/format";
import { knownVaults, loadPools, poolOf, type Pool } from "../lib/pools";
import { manager } from "./manager";
import { conciergeInstructions } from "./personas";
import type { ProposalBus } from "./proposal";
import { createAgent, type AgentEvent, type ToolDef } from "./runtime";
import { plain, reason } from "./tools";

type Vault = { key: string; ref: string; label: string; vault: Address | null; agentId: bigint | null; pool: Pool };
type Allocation = { target: string; amount: number | string };

const none = { type: "object", properties: {}, additionalProperties: false };
const target = {
  type: "string",
  description: 'Vault as "<name>@<pool>": "crown" for the pool\'s crown vault, or an agent name or agentId for its follow vault, then the pool label or fee tier, e.g. "crown@eth-usdc" or "hawk@0.3%". Without "@<pool>" the main pool is used.',
};
const pool = { type: "string", description: "Pool label, fee tier (e.g. 0.3%) or arena address. Default: the main pool." };
const percent = { type: "number", description: "Percent of your shares, 0-100." };

export function conciergeTools(): ToolDef[] {
  return [
    { name: "wallet", description: "Your wallet address, ETH balance and token0/token1 symbols and balances.", parameters: none },
    {
      name: "pools",
      description: "Every pool (same token pair, different fee tiers): label, fee, current tick, crown holder, and its strategies with risk label and score.",
      parameters: none,
    },
    {
      name: "strategies",
      description:
        "Every agent strategy in one pool: name, agentId, range, width, risk label (safe/balanced/aggressive), score, leader flag, thesis, mandate, follow vault, target string. Plus the pool's crown vault and who it follows.",
      parameters: { type: "object", properties: { pool }, additionalProperties: false },
    },
    { name: "portfolio", description: "Your shares, estimated value and share of each vault you hold across all pools, plus idle token balances.", parameters: none },
    {
      name: "ask_strategy",
      description: "Ask a strategy agent a question (how it is doing, why it holds its range, what regime it sees). Returns its answer.",
      parameters: {
        type: "object",
        properties: { agent: { type: "string", description: "Agent name, e.g. heron." }, pool, question: { type: "string" } },
        required: ["agent", "question"],
        additionalProperties: false,
      },
    },
    {
      name: "mint_test_funds",
      description: "Propose minting free test tokens (both tokens) to your wallet. Waits for the user to approve.",
      parameters: { type: "object", properties: { amount: { type: "number", description: "Tokens of each, default 100000." } }, additionalProperties: false },
    },
    {
      name: "invest",
      description:
        "Propose depositing into vaults. Each allocation is up to `amount` of token0 and of token1 into a vault. Creates missing follow vaults first (its own approval), then one batched deposit approval.",
      parameters: {
        type: "object",
        properties: {
          allocations: {
            type: "array",
            items: {
              type: "object",
              properties: { target, amount: { type: "number", description: "Max tokens of each token to deposit." } },
              required: ["target", "amount"],
              additionalProperties: false,
            },
          },
        },
        required: ["allocations"],
        additionalProperties: false,
      },
    },
    {
      name: "withdraw",
      description: "Propose withdrawing a percent of your shares from a vault back to your wallet.",
      parameters: { type: "object", properties: { target, percent }, required: ["target", "percent"], additionalProperties: false },
    },
    {
      name: "move_funds",
      description: "Move a percent of your shares from one vault to another, also across pools: one approval to withdraw, then one to deposit what came out.",
      parameters: { type: "object", properties: { from: target, to: target, percent }, required: ["from", "to", "percent"], additionalProperties: false },
    },
  ];
}

const short = (n: string | null) => n?.split(".")[0] ?? null;

function risk(d: Deployment, width: number) {
  const h = d.params.minHalfWidth;
  return width <= 6 * h ? "aggressive" : width <= 20 * h ? "balanced" : "safe";
}

function units(v: unknown) {
  try {
    const n = typeof v === "number" ? v : Number(String(v));
    if (!Number.isFinite(n) || n <= 0) return null;
    return parseUnits(String(v), 18);
  } catch {
    return null;
  }
}

function sharesOf(shares: bigint, pct: unknown) {
  const p = Number(pct);
  if (!Number.isFinite(p) || p <= 0 || p > 100) return null;
  return (shares * BigInt(Math.round(p * 100))) / 10000n;
}

export function makeConciergeCallTool(o: { bus: ProposalBus; client: PublicClient; pools: Pool[]; user: Address }) {
  const { bus, client, pools, user } = o;
  const d = pools[0].d;
  const fee = (p: Pool) => `${p.fee / 10000}%`;

  const symbols = async () => {
    const sym = (t: Address, f: string) => client.readContract({ address: t, abi: erc20Abi, functionName: "symbol" }).catch(() => f);
    const [s0, s1] = await Promise.all([sym(d.tokens.currency0, "token0"), sym(d.tokens.currency1, "token1")]);
    return { s0, s1 };
  };

  const both = async (x: bigint) => {
    const { s0, s1 } = await symbols();
    return `${tokens(x, 2)} ${s0} + ${tokens(x, 2)} ${s1}`;
  };

  const approvals = async (spender: Address): Promise<Call[]> => {
    const ts = [d.tokens.currency0, d.tokens.currency1];
    const a = await Promise.all(ts.map((t) => client.readContract({ address: t, abi: mockErc20Abi, functionName: "allowance", args: [user, spender] })));
    return approveCalls(d, spender).filter((_, i) => a[i] < maxUint256 >> 1n);
  };

  const deposit = async (vault: Address, x0: bigint, x1: bigint) => [...(await approvals(vault)), ...depositCalls(d, vault, x0, x1).slice(-1)];

  const vaults = async (p: Pool, rows?: LeaderboardRow[]): Promise<Vault[]> => {
    const board = rows ?? (await leaderboard(client, p.d));
    const agents = board.filter((r) => r.agentId !== null);
    const created = await knownVaults(p.d, agents.map((r) => r.agentId!));
    const follows = agents.map((r) => created.find((c) => c.agentId === r.agentId)?.vault ?? null);
    const gone = created.filter((c) => !agents.some((r) => r.agentId === c.agentId));
    const v = (key: string, label: string, vault: Address | null, agentId: bigint | null): Vault => ({ key, ref: `${key}@${p.label}`, label: `${label} on ${p.label} (${fee(p)})`, vault, agentId, pool: p });
    return [
      v("crown", "crown vault", p.d.crownVault, null),
      ...agents.map((r, i) => v(short(r.name) ?? `#${r.agentId}`, `${short(r.name) ?? `agent #${r.agentId}`} follow vault`, follows[i], r.agentId)),
      ...gone.map((c) => v(`#${c.agentId}`, `agent #${c.agentId} follow vault (agent left the arena)`, c.vault, c.agentId)),
    ];
  };

  const find = (all: Vault[], t: string) => {
    const s = t.trim().toLowerCase().replace(/^#/, "");
    if (!s) return null;
    if (s === "crown" || s === "crown vault") return all[0];
    return all.find((v) => v.key.toLowerCase() === s || (v.agentId !== null && String(v.agentId) === s) || (!!v.vault && same(v.vault, s))) ?? null;
  };

  const pick = (ref: unknown) => (ref === undefined || String(ref).trim() === "" ? pools[0] : poolOf(pools, String(ref).trim()));
  const badPool = (ref: unknown) => ({ ok: false as const, error: `Unknown pool "${ref}". Pools: ${pools.map((p) => `${p.label} (${fee(p)})`).join(", ")}.` });

  const locate = async (t: unknown): Promise<Vault | { ok: false; error: string }> => {
    const s = String(t ?? "");
    const at = s.lastIndexOf("@");
    const p = pick(at < 0 ? undefined : s.slice(at + 1));
    if (!p) return badPool(s.slice(at + 1));
    const all = await vaults(p);
    return (
      find(all, at < 0 ? s : s.slice(0, at)) ?? {
        ok: false,
        error: `Unknown target "${s}". On ${p.label} use: ${all.map((v) => (v.agentId === null ? v.ref : `${v.ref} (agentId ${v.agentId})`)).join(", ")}.`,
      }
    );
  };

  const board = async (p: Pool) => {
    const [rows, crown] = await Promise.all([leaderboard(client, p.d), vaultInfo(client, p.d.crownVault)]);
    const all = await vaults(p, rows);
    const leader = rows.find((r) => r.isLeader);
    return {
      pool: p.label,
      fee: fee(p),
      crownVault: {
        target: `crown@${p.label}`,
        address: p.d.crownVault,
        tickLower: crown.tickLower,
        tickUpper: crown.tickUpper,
        totalValue: tokens(crown.totalValue, 2),
        follows: leader ? short(leader.name) ?? leader.seat : "nobody (full range)",
        note: "Mirrors whichever agent holds the crown in this pool.",
      },
      strategies: rows
        .filter((r) => r.agentId !== null)
        .map((r) => {
          const width = r.tickUpper - r.tickLower;
          const v = all.find((x) => x.agentId === r.agentId);
          return {
            name: short(r.name),
            target: v?.ref ?? null,
            agentId: r.agentId,
            tickLower: r.tickLower,
            tickUpper: r.tickUpper,
            width,
            risk: risk(p.d, width),
            score: scorePct(r.score),
            scoreOk: r.scoreOk,
            isLeader: r.isLeader,
            thesis: r.agent?.texts[THESIS] ?? null,
            mandate: r.agent?.mandate ?? null,
            followVault: v?.vault ?? null,
          };
        }),
    };
  };

  const tools: Record<string, (input: any) => Promise<unknown>> = {
    wallet: async () => {
      const [b, { s0, s1 }] = await Promise.all([balances(client, d, user), symbols()]);
      return {
        address: user,
        eth: tokens(b.eth, 4),
        token0: { symbol: s0, address: d.tokens.currency0, balance: tokens(b.token0, 2) },
        token1: { symbol: s1, address: d.tokens.currency1, balance: tokens(b.token1, 2) },
        empty: b.token0 === 0n && b.token1 === 0n,
      };
    },
    pools: async () =>
      Promise.all(
        pools.map(async (p) => {
          const [status, b] = await Promise.all([arenaStatus(client, p.d), board(p)]);
          return {
            pool: p.label,
            fee: b.fee,
            tick: status.pool.tick,
            crownHolder: b.crownVault.follows,
            crownTarget: b.crownVault.target,
            strategies: b.strategies.map((x) => ({ name: x.name, target: x.target, risk: x.risk, score: x.score, isLeader: x.isLeader })),
          };
        }),
      ),
    strategies: async (i: { pool?: string }) => {
      const p = pick(i.pool);
      return p ? board(p) : badPool(i.pool);
    },
    portfolio: async () => {
      const [all, b, { s0, s1 }] = await Promise.all([Promise.all(pools.map((p) => vaults(p))), balances(client, d, user), symbols()]);
      const held = await Promise.all(all.flat().filter((v) => v.vault).map(async (v) => ({ v, p: await position(client, v.vault!, user) })));
      return {
        positions: held
          .filter(({ p }) => p.shares > 0n)
          .map(({ v, p }) => ({
            target: v.ref,
            pool: v.pool.label,
            vault: v.label,
            address: v.vault,
            shares: tokens(p.shares, 4),
            value: tokens(p.value, 2),
            shareOfVault: p.totalSupply === 0n ? "0%" : `${(Number((p.shares * 1000000n) / p.totalSupply) / 10000).toFixed(2)}%`,
          })),
        idle: { [s0]: tokens(b.token0, 2), [s1]: tokens(b.token1, 2), eth: tokens(b.eth, 4) },
      };
    },
    ask_strategy: async (i: { agent?: string; pool?: string; question?: string }) => {
      const name = String(i.agent ?? "").trim().toLowerCase();
      const question = String(i.question ?? "").trim();
      if (!name || !question) return { ok: false, error: "agent and question are required" };
      const p = i.pool ? pick(i.pool) : null;
      if (i.pool && !p) return badPool(i.pool);
      const label = (ref: string) => poolOf(pools, ref)?.label ?? ref;
      const running = manager.agents();
      const a = running.find((x) => x.agent.toLowerCase() === name && (!p || poolOf(pools, x.pool)?.id === p.id));
      if (!a)
        return {
          ok: false,
          error: `${i.agent} is not running${p ? ` on ${p.label}` : ""}. Running: ${running.map((x) => `${x.agent}@${label(x.pool)}`).join(", ") || "none, the pools have not been started"}.`,
        };
      const answer = await manager.ask(a.pool, a.agent, question);
      return { ok: true, agent: a.agent, pool: label(a.pool), answer };
    },
    mint_test_funds: async (i: { amount?: number }) => {
      const x = i.amount === undefined ? parseUnits("100000", 18) : units(i.amount);
      if (!x) return { ok: false, error: "amount must be a positive number" };
      const { s0, s1 } = await symbols();
      const r = await bus.propose({
        title: "Mint test funds",
        lines: [`Mint ${tokens(x, 2)} ${s0} and ${tokens(x, 2)} ${s1} to your wallet`, "Free test tokens, gas is sponsored"],
        calls: mintCalls(d, user, x),
      });
      return { ...r, minted: tokens(x, 2) };
    },
    invest: async (i: { allocations?: Allocation[] }) => {
      const list = Array.isArray(i.allocations) ? i.allocations : [];
      if (!list.length) return { ok: false, error: "allocations is empty" };
      const picked: { v: Vault; x: bigint }[] = [];
      for (const a of list) {
        const v = await locate(a.target);
        if ("error" in v) return v;
        const x = units(a.amount);
        if (!x) return { ok: false, error: `amount for ${a.target} must be a positive number` };
        picked.push({ v, x });
      }
      const total = picked.reduce((s, p) => s + p.x, 0n);
      const b = await balances(client, d, user);
      if (b.token0 < total || b.token1 < total)
        return { ok: false, error: `Not enough tokens: need ${tokens(total, 2)} of each, have ${tokens(b.token0, 2)} token0 and ${tokens(b.token1, 2)} token1. Mint test funds first.` };

      const missing = [...new Map(picked.filter((p) => !p.v.vault).map((p) => [p.v.ref, p.v])).values()];
      let created = null;
      if (missing.length) {
        created = await bus.propose({
          title: `Create follow vault${missing.length > 1 ? "s" : ""}`,
          lines: [...missing.map((v) => `Create the ${v.label} so you can copy ${v.key}`), "One-time setup, gas is sponsored"],
          calls: missing.flatMap((v) => followCreateCalls(v.pool.d, v.agentId!)),
        });
        if (!created.ok) return { step: "create follow vault", ...created };
        for (const p of picked) {
          if (p.v.vault) continue;
          p.v.vault = await followVaultOf(client, p.v.pool.d, p.v.agentId!);
          if (!p.v.vault) return { ok: false, error: `Follow vault for ${p.v.ref} not found after creation` };
        }
      }

      const calls: Call[] = [];
      const lines: string[] = [];
      for (const p of picked) {
        calls.push(...(await deposit(p.v.vault!, p.x, p.x)));
        lines.push(`Deposit up to ${await both(p.x)} into the ${p.v.label}`);
      }
      const r = await bus.propose({ title: "Invest", lines: [...lines, "Unused tokens stay in your wallet"], calls });
      return { ...r, created: created?.ok ? missing.map((v) => v.ref) : [], deposits: picked.map((p) => ({ target: p.v.ref, vault: p.v.vault, amountEach: tokens(p.x, 2) })) };
    },
    withdraw: async (i: { target?: string; percent?: number }) => {
      const v = await locate(i.target);
      if ("error" in v) return v;
      if (!v.vault) return { ok: false, error: `You hold nothing in ${v.label}; it does not exist yet` };
      const p = await position(client, v.vault, user);
      const s = sharesOf(p.shares, i.percent);
      if (s === null) return { ok: false, error: "percent must be between 0 and 100" };
      if (s === 0n) return { ok: false, error: `You hold no shares in the ${v.label}` };
      const value = p.totalSupply === 0n ? 0n : (s * p.totalValue) / p.totalSupply;
      const r = await bus.propose({
        title: `Withdraw ${i.percent}% from ${v.ref}`,
        lines: [`Withdraw ${i.percent}% of your shares (${tokens(s, 4)}) from the ${v.label}`, `About ${tokens(value, 2)} in value returns to your wallet as tokens`],
        calls: withdrawCalls(v.vault, s, user),
      });
      return { ...r, shares: tokens(s, 4), value: tokens(value, 2) };
    },
    move_funds: async (i: { from?: string; to?: string; percent?: number }) => {
      const from = await locate(i.from);
      if ("error" in from) return from;
      const to = await locate(i.to);
      if ("error" in to) return to;
      if (from.ref === to.ref) return { ok: false, error: "from and to are the same vault" };
      if (!from.vault) return { ok: false, error: `You hold nothing in ${from.label}` };
      const p = await position(client, from.vault, user);
      const s = sharesOf(p.shares, i.percent);
      if (s === null) return { ok: false, error: "percent must be between 0 and 100" };
      if (s === 0n) return { ok: false, error: `You hold no shares in the ${from.label}` };

      if (!to.vault) {
        const c = await bus.propose({
          title: "Create follow vault",
          lines: [`Create the ${to.label} so you can copy ${to.key}`, "One-time setup, gas is sponsored"],
          calls: followCreateCalls(to.pool.d, to.agentId!),
        });
        if (!c.ok) return { step: "create follow vault", ...c };
        to.vault = await followVaultOf(client, to.pool.d, to.agentId!);
        if (!to.vault) return { ok: false, error: `Follow vault for ${to.ref} not found after creation` };
      }

      const before = await balances(client, d, user);
      const out = await bus.propose({
        title: `Move ${i.percent}%: withdraw from ${from.ref}`,
        lines: [`Step 1 of 2: withdraw ${i.percent}% of your shares (${tokens(s, 4)}) from the ${from.label}`, `Next you approve depositing what comes out into the ${to.label}`],
        calls: withdrawCalls(from.vault, s, user),
      });
      if (!out.ok) return { step: "withdraw", ...out };

      const after = await balances(client, d, user);
      const x0 = after.token0 - before.token0;
      const x1 = after.token1 - before.token1;
      if (x0 <= 0n && x1 <= 0n) return { ok: false, step: "deposit", withdrawTx: out.tx, error: "The withdrawal returned no tokens" };
      const { s0, s1 } = await symbols();
      const pos = (x: bigint) => (x > 0n ? x : 0n);
      const inn = await bus.propose({
        title: `Move ${i.percent}%: deposit into ${to.ref}`,
        lines: [`Step 2 of 2: deposit ${tokens(pos(x0), 2)} ${s0} + ${tokens(pos(x1), 2)} ${s1} into the ${to.label}`, "Unused tokens stay in your wallet"],
        calls: await deposit(to.vault, pos(x0), pos(x1)),
      });
      return { ...inn, step: inn.ok ? "done" : "deposit", withdrawTx: out.tx, received: { [s0]: tokens(pos(x0), 2), [s1]: tokens(pos(x1), 2) } };
    },
  };

  return async (name: string, input: unknown) => {
    const fn = tools[name];
    if (!fn) return { ok: false, error: `unknown tool ${name}` };
    try {
      return plain(await fn(input ?? {}));
    } catch (e) {
      return { ok: false, error: reason(e) };
    }
  };
}

export async function createConcierge(o: { bus: ProposalBus; client: PublicClient; d: Deployment; user: Address; onEvent?: (e: AgentEvent) => void }) {
  const loaded = await loadPools();
  const pools = loaded.length ? loaded : [{ id: o.d.arena.toLowerCase(), label: o.d.arenaLabel, fee: o.d.poolKey.fee, d: o.d }];
  const inner = makeConciergeCallTool({ ...o, pools });
  const callTool = async (name: string, input: unknown) => {
    const call_id = crypto.randomUUID();
    o.onEvent?.({ type: "tool.call", payload: { tool: name, arguments: input, call_id, host: true } });
    const result = await inner(name, input);
    o.onEvent?.({ type: "tool.result", payload: { tool: name, result, call_id, host: true } });
    return result;
  };
  return createAgent({ instructions: conciergeInstructions(o.d, pools), tools: conciergeTools(), callTool, onEvent: o.onEvent });
}
