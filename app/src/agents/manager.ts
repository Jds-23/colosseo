import { agentRecord, arenaNamerAbi, arenaStatus, crownName, dnsDecode, enterBatched, followSyncCalls, followVaultOf, leaderboard, mintCalls, mockErc20Abi, syncCalls, THESIS, type Call, type Deployment, type LeaderboardRow } from "@colosseo/sdk";
import { useSyncExternalStore } from "react";
import { keccak256, parseEther, toBytes, type Address, type Hash, type Hex } from "viem";
import { cheats, createSmartAccountClient, storedKey, type SmartAccountClient } from "../lib/aa";
import { publicClient as client } from "../lib/env";
import { errText, same, scorePct, short } from "../lib/format";
import { demoPhase, demoRegime, historyOf, marketRound, regimeFor, whilePoking } from "../lib/market";
import { DEMO, loadPools, poolOf, type Pool } from "../lib/pools";
import { toast } from "../lib/toasts";
import { executeUserOp } from "../lib/userOp";
import { demoLineup, instructions, lineup, type Persona } from "./personas";
import { claudeError, createAgent, type AgentEvent } from "./runtime";
import { makeCallTool, plain, reason, rivalTools, strategyCalls, type Entry, type Me, type ToolCtx } from "./tools";

export const MODEL = "claude-haiku-5-5";
export const ENTRY = `You have no seat yet. Read the arena first (arena_status, market_history, scout_rivals). Then choose your range, write a one or two sentence public thesis, pick a mandate you are willing to be bound to, and call enter_arena once. Finish with one sentence on why.`;

const SEAT = parseEther("10");
const MINT = parseEther("1000000");
const PACE = DEMO ? 5 : 20;
const MAX = 200;

export type Op = { label: string; calls: number; userOp: Hash; tx: Hash };
export type Entered = { agentId: string; seat: Address; label: string; name: string; ops: Op[] };

const NS = DEMO ? "colosseo.rival.demo" : "colosseo.rival";
export const KEY = (label: string) => `${NS}.${label}`;
export const SAVED = (d: Deployment, label: string) => `${NS}.${d.arena.toLowerCase()}.${label}.entered`;

export const saved = (d: Deployment, label: string) => {
  const e = JSON.parse(localStorage.getItem(SAVED(d, label)) ?? "null") as Entered | null;
  return e?.ops ? e : null;
};
export const compact = (x: unknown, n = 160) => {
  const s = typeof x === "string" ? x : JSON.stringify(x);
  return s.length > n ? `${s.slice(0, n)}…` : s;
};
export const callText = (name: string, input: unknown) => `${name}(${Object.values((input ?? {}) as object).map((v) => (typeof v === "object" ? JSON.stringify(v) : String(v))).join(", ")})`;
export const failed = (r: any) => r?.ok === false && "error" in r;
export const resultText = (r: any) => (failed(r) ? `error: ${r.error}` : r?.ok === true && r.tx ? `ok tx ${short(r.tx)}` : `ok ${compact(r, 80)}`);
export const nameOf = (r: LeaderboardRow) => r.name?.split(".")[0] ?? short(r.seat);

export async function enterSeat(account: SmartAccountClient, d: Deployment, p: Persona, x: Entry, o: { onBusy?: (s: string) => void; onOp?: (op: Op) => void; onSeated?: (e: Entered) => void } = {}) {
  const me = account.account.address;
  const ops: Op[] = [];
  const op = async (label: string, calls: Call[]) => {
    o.onBusy?.(`${label} (1 userOp · ${calls.length} calls)`);
    const { receipt, userOpHash } = await executeUserOp(account, calls);
    const done = { label, calls: calls.length, userOp: userOpHash, tx: receipt.transactionHash };
    ops.push(done);
    o.onOp?.(done);
    return receipt;
  };
  try {
    const bal = await client.readContract({ address: d.tokens.currency0, abi: mockErc20Abi, functionName: "balanceOf", args: [me] });
    if (bal < SEAT * 2n) await op("7702 delegate + mint ×2", mintCalls(d, me, MINT));
    o.onBusy?.("Entering the arena");
    const taken = await client.readContract({ address: d.namer, abi: arenaNamerAbi, functionName: "labelTaken", args: [keccak256(toBytes(p.label))] });
    const label = taken ? `${p.label}-${Date.now().toString(36).slice(-4)}` : p.label;
    const names = ["Register ERC-8004 agent", "Approve ×2 + openAgentSeat"];
    const before = ops.length;
    const r = await enterBatched((calls) => op(names[ops.length - before] ?? "Batch", calls), client, d, me, {
      label,
      tickLower: x.tickLower,
      tickUpper: x.tickUpper,
      amount0Max: SEAT,
      amount1Max: SEAT,
    });
    const e: Entered = { agentId: r.agentId.toString(), seat: r.seat, label, name: dnsDecode(r.name as Hex), ops };
    localStorage.setItem(SAVED(d, p.label), JSON.stringify(e));
    o.onSeated?.(e);
    const { resolver } = await agentRecord(client, d, r.agentId);
    await op("Context + thesis + mandate", strategyCalls(d, resolver, r.name as Hex, r.agentId, { context: p.context, thesis: x.thesis, mandate: x.mandate }));
    localStorage.setItem(SAVED(d, p.label), JSON.stringify(e));
    return e;
  } catch (err) {
    const t = reason(err);
    throw new Error(/SeatsFull/.test(t) ? `Arena full (${d.params.maxSeats} seats) and no seat is old enough to evict. Step a few rounds, then enter again. ${t}` : t);
  }
}

