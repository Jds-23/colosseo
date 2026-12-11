import {
  MAX_PRICE_LIMIT,
  MIN_PRICE_LIMIT,
  NO_SWAP,
  amountForBps,
  approveCalls,
  arenaAbi,
  arenaDeployment,
  arenaFactoryAbi,
  claimCrownCalls,
  createArenaCalls,
  leaderboard,
  mintCalls,
  mockErc20Abi,
  poolIdOf,
  poolLiquidity,
  pokeCalls,
  seatAbi,
  slot,
  stateViewAbi,
  swapCall,
  syncCalls,
  type Call,
  type Deployment,
  type PoolKey,
} from "@colosseo/sdk";
import { useSyncExternalStore } from "react";
import { concat, encodeDeployData, getContractAddress, keccak256, parseEther, toBytes, zeroAddress, type Address, type Hash, type Hex } from "viem";
import { MODEL, applyEvent, callText, enterSeat, failed, saved, type Entered, type ThreadItem } from "../agents/manager";
import { instructions, type Persona } from "../agents/personas";
import { claudeError, createAgent } from "../agents/runtime";
import { makeCallTool, reason, rivalTools, strategyCalls, toMandate, type Entry, type Me, type ToolCtx } from "../agents/tools";
import { createSmartAccountClient, storedKey, type SmartAccountClient } from "./aa";
import { deployment, publicClient } from "./env";
import { errText, same, scorePct } from "./format";
import { log, track } from "./posthog";
import { MOCK_ERC20_BYTECODE } from "./mockErc20Bytecode";
import { UserOpError, executeUserOp, revertReason, type UserOpState } from "./userOp";

export const STEPS = ["name", "tokens", "arena", "agents", "alpha", "trend", "beta", "result"] as const;
export type Step = (typeof STEPS)[number];
export type Role = "market" | "alpha" | "beta";
export type Side = "alpha" | "beta";
export type AgentThread = { role: Side; items: ThreadItem[]; done: boolean; fallback?: boolean };
export type Mark = { tx: Hash; block: bigint; ts: number };
export type TimelineItem = { step: Step; label: string; tx?: Hash; block?: bigint; ts: number };

export type WizardFlow = {
  v: 1;
  step: Step;
  name: string;
  salt?: Hex;
  tokens?: { token: Address; xToken: Address; symbol: string; xSymbol: string; currency0: Address; currency1: Address; tx?: Hash };
  arena?: { fee: number; tickSpacing: number; arena: Address; crownVault: Address; records?: Address; tx?: Hash };
  agents?: { alpha?: Entered; beta?: Entered };
  poked?: Mark & { step: Step };
  alphaCrown?: Mark;
  trend?: Mark & { tick: number; again?: boolean };
  betaCrown?: Mark;
  syncs?: Hash[];
  timeline: TimelineItem[];
  t0?: number;
  threads?: Partial<Record<Step, AgentThread[]>>;
  pending?: { label: string; userOpHash: Hex };
};

export type WizardLive = { running?: Step; label?: string; op?: UserOpState; wait?: { label: string; remaining: number; total: number }; error?: string };

export const NAME_RE = /^[a-z0-9]{3,12}$/;
export const FEE = 3000;
export const SPACING = 60;
export const WINDOW = 60;
const DRIFT_BPS = 300;
const MINT = parseEther("1000000");
const CHOP_BPS = 80;
const CHOP_ROUNDS = 3;
const TREND_BPS = 150;
const MARGIN_S = 2;
const MAX_WINDOWS = 3;
const DEPLOYER: Address = "0x4e59b44847b379578588920cA78FbF26c0B4956C";
const RETRY = /NoWindow|MarginNotMet|ReignTooYoung|TooYoung/;
const KEY = "colosseo.wizard";
const ROLES: Role[] = ["market", "alpha", "beta"];
const SIDES: Side[] = ["alpha", "beta"];
const DRIFT_TICKS = 280;
const TURN_MS = 240_000;
export const WIDTHS: Record<Side, [number, number]> = { alpha: [240, 300], beta: [1080, 2400] };
const SHIFT = 60;
const MANDATES: Record<Side, Entry["mandate"]> = {
  alpha: toMandate({ minWidth: WIDTHS.alpha[0], maxWidth: WIDTHS.alpha[1], maxTickShift: SHIFT }),
  beta: toMandate({ minWidth: WIDTHS.beta[0], maxWidth: WIDTHS.beta[1] }),
};

const enc = (x: unknown) => JSON.stringify(x, (_, v) => (typeof v === "bigint" ? `${v}n` : v));
const dec = (s: string) => JSON.parse(s, (k, v) => (k !== "name" && typeof v === "string" && /^-?\d+n$/.test(v) ? BigInt(v.slice(0, -1)) : v));
const fresh = (): WizardFlow => ({ v: 1, step: "name", name: "", timeline: [] });