export async function roundSummary(d: Deployment, rows: LeaderboardRow[]) {
  const leader = rows.find((r) => r.isLeader);
  const seatName = (seat: Address) => rows.find((r) => r.seat === seat)?.name?.split(".")[0] ?? short(seat);
  const last = historyOf(d).at(-1);
  return JSON.stringify(
    plain({
      tick: (await arenaStatus(client, d)).pool.tick,
      leader: leader ? (leader.name ?? leader.seat) : null,
      lastMarketRound: last && {
        tickStart: last.tickStart,
        tickEnd: last.tickEnd,
        volume: last.volume,
        seats: last.seats.map((s) => ({ name: seatName(s.seat), inRange: s.inRange, edgeBps: s.edgeBps, lvrBps: s.lvrBps })),
      },
      seats: rows.map((r) => ({ name: nameOf(r), range: [r.tickLower, r.tickUpper], score: r.scoreOk ? scorePct(r.score) : "warming", leader: r.isLeader })),
    }),
  );
}

export type ThreadItem = { kind: "text" | "tool" | "tx" | "error"; text: string; tx?: `0x${string}` };
export type FeedItem =
  | { kind: "round"; id: string; pool: string; round: number; at: number }
  | { kind: "agent"; id: string; pool: string; agent: string; round: number; items: ThreadItem[]; regime?: string; done: boolean }
  | { kind: "event"; id: string; pool: string; text: string; at: number }
  | { kind: "ask"; id: string; pool: string; agent: string; question: string; items: ThreadItem[]; done: boolean };
export type Milestones = { seated: Record<string, number>; firstCrown?: { who: string; pool: string; tx?: Hash }; lastSync?: { tx?: Hash; at: number } };
export type ManagerState = { running: boolean; stepping: boolean; feed: FeedItem[]; rounds: Record<string, number>; milestones: Milestones; nextAt?: number; phase?: string; error?: string };

type Agent = Awaited<ReturnType<typeof createAgent>>;
type Slot = { pool: Pool; p: Persona; entered: Entered | null; ctx?: ToolCtx; agent?: Promise<Agent>; queue: Promise<unknown>; item?: string; texts: Map<string, number>; external?: boolean };

let st: ManagerState = { running: false, stepping: false, feed: [], rounds: {}, milestones: { seated: {} } };
const subs = new Set<(s: ManagerState) => void>();
const emit = (p: Partial<ManagerState>) => {
  st = { ...st, ...p };
  for (const cb of subs) cb(st);
};
let seq = 0;
const uid = () => `${Date.now().toString(36)}-${(seq++).toString(36)}`;
const mark = (p: Partial<Milestones>) => emit({ milestones: { ...st.milestones, ...p } });
const push = (x: FeedItem) => emit({ feed: [...st.feed, x].slice(-MAX) });
const edit = (id: string, fn: (x: FeedItem) => FeedItem) => emit({ feed: st.feed.map((x) => (x.id === id ? fn(x) : x)) });
const thread = (id: string | undefined, fn: (items: ThreadItem[]) => ThreadItem[]) => id && edit(id, (x) => (x.kind === "agent" || x.kind === "ask" ? { ...x, items: fn(x.items) } : x));
const add = (id: string | undefined, it: ThreadItem) => thread(id, (items) => [...items, it]);
const event = (pool: Pool, text: string) => push({ kind: "event", id: uid(), pool: pool.label, text, at: Date.now() });
const nice = (err: unknown) => claudeError(errText(err))?.message ?? errText(err);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