function load(): WizardFlow {
  try {
    const f = dec(localStorage.getItem(KEY) ?? "null");
    return f?.v === 1 ? f : fresh();
  } catch {
    return fresh();
  }
}

let flow = load();
let live: WizardLive = {};
let gen = 0;
let cache: { arena: Address; d: Deployment } | null = null;
const subs = new Set<() => void>();
const notify = () => {
  for (const cb of subs) cb();
};
const subscribe = (cb: () => void) => {
  subs.add(cb);
  return () => {
    subs.delete(cb);
  };
};

export const getFlow = () => flow;
export const useWizard = () => useSyncExternalStore(subscribe, () => flow);
export const useWizardLive = () => useSyncExternalStore(subscribe, () => live);

export function setFlow(p: Partial<WizardFlow>) {
  flow = { ...flow, ...p };
  localStorage.setItem(KEY, enc(flow));
  notify();
}

const setLive = (p: Partial<WizardLive>) => {
  live = { ...live, ...p };
  notify();
};

export function resetWizard() {
  track("wizard_restarted", { from_step: flow.step, from_step_index: STEPS.indexOf(flow.step) });
  gen++;
  flow = fresh();
  live = {};
  cache = null;
  for (const r of SIDES) brains[r]?.agent.then((a) => a.dispose()).catch(() => {});
  localStorage.removeItem(KEY);
  notify();
}

class Stopped extends Error {}
const alive = (g: number) => {
  if (g !== gen) throw new Stopped("stopped");
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function retry<T>(f: () => Promise<T>, n = 5): Promise<T> {
  for (let i = 1; ; i++) {
    try {
      return await f();
    } catch (e) {
      if (i >= n) throw e;
      await sleep(1500 * i);
    }
  }
}

const base = () => {
  if (!deployment) throw new Error("no deployment configured");
  return deployment;
};
const chainNow = async () => Number((await retry(() => publicClient.getBlock())).timestamp);

export const names = (name: string) => ({ symbol: name.toUpperCase(), xSymbol: `x${name.toUpperCase()}`, arena: name, alpha: `alpha${name}`, beta: `beta${name}` });

export async function nameTaken(name: string) {
  const d = base();
  const a = await publicClient.readContract({ address: d.factory, abi: arenaFactoryAbi, functionName: "arenaByLabel", args: [name] });
  return a !== zeroAddress;
}

const accounts: Partial<Record<Role, Promise<SmartAccountClient>>> = {};
export const accountOf = (r: Role) => (accounts[r] ??= createSmartAccountClient(storedKey(`colosseo.wizard.${r}`)));

function poolKey(): PoolKey {
  const t = flow.tokens;
  if (!t) throw new Error("no tokens yet");
  return { currency0: t.currency0, currency1: t.currency1, fee: FEE, tickSpacing: SPACING, hooks: base().poolKey.hooks };
}

export async function wizardDeployment(): Promise<Deployment> {
  const a = flow.arena;
  if (!a) throw new Error("no arena yet");
  if (cache?.arena === a.arena) return cache.d;
  const d = await findArena();
  if (!d) throw new Error("arena not found");
  cache = { arena: a.arena, d };
  return d;
}

const findArena = () => retry(() => arenaDeployment(publicClient, base(), poolKey(), flow.name));

const pushTimeline = (it: TimelineItem) => setFlow({ timeline: [...flow.timeline, it].sort((a, b) => a.ts - b.ts) });

async function stamp(tx: Hash, block?: bigint): Promise<Mark> {
  return retry(async () => {
    const n = block ?? (await publicClient.getTransactionReceipt({ hash: tx })).blockNumber;
    const b = await publicClient.getBlock({ blockNumber: n });
    return { tx, block: n, ts: Number(b.timestamp) };
  });
}

async function op(g: number, step: Step, role: Role, calls: Call[], label: string): Promise<Mark> {
  const account = await accountOf(role);
  alive(g);
  setLive({ label, op: undefined });
  let done: { tx: Hash; block: bigint } | null = null;
  const p = flow.pending;
  if (p?.label === label) {
    setLive({ op: { phase: "bundling", attempt: 1, userOpHash: p.userOpHash } });
    const r = await account.waitForUserOperationReceipt({ hash: p.userOpHash, timeout: 60_000 }).catch(() => null);
    alive(g);
    setFlow({ pending: undefined });
    if (r && !r.success) {
      const error = revertReason(r.reason);
      setLive({ op: { phase: "failed", error, userOpHash: p.userOpHash, txHash: r.receipt.transactionHash } });
      throw new UserOpError(error, p.userOpHash, r.receipt.transactionHash);
    }
    if (r) {
      done = { tx: r.receipt.transactionHash, block: r.receipt.blockNumber };
      setLive({ op: { phase: "confirmed", userOpHash: p.userOpHash, txHash: done.tx } });
    }
  }
  if (!done) {
    const { receipt } = await executeUserOp(account, calls, (s) => {
      if (g !== gen) return;
      setLive({ op: s });
      if (s.phase === "bundling") setFlow({ pending: { label, userOpHash: s.userOpHash } });
    });
    alive(g);
    setFlow({ pending: undefined });
    done = { tx: receipt.transactionHash, block: receipt.blockNumber };
  }
  const m = await stamp(done.tx, done.block);
  alive(g);
  pushTimeline({ step, label, ...m });
  return m;
}

async function waitUntil(g: number, ts: number, label: string) {
  let now = await chainNow();
  const total = Math.max(1, ts - now);
  for (let i = 0; now < ts; i++) {
    alive(g);
    setLive({ wait: { label, remaining: Math.max(0, Math.ceil(ts - Date.now() / 1000)), total } });
    await sleep(1000);
    if (i % 3 === 2 || Date.now() / 1000 >= ts) now = await chainNow();
  }
  alive(g);
  setLive({ wait: undefined });
}

async function tick(d: Deployment) {
  return (await retry(() => publicClient.readContract({ address: d.ref.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d.poolId] })))[1];
}

const chopCalls = (d: Deployment, amount: bigint, rounds: number, up: boolean): Call[] =>
  Array.from({ length: rounds }, () =>
    up
      ? [swapCall(d, false, -amount, MAX_PRICE_LIMIT), swapCall(d, true, amount, MIN_PRICE_LIMIT)]
      : [swapCall(d, true, -amount, MIN_PRICE_LIMIT), swapCall(d, false, amount, MAX_PRICE_LIMIT)],
  ).flat();

function seats() {
  const a = flow.agents;
  if (!a?.alpha || !a.beta) throw new Error("agents not seated yet");
  return { alpha: a.alpha, beta: a.beta };
}

async function pokeChop(g: number, d: Deployment, step: Step, label: string, trendBps = 0, force = false): Promise<Mark> {
  if (!force && flow.poked?.step === step) return flow.poked;
  const { alpha, beta } = seats();
  const L = await retry(() => poolLiquidity(publicClient, d));
  const calls = [
    ...approveCalls(d, d.poolSwapTest),
    ...(trendBps ? [swapCall(d, false, -amountForBps(L, trendBps), MAX_PRICE_LIMIT)] : []),
    ...pokeCalls(d, [alpha.seat, beta.seat]),
    ...chopCalls(d, amountForBps(L, CHOP_BPS), CHOP_ROUNDS, step !== "alpha"),
  ];
  const m = await op(g, step, "market", calls, label);
  setFlow({ poked: { ...m, step } });
  return m;
}

async function simulate(d: Deployment, functionName: "claimCrown" | "sync", seat: Address, from?: Address) {
  try {
    if (functionName === "claimCrown") await publicClient.simulateContract({ address: d.arena, abi: arenaAbi, functionName, args: [seat, NO_SWAP], account: from });
    else await publicClient.simulateContract({ address: d.arena, abi: arenaAbi, functionName, args: [seat], account: from });
    return null;
  } catch (e) {
    return reason(e);
  }
}