let loading: Promise<Pool[]> | null = null;
const slots: Record<string, Slot> = {};
const keyOf = (pool: Pool, label: string) => `${pool.id}:${label}`;
const slotsOf = (pool: Pool) => Object.values(slots).filter((s) => s.pool === pool);

const ready = () =>
  (loading ??= loadPools().then(
    (ps) => {
      ps.forEach((pool, i) => {
        for (const p of DEMO ? demoLineup() : lineup(i === 0)) slots[keyOf(pool, p.label)] ??= { pool, p, entered: saved(pool.d, p.label), queue: Promise.resolve(), texts: new Map() };
      });
      mark({ seated: Object.fromEntries(ps.map((pool) => [pool.label, slotsOf(pool).filter((s) => s.entered).length])) });
      return ps;
    },
    (e) => {
      loading = null;
      throw e;
    },
  ));

const accounts: Record<string, Promise<SmartAccountClient>> = {};
const accountOf = (label: string) => (accounts[label] ??= createSmartAccountClient(storedKey(KEY(label))));
const meOf = (e: Entered): Me => ({ seat: e.seat, agentId: BigInt(e.agentId), label: e.label });

let halt: string | null = null;

const onEvent = (s: Slot) => (e: AgentEvent) => {
  const c = e.type === "run.failed" || e.type === "model.attempt.retrying" ? claudeError(JSON.stringify(e.payload)) : null;
  if (c?.fatal) halt = c.message;
  const iid = String(e.payload.item_id ?? "");
  const text = String(e.payload.text ?? "");
  thread(s.item, (items) => {
    const at = s.texts.get(iid);
    if (e.type === "assistant.delta") {
      if (at != null) return items.map((x, i) => (i === at ? { ...x, text: x.text + text } : x));
      s.texts.set(iid, items.length);
      return [...items, { kind: "text", text }];
    }
    if (e.type === "assistant.message") {
      if (at != null) return items.map((x, i) => (i === at ? { ...x, text: text || x.text } : x));
      return text ? [...items, { kind: "text", text }] : items;
    }
    if (e.type === "tool.result" && (e.payload.status === "error" || e.payload.status === "failed")) return [...items, { kind: "error", text: compact(e.payload.result) }];
    if (e.type === "run.failed") return [...items, { kind: "error", text: c?.message ?? compact(e.payload.error ?? e.payload) }];
    return items;
  });
};

async function syncFollow(s: Slot) {
  const me = s.ctx?.me;
  if (!me) return;
  const v = await followVaultOf(client, s.pool.d, me.agentId).catch(() => null);
  if (!v) return;
  try {
    const { receipt } = await executeUserOp(await accountOf(s.p.label), followSyncCalls(v));
    add(s.item, { kind: "tx", text: "Follow vault synced", tx: receipt.transactionHash });
  } catch (e) {
    add(s.item, { kind: "error", text: `follow vault sync: ${reason(e)}` });
  }
}

const logged = (s: Slot, call: (name: string, input: unknown) => Promise<unknown>) => async (name: string, input: unknown) => {
  add(s.item, { kind: "tool", text: callText(name, input) });
  const r: any = await call(name, input);
  if (failed(r)) add(s.item, { kind: "error", text: `${name}: ${r.error}` });
  if (name === "rebalance" && r?.ok === true) await syncFollow(s);
  return r;
};

async function ctxOf(s: Slot) {
  if (s.ctx) return s.ctx;
  const account = await accountOf(s.p.label);
  let last: Hash | undefined;
  const ctx: ToolCtx = {
    account,
    client,
    d: s.pool.d,
    me: s.entered ? meOf(s.entered) : null,
    enter: async (x) =>
      meOf(
        await enterSeat(account, s.pool.d, s.p, x, {
          onOp: (op) => {
            last = op.tx;
            add(s.item, { kind: "tx", text: op.label, tx: op.tx });
          },
          onSeated: (e) => {
            s.entered = e;
            ctx.me = meOf(e);
            event(s.pool, `${s.p.label} took a seat on ${s.pool.label} as ${e.name}`);
            toast({ title: `${s.p.label} entered ${s.pool.label} as ${e.name}`, tx: last, ens: e.name, arena: s.pool.label });
          },
        }),
      ),
    onTx: (label, tx) => add(s.item, { kind: "tx", text: label, tx }),
    onRegime: (regime) => s.item && edit(s.item, (x) => (x.kind === "agent" ? { ...x, regime } : x)),
  };
  return (s.ctx = ctx);
}