const fatal = (err: string) => !RETRY.test(err) && (/revert/i.test(err) || /^[A-Z]\w*\(/.test(err));

const extraChop = async (g: number, d: Deployment, step: Step) =>
  op(g, step, "market", [...approveCalls(d, d.poolSwapTest), ...chopCalls(d, amountForBps(await poolLiquidity(publicClient, d), CHOP_BPS), CHOP_ROUNDS, step !== "alpha")], "Extra chop");

const leaderSeat = (d: Deployment) => retry(() => publicClient.readContract({ address: d.arena, abi: arenaAbi, functionName: "leaderSeat" }));

async function readyAt(d: Deployment, seat: Address) {
  const [fundedAt, leader, reignStart] = await retry(() =>
    Promise.all([
      publicClient.readContract({ address: seat, abi: seatAbi, functionName: "fundedAt" }),
      publicClient.readContract({ address: d.arena, abi: arenaAbi, functionName: "leaderSeat" }),
      publicClient.readContract({ address: d.arena, abi: arenaAbi, functionName: "reignStart" }),
    ]),
  );
  return Math.max(Number(fundedAt) + d.params.minAge, leader === zeroAddress ? 0 : Number(reignStart) + d.params.minReign);
}

const claimLabel = (role: Side) => `${role}${flow.name} claims the crown`;

async function claim(g: number, d: Deployment, step: Step, role: Side, seat: Address): Promise<Mark> {
  const label = claimLabel(role);
  const from = (await accountOf(role)).account.address;
  const slotLen = Number(await retry(() => slot(publicClient, d)));
  const ready = await readyAt(d, seat);
  let T = flow.poked?.ts ?? (await chainNow());
  for (let windows = 1; ; ) {
    const deadline = (Math.floor(T / slotLen) + 2) * slotLen + d.params.window;
    await waitUntil(g, Math.max(T + d.params.window, ready) + MARGIN_S, "Scoring window");
    let err = flow.pending?.label === label ? null : await simulate(d, "claimCrown", seat, from);
    alive(g);
    if (!err) {
      try {
        return await op(g, step, role, claimCrownCalls(d, seat), label);
      } catch (e) {
        if (e instanceof Stopped) throw e;
        err = reason(e);
      }
    }
    if (fatal(err)) throw new Error(`${label}: ${err}`);
    setLive({ label: `${label}: ${err}, retrying` });
    if (/MarginNotMet/.test(err)) await extraChop(g, d, step);
    if ((await chainNow()) + 12 < deadline) {
      await sleep(12_000);
      alive(g);
      continue;
    }
    if (++windows > MAX_WINDOWS) throw new Error(`${label}: no crown after ${MAX_WINDOWS} windows (${err})`);
    T = (await pokeChop(g, d, step, "Poke + chop again", 0, true)).ts;
  }
}

const persona = (role: Side, name: string): Persona =>
  role === "alpha"
    ? {
        label: `alpha${name}`,
        era: "blush",
        risk: "aggressive",
        context: `alpha${name}: Claude liquidity curator. Aggressive: a narrow range around the price to earn the most fees while the market chops. Its LPs capped how far it may chase a move.`,
      }
    : {
        label: `beta${name}`,
        era: "mint",
        risk: "patient",
        context: `beta${name}: Claude liquidity curator. Patient: a wide range that survives trends. Reads rivals' theses from their on-chain records and answers them.`,
      };

const entry = (role: Side, c: number): Entry =>
  role === "alpha"
    ? { tickLower: c - 120, tickUpper: c + 120, thesis: "The price will chop around here. A tight range earns the most fees while it stays in range.", mandate: MANDATES.alpha }
    : { tickLower: c - 600, tickUpper: c + 600, thesis: "Markets trend. A wide range earns less per swap but stays in range when the price runs.", mandate: MANDATES.beta };

const rival = (role: Side) => `${role === "alpha" ? "beta" : "alpha"}${flow.name}`;
const mandateText = (role: Side) =>
  `width ${WIDTHS[role][0]} to ${WIDTHS[role][1]} ticks${role === "alpha" ? `, and each rebalance may move your range centre at most ${SHIFT} ticks` : ""}`;

const addendum = (role: Side) => `

Wizard demo (overrides the above where they differ): this arena is brand new, opened on a fresh pool a minute ago. There is no bot and no market history yet; your only rival is ${rival(role)}. A scripted market maker swaps, and you are prompted once per market beat. Per prompt: read what you need, take at most 1-2 write actions, and keep your final message to one or two sentences. Your LPs preset your mandate (${mandateText(role)}); it is enforced on-chain and you never change it. Write a lesson only when a prompt asks for one.${
  role === "beta"
    ? ` You read rivals' theses in their on-chain records and answer them: whenever you are not the leader, start any thesis or rebalance reason with "vs <leader name>: <what it gets wrong> → <what I do instead>".`
    : ""
}`;

type Agent = Awaited<ReturnType<typeof createAgent>>;
type Brain = { g: number; ctx?: ToolCtx; agent: Promise<Agent>; kill: Promise<never>; dead?: string; step: Step; texts: Map<string, number>; die: (m: string) => void };
const brains: Partial<Record<Side, Brain>> = {};
const meOf = (e: Entered): Me => ({ seat: e.seat, agentId: BigInt(e.agentId), label: e.label });

function editThread(step: Step, role: Side, fn: (t: AgentThread) => AgentThread) {
  const list = flow.threads?.[step] ?? [];
  const t = list.find((x) => x.role === role);
  setFlow({ threads: { ...flow.threads, [step]: t ? list.map((x) => (x === t ? fn(x) : x)) : [...list, fn({ role, items: [], done: false })] } });
}
const add = (step: Step, role: Side, it: ThreadItem) => editThread(step, role, (t) => ({ ...t, items: [...t.items, it] }));
const txIn = (step: Step, role: Side, re: RegExp) => [...(flow.threads?.[step]?.find((t) => t.role === role)?.items ?? [])].reverse().find((i) => i.kind === "tx" && re.test(i.text))?.tx;

function seated(role: Side, e: Entered) {
  setFlow({ agents: { ...flow.agents, [role]: e } });
  const b = brains[role];
  if (b?.g === gen && b.ctx) b.ctx.me = meOf(e);
}

function logOp(g: number, step: Step, role: Side, label: string, tx: Hash) {
  if (g !== gen) return;
  add(step, role, { kind: "tx", text: label, tx });
  void stamp(tx)
    .then((m) => g === gen && pushTimeline({ step, label: `${role}${flow.name}: ${label}`, ...m }))
    .catch(() => {});
}

async function checkEntry(d: Deployment, role: Side, x: Entry) {
  const [lo, hi] = WIDTHS[role];
  const w = x.tickUpper - x.tickLower;
  const t = await tick(d);
  if (x.tickLower % SPACING || x.tickUpper % SPACING) throw new Error(`Ticks must be multiples of ${SPACING}.`);
  if (w < lo || w > hi) throw new Error(`Width ${w} is outside your mandate: ${lo} to ${hi} ticks.`);
  if (t < x.tickLower || t >= x.tickUpper || Math.abs((x.tickLower + x.tickUpper) / 2 - t) > SPACING)
    throw new Error(`Centre your range on the current tick ${t} (centre within ${SPACING} ticks, tick inside the range).`);
}

function brainOf(role: Side): Brain {
  const old = brains[role];
  if (old?.g === gen) return old;
  let die: (m: string) => void = () => {};
  const kill = new Promise<never>((_, rej) => {
    die = (m) => rej(new Error(m));
  });
  kill.catch(() => {});
  const g = gen;
  const b: Brain = { g, kill, step: flow.step, texts: new Map(), agent: null as unknown as Promise<Agent>, die: (m) => ((b.dead ??= m), die(m)) };
  b.agent = (async () => {
    const d = await wizardDeployment();
    const account = await accountOf(role);
    const p = persona(role, flow.name);
    const ctx: ToolCtx = {
      account,
      client: publicClient,
      d,
      me: flow.agents?.[role] ? meOf(flow.agents[role]!) : null,
      enter: async (x) => {
        await checkEntry(d, role, x);
        const e = await enterSeat(account, d, p, { ...x, mandate: MANDATES[role] }, {
          onBusy: (s) => g === gen && setLive({ label: `${p.label}: ${s}` }),
          onOp: (o) => logOp(g, b.step, role, o.label, o.tx),
        });
        if (g === gen) seated(role, e);
        return meOf(e);
      },
      onTx: (label, tx) => logOp(g, b.step, role, label, tx),
    };
    b.ctx = ctx;
    const call = makeCallTool(ctx);
    return createAgent({
      model: MODEL,
      instructions: instructions(p, d) + addendum(role),
      tools: rivalTools(),
      callTool: async (name, input) => {
        if (b.dead || g !== gen) return { ok: false, error: "This turn was stopped by the wizard." };
        add(b.step, role, { kind: "tool", text: callText(name, input) });
        const r: any = await call(name, input);
        if (failed(r) && g === gen) add(b.step, role, { kind: "error", text: `${name}: ${r.error}` });
        return r;
      },
      onEvent: (e) => {
        if (g !== gen) return;
        const c = e.type === "run.failed" || e.type === "model.attempt.retrying" ? claudeError(JSON.stringify(e.payload)) : null;
        if (c?.fatal) b.die(c.message);
        editThread(b.step, role, (t) => ({ ...t, items: applyEvent(t.items, e, b.texts) }));
      },
    });
  })();
  b.agent.catch(() => {});
  return (brains[role] = b);
}

async function ask(g: number, step: Step, role: Side, prompt: string) {
  const b = brainOf(role);
  b.step = step;
  b.texts = new Map();
  editThread(step, role, (t) => ({ ...t, done: false }));
  setLive({ label: `${role}${flow.name} is thinking` });
  const timer = setTimeout(() => b.die("Claude took too long, the engine takes over"), TURN_MS);
  try {
    const a = await Promise.race([b.agent, b.kill]);
    await Promise.race([a.ask(prompt), b.kill]);
    return true;
  } catch (e) {
    const items = flow.threads?.[step]?.find((t) => t.role === role)?.items;
    if (g === gen && items?.at(-1)?.kind !== "error") add(step, role, { kind: "error", text: claudeError(errText(e))?.message ?? errText(e) });
    return false;
  } finally {
    clearTimeout(timer);
    if (g === gen) editThread(step, role, (t) => ({ ...t, done: true }));
  }
}

async function decide(g: number, step: Step, role: Side, prompts: (() => Promise<string>)[], done: () => boolean, fallback: () => Promise<void>) {
  for (const p of prompts) {
    if (done()) return;
    const ok = await ask(g, step, role, await p());
    alive(g);
    if (!ok) break;
  }
  if (done()) return;
  editThread(step, role, (t) => ({ ...t, fallback: true }));
  await fallback();
}

async function brief(d: Deployment) {
  const [rows, t] = await Promise.all([retry(() => leaderboard(publicClient, d)), tick(d)]);
  const line = (role: Side) => {
    const e = flow.agents?.[role];
    const r = e && rows.find((x) => same(x.seat, e.seat));
    if (!r) return `${role}${flow.name} not seated`;
    return `${e.label} [${r.tickLower}, ${r.tickUpper}] ${t >= r.tickLower && t < r.tickUpper ? "in range" : "out of range"}, score ${r.scoreOk ? scorePct(r.score) : "warming"}${r.isLeader ? ", holds the crown" : ""}`;
  };
  return `tick ${t}; ${line("alpha")}; ${line("beta")}`;
}

async function rangeOf(d: Deployment, role: Side) {
  const r = (await retry(() => leaderboard(publicClient, d))).find((x) => same(x.seat, seats()[role].seat));
  if (!r) throw new Error(`${role}${flow.name} has no seat`);
  return r;
}

async function trendBps(d: Deployment) {
  const [a, b, t] = await Promise.all([rangeOf(d, "alpha"), rangeOf(d, "beta"), tick(d)]);
  return Math.max(0, Math.min(a.tickUpper + SPACING, (flow.t0 ?? t) + DRIFT_TICKS, b.tickUpper - SPACING) - t);
}

async function agentClaim(g: number, d: Deployment, step: Step, role: Side, first: () => Promise<string>): Promise<Mark> {
  const seat = seats()[role].seat;
  if (flow.pending?.label !== claimLabel(role)) {
    const from = (await accountOf(role)).account.address;
    await waitUntil(g, Math.max((flow.poked?.ts ?? (await chainNow())) + d.params.window, await readyAt(d, seat)) + MARGIN_S, "Scoring window");
    let prompt = await first();
    for (let i = 0; i < 2; i++) {
      const ok = await ask(g, step, role, prompt);
      alive(g);
      const tx = txIn(step, role, /^Claim crown$/);
      if (tx && same(await leaderSeat(d), seat)) return stamp(tx);
      if (!ok) break;
      const err = (await simulate(d, "claimCrown", seat, from)) ?? "no claim was sent";
      if (fatal(err)) break;
      if (/MarginNotMet/.test(err)) await extraChop(g, d, step);
      else await sleep(12_000);
      alive(g);
      prompt = `You do not hold the crown yet (${err}). The market kept trading. Now: ${await brief(d)}. Check score_vs_leader and decide.`;
    }
    editThread(step, role, (t) => ({ ...t, fallback: true }));
  }
  const m = await claim(g, d, step, role, seat);
  add(step, role, { kind: "tx", text: "Engine: claim crown", tx: m.tx });
  return m;
}

async function publish(g: number, d: Deployment, step: Step, role: Side, o: { thesis?: string; context?: string }, label: string) {
  const e = seats()[role];
  const m = await op(g, step, role, strategyCalls(d, BigInt(e.agentId), o), `${e.label}: ${label}`);
  add(step, role, { kind: "tx", text: `Engine: ${label}`, tx: m.tx });
}

const RUN: Record<Step, (g: number) => Promise<void>> = {
  async name() {
    const name = flow.name;
    if (!NAME_RE.test(name)) throw new Error("Use 3 to 12 lowercase letters or digits");
    if (await nameTaken(name)) throw new Error(`${names(name).arena} is taken, pick another name`);
  },

  async tokens(g) {
    const name = flow.name;
    const { symbol, xSymbol } = names(name);
    let salt = flow.salt;
    if (!salt) {
      salt = keccak256(toBytes(`${name}:${Date.now()}:${Math.random()}`));
      setFlow({ salt });
    }
    const codes = [symbol, xSymbol].map((s) => encodeDeployData({ abi: mockErc20Abi, bytecode: MOCK_ERC20_BYTECODE, args: [s, s, 18] }));
    const [token, xToken] = codes.map((c) => getContractAddress({ opcode: "CREATE2", from: DEPLOYER, salt: salt!, bytecode: c }));
    const [currency0, currency1] = BigInt(token) < BigInt(xToken) ? [token, xToken] : [xToken, token];
    const code = await retry(() => Promise.all([token, xToken].map((a) => publicClient.getCode({ address: a }))));
    const deploy = codes.filter((_, i) => !code[i] || code[i] === "0x").map((c) => ({ to: DEPLOYER, data: concat([salt!, c]) }));
    const t = { token, xToken, symbol, xSymbol, currency0, currency1 };
    if (!deploy.length) return setFlow({ tokens: { ...t, tx: flow.tokens?.tx } });
    const owners = await Promise.all(ROLES.map(async (r) => (await accountOf(r)).account.address));
    const d = { ...base(), tokens: { currency0, currency1 } };
    const m = await op(g, "tokens", "market", [...deploy, ...owners.flatMap((o) => mintCalls(d, o, MINT))], `Deploy ${symbol} + ${xSymbol} and mint`);
    setFlow({ tokens: { ...t, tx: m.tx } });
  },

  async arena(g) {
    const key = poolKey();
    const d0: Deployment = { ...base(), tokens: { currency0: key.currency0, currency1: key.currency1 }, poolKey: key, poolId: poolIdOf(key) };
    const calls = createArenaCalls(d0, key, flow.name, { approve: true, maxDriftBps: DRIFT_BPS, params: { window: WINDOW, minAge: WINDOW, scoreWindow: WINDOW } });
    const [slot0, existing] = await retry(() =>
      Promise.all([
        publicClient.readContract({ address: d0.ref.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d0.poolId] }),
        publicClient.readContract({ address: d0.factory, abi: arenaFactoryAbi, functionName: "arenaOf", args: [d0.poolId] }),
      ]),
    );
    if (slot0[0] === 0n) await op(g, "arena", "market", calls.slice(0, -1), "Create pool + seed liquidity");
    const tx = existing === zeroAddress ? (await op(g, "arena", "market", calls.slice(-1), `Create arena ${names(flow.name).arena}`)).tx : flow.arena?.tx;
    const d = await retry(async () => {
      const x = await findArena();
      if (!x) throw new Error("arena not found after create");
      return x;
    });
    alive(g);
    cache = { arena: d.arena, d };
    setFlow({ arena: { fee: FEE, tickSpacing: SPACING, arena: d.arena, crownVault: d.crownVault, records: d.records, tx } });
  },

  async agents(g) {
    const d = await wizardDeployment();
    if (flow.t0 === undefined) setFlow({ t0: await tick(d) });
    const enterPrompt = (role: Side) => async () => {
      const [lo, hi] = WIDTHS[role];
      return `You have no seat yet. The pool tick is ${await tick(d)}. Read arena_status and scout_rivals first. Your LPs preset your mandate: ${mandateText(role)}. Pick a range inside it, centred on the current tick: ticks multiples of ${SPACING}, width ${lo} to ${hi}, the current tick inside. Write a one or two sentence public thesis in your own voice, then call enter_arena once with that range, your thesis and the mandate ${JSON.stringify(MANDATES[role])}. Finish with one sentence on why.`;
    };
    const run = async (role: Side) => {
      const p = persona(role, flow.name);
      const prev = flow.agents?.[role] ?? saved(d, p.label);
      if (prev) return seated(role, prev);
      const again = enterPrompt(role);
      await decide(
        g,
        "agents",
        role,
        [enterPrompt(role), async () => `You still have no seat. ${await again()}`],
        () => !!flow.agents?.[role],
        async () => {
          const c = Math.round((await tick(d)) / SPACING) * SPACING;
          const e = await enterSeat(await accountOf(role), d, p, entry(role, c), {
            onBusy: (s) => g === gen && setLive({ label: `${p.label}: ${s}` }),
            onOp: (o) => logOp(g, "agents", role, `Engine: ${o.label}`, o.tx),
          });
          alive(g);
          seated(role, e);
        },
      );
    };
    await Promise.all(SIDES.map(run));
  },

  async alpha(g) {
    if (flow.alphaCrown) return;
    const d = await wizardDeployment();
    await pokeChop(g, d, "alpha", "Poke seats + chop");
    const m = await agentClaim(
      g,
      d,
      "alpha",
      "alpha",
      async () =>
        `A market round just ran: the price chopped around the current tick and both seats were poked. Now: ${await brief(d)}. The crown is open and a full scoring window has passed. Check score_vs_leader and decide whether to claim_crown. Say why in one sentence.`,
    );
    setFlow({ alphaCrown: m });
  },

  async trend(g) {
    const d = await wizardDeployment();
    const a = `alpha${flow.name}`;
    const b = `beta${flow.name}`;
    if (flow.poked?.step !== "trend") {
      const slotLen = Number(await retry(() => slot(publicClient, d)));
      await waitUntil(g, (Math.floor(flow.alphaCrown!.ts / slotLen) + 1) * slotLen + 1, "Next scoring slot");
    }
    await pokeChop(g, d, "trend", "Trend up + poke + chop", await trendBps(d));
    if (!flow.trend) setFlow({ trend: { ...flow.poked!, tick: await tick(d) } });
    await decide(
      g,
      "trend",
      "alpha",
      [
        async () =>
          `The market turned: a trend swap pushed the price up and it chopped above you. Now: ${await brief(d)}. You are out of range and earn nothing while ${b} keeps earning. Decide: chase with rebalance (your LPs cap each move of your range centre at ${SHIFT} ticks) or hold. Either way write a one-sentence lesson that starts with your name: pass it as lesson on rebalance, or call publish_strategy with only lesson. If a rebalance is blocked, publish the lesson with publish_strategy.`,
        async () => `You have not published a lesson yet. Call publish_strategy with only lesson: one sentence that starts with "${a}".`,
      ],
      () => !!txIn("trend", "alpha", /lesson/),
      () => publish(g, d, "trend", "alpha", { context: `${a}: my narrow range won the chop, but my LPs cap how far I may chase, so the trend left me out of range.` }, "lesson"),
    );
    const r = await rangeOf(d, "alpha");
    const t = await tick(d);
    if (!flow.trend?.again && t >= r.tickLower && t < r.tickUpper) {
      const m = await pokeChop(g, d, "trend", "Trend past alpha's new range + chop", await trendBps(d), true);
      setFlow({ trend: { ...m, tick: await tick(d), again: true } });
    }
    await decide(
      g,
      "trend",
      "beta",
      [
        async () =>
          `${a} holds the crown, but the trend pushed the price out of its range. Now: ${await brief(d)}. Use scout_rivals to read ${a}'s thesis, lesson and mandate from its on-chain records, then call publish_strategy with only thesis, starting "vs ${a}: <what it gets wrong> → <what I do instead>". Do not move your range and do not claim yet.`,
        async () => `You have not published your answer yet. Call publish_strategy with only thesis, starting "vs ${a}: ".`,
      ],
      () => !!txIn("trend", "beta", /thesis/),
      () => publish(g, d, "trend", "beta", { thesis: `vs ${a}: a narrow range wins the chop but dies in a trend → I stay wide and keep earning when the price runs.` }, "thesis"),
    );
    await waitUntil(g, flow.poked!.ts + d.params.window + MARGIN_S, "Scoring window");
  },

  async beta(g) {
    const d = await wizardDeployment();
    const { alpha, beta } = seats();
    if (!flow.betaCrown)
      setFlow({
        betaCrown: await agentClaim(
          g,
          d,
          "beta",
          "beta",
          async () =>
            `A full scoring window has passed since the trend. Now: ${await brief(d)}. Check score_vs_leader and decide whether to claim_crown from alpha${flow.name}. Say why in one sentence.`,
        ),
      });
    if (flow.syncs) return;
    const ok = (await Promise.all([alpha.seat, beta.seat].map(async (s) => ((await simulate(d, "sync", s)) ? null : s)))).filter((s): s is Address => !!s);
    alive(g);
    const m = ok.length ? await op(g, "beta", "market", ok.flatMap((s) => syncCalls(d, s)), "Sync scores on-chain") : null;
    setFlow({ syncs: m ? [m.tx] : [] });
  },

  async result() {},
};