const live = (s: Slot) =>
  (s.agent ??= ctxOf(s)
    .then((ctx) =>
      createAgent({
        model: MODEL,
        endpoint: s.p.bot ? "/api/bot/v1/messages" : undefined,
        instructions: instructions(s.p, s.pool.d),
        tools: rivalTools(),
        callTool: logged(s, makeCallTool(ctx)),
        onEvent: onEvent(s),
      }),
    )
    .catch((e) => {
      s.agent = undefined;
      throw e;
    }));

function job(s: Slot, item: Extract<FeedItem, { kind: "agent" | "ask" }>, prompt: string) {
  push(item);
  const run = s.queue.then(async () => {
    s.item = item.id;
    s.texts = new Map();
    try {
      return await (await live(s)).ask(prompt);
    } catch (e) {
      add(item.id, { kind: "error", text: nice(e) });
      throw e;
    } finally {
      edit(item.id, (x) => (x.kind === "agent" || x.kind === "ask" ? { ...x, done: true } : x));
      s.item = undefined;
    }
  });
  s.queue = run.catch(() => {});
  return run;
}

const turn = (s: Slot, round: number, prompt: string) =>
  job(s, { kind: "agent", id: uid(), pool: s.pool.label, agent: s.p.label, round, items: [], done: false }, prompt).catch(() => "");

async function seatAll(pool: Pool) {
  const rows = await leaderboard(client, pool.d);
  const seats = new Set(rows.map((r) => r.seat.toLowerCase()));
  const entering: Promise<unknown>[] = [];
  for (const s of slotsOf(pool)) {
    if (halt) return;
    if (s.entered && !seats.has(s.entered.seat.toLowerCase())) {
      localStorage.removeItem(SAVED(pool.d, s.p.label));
      s.entered = null;
      if (s.ctx) s.ctx.me = null;
      event(pool, `${s.p.label} lost its seat on ${pool.label} (evicted or closed) and enters again`);
      toast({ title: `${s.p.label} lost its seat on ${pool.label}`, arena: pool.label, key: `lost-${pool.id}-${s.p.label}-${Date.now()}` });
    }
    if (!s.entered && rows.some((r) => r.name?.split(".")[0] === s.p.label)) {
      if (!s.external) event(pool, `${s.p.label} already holds a seat on ${pool.label} from another account; the manager leaves it alone`);
      s.external = true;
      continue;
    }
    if (!s.entered) {
      const t = turn(s, 0, ENTRY);
      if (DEMO) entering.push(t);
      else await t;
    }
  }
  await Promise.all(entering);
  mark({ seated: { ...st.milestones.seated, [pool.label]: slotsOf(pool).filter((s) => s.entered || s.external).length } });
}

async function syncScores(pool: Pool) {
  for (const r of await leaderboard(client, pool.d)) {
    if (halt) return;
    if (r.agentId === null || !r.scoreOk) continue;
    try {
      const { receipt } = await executeUserOp(await accountOf("bot"), syncCalls(pool.d, r.seat));
      mark({ lastSync: { tx: receipt.transactionHash, at: Date.now() } });
    } catch (e) {
      if (!/NoWindow/.test(reason(e))) event(pool, `score sync for ${nameOf(r)} failed: ${reason(e)}`);
    }
  }
}

function crownTx(pool: Pool, n: number, now: LeaderboardRow) {
  const label = slotsOf(pool).find((s) => s.entered && same(s.entered.seat, now.seat))?.p.label;
  const item = [...st.feed].reverse().find((x) => x.kind === "agent" && x.pool === pool.label && x.round === n && x.agent === label);
  return item?.kind === "agent" ? [...item.items].reverse().find((i) => i.tx)?.tx : undefined;
}

async function round(pool: Pool) {
  const d = pool.d;
  await seatAll(pool);
  const seated = slotsOf(pool).filter((s) => s.entered);
  if (halt || !seated.length) return;
  const n = (st.rounds[pool.label] ?? 0) + 1;
  emit({ rounds: { ...st.rounds, [pool.label]: n } });
  push({ kind: "round", id: uid(), pool: pool.label, round: n, at: Date.now() });
  const before = await leaderboard(client, d);
  const phase = DEMO ? demoPhase(n) : null;
  if (phase) emit({ phase: phase.name });
  const seats = before.map((r) => r.seat);
  if (phase) await marketRound({ d, rounds: 1, align: true, alignAbove: 200, seats, regime: await demoRegime(d, phase), round: n });
  else await marketRound({ d, rounds: cheats ? 3 : 1, align: n % 3 === 0, seats, regime: regimeFor(n), round: n });
  const rows = await leaderboard(client, d);
  const summary = await roundSummary(d, rows);
  const agents = (async () => {
    for (const s of seated) {
      if (halt) break;
      const mine = s.p.bot ? undefined : historyOf(d).at(-1)?.seats.find((x) => same(x.seat, s.entered!.seat));
      const last = mine ? ` Your last round: ${JSON.stringify({ inRange: mine.inRange, edgeBps: mine.edgeBps, lvrBps: mine.lvrBps })}.` : "";
      const lead = rows.find((r) => r.isLeader);
      const duel = lead && !same(lead.seat, s.entered!.seat) ? ` Leader: ${nameOf(lead)}, thesis: ${JSON.stringify(lead.agent?.texts[THESIS] ?? "")}.` : "";
      await turn(s, n, `Round ${n}. Arena summary: ${summary}. Decide and act.${s.p.bot ? "" : `${last}${duel} Reflect on your last move before acting.`}`);
    }
  })();
  await whilePoking(rows.map((r) => r.seat), agents, d);
  const was = before.find((r) => r.isLeader);
  const now = (await leaderboard(client, d)).find((r) => r.isLeader);
  if (was?.seat !== now?.seat) {
    event(pool, now ? `${nameOf(now)} took the crown on ${pool.label} (${pool.fee / 10000}%), crown vault now mirrors ${nameOf(now)}` : `Crown on ${pool.label} is vacant`);
    const tx = now ? crownTx(pool, n, now) : undefined;
    toast({
      title: now ? `${nameOf(now)} took the crown on ${pool.label}` : `Crown on ${pool.label} is vacant`,
      tx,
      ens: crownName(d),
      arena: pool.label,
      key: tx ?? `crown-${pool.id}-${n}`,
    });
  }
  if (now && !st.milestones.firstCrown) mark({ firstCrown: { who: nameOf(now), pool: pool.label, tx: crownTx(pool, n, now) } });
  await syncScores(pool);
}

let lock: Promise<unknown> = Promise.resolve();
function exclusive(fn: () => Promise<void>) {
  const run = lock.then(async () => {
    halt = null;
    emit({ stepping: true, error: undefined });
    try {
      await fn();
      if (halt) throw new Error(halt);
    } catch (e) {
      emit({ error: nice(e), running: false });
    } finally {
      emit({ stepping: false });
    }
  });
  lock = run;
  return run;
}

let looping = false;
async function loop() {
  if (looping) return;
  looping = true;
  try {
    while (st.running) {
      await manager.step();
      emit({ nextAt: Date.now() + PACE * 1000 });
      for (let i = 0; i < PACE && st.running; i++) await sleep(1000);
    }
  } finally {
    looping = false;
  }
}

export const manager = {
  start() {
    if (st.running) return;
    emit({ running: true, error: undefined });
    void loop();
  },
  stop() {
    emit({ running: false });
  },
  step: () =>
    exclusive(async () => {
      for (const pool of await ready()) {
        if (halt) break;
        await round(pool);
      }
    }),
  noise: () =>
    exclusive(async () => {
      for (const pool of await ready()) {
        const seats = (await leaderboard(client, pool.d)).map((r) => r.seat);
        const t0 = (await arenaStatus(client, pool.d)).pool.tick;
        await marketRound({ d: pool.d, rounds: 1, align: false, seats });
        event(pool, `Swap noise on ${pool.label}: tick ${t0} → ${(await arenaStatus(client, pool.d)).pool.tick}`);
      }
    }),
  async ask(pool: string, agent: string, question: string) {
    const ps = await ready();
    const label = agent.toLowerCase().replace(/^@/, "");
    const p = pool ? poolOf(ps, pool) : ps.find((x) => slots[keyOf(x, label)]);
    if (!p) throw new Error(`Unknown pool ${pool}`);
    const s = slots[keyOf(p, label)];
    if (!s) throw new Error(`${agent} does not run on ${p.label}`);
    return job(
      s,
      { kind: "ask", id: uid(), pool: p.label, agent: label, question, items: [], done: false },
      `Operator question: ${question}\nAnswer in two or three sentences from your own read of the arena. Use read tools if useful; send no write action unless the question explicitly asks for one.`,
    );
  },
  agents() {
    void ready().catch(() => {});
    return Object.values(slots).map((s) => ({ pool: s.pool.label, agent: s.p.label }));
  },
  state: () => st,
  subscribe(cb: (s: ManagerState) => void) {
    subs.add(cb);
    void ready().catch((e) => emit({ error: errText(e) }));
    return () => {
      subs.delete(cb);
    };
  },
};

export const useManager = () => useSyncExternalStore(manager.subscribe, manager.state);