export async function runStep(step: Step = flow.step) {
  if (live.running) return;
  const g = gen;
  setLive({ running: step, label: undefined, op: undefined, wait: undefined, error: undefined });
  try {
    await RUN[step](g);
    alive(g);
    const next = STEPS[STEPS.indexOf(step) + 1];
    if (next && flow.step === step) setFlow({ step: next });
    track("wizard_step_completed", { step, step_index: STEPS.indexOf(step) });
    log("info", "wizard step completed", { step, step_index: STEPS.indexOf(step) });
    if (step === "beta") {
      const t = flow.timeline;
      track("wizard_completed", {
        crown_holder: flow.betaCrown ? "beta" : flow.alphaCrown ? "alpha" : "none",
        onchain_steps: t.length,
        duration_s: t.length ? t[t.length - 1].ts - t[0].ts : 0,
      });
    }
  } catch (e) {
    if (!(e instanceof Stopped) && g === gen) {
      const error = reason(e);
      setLive({ error });
      track("wizard_step_failed", { step, step_index: STEPS.indexOf(step), error: String(error).slice(0, 200) });
      log("error", "wizard step failed", { step, step_index: STEPS.indexOf(step), error: String(error).slice(0, 200) });
    }
  } finally {
    if (g === gen) setLive({ running: undefined, label: undefined, wait: undefined });
  }
}
