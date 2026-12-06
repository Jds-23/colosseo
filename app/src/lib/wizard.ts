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
  ensAddr,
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
import { enterSeat, saved, type Entered } from "../agents/manager";
import type { Persona } from "../agents/personas";
import { reason, toMandate, type Entry } from "../agents/tools";
import { createSmartAccountClient, storedKey, type SmartAccountClient } from "./aa";
import { deployment, publicClient } from "./env";
import { MOCK_ERC20_BYTECODE } from "./mockErc20Bytecode";
import { UserOpError, executeUserOp, revertReason, type UserOpState } from "./userOp";

export const STEPS = ["name", "tokens", "arena", "agents", "alpha", "trend", "beta", "result"] as const;
export type Step = (typeof STEPS)[number];
export type Role = "market" | "alpha" | "beta";
export type Mark = { tx: Hash; block: bigint; ts: number };
export type TimelineItem = { step: Step; label: string; tx?: Hash; block?: bigint; ts: number };

export type WizardFlow = {
  v: 1;
  step: Step;
  name: string;
  salt?: Hex;
  tokens?: { token: Address; xToken: Address; symbol: string; xSymbol: string; currency0: Address; currency1: Address; tx?: Hash };
  arena?: { fee: number; tickSpacing: number; arena: Address; crownVault: Address; tx?: Hash };
  agents?: { alpha?: Entered; beta?: Entered };
  poked?: Mark & { step: Step };
  alphaCrown?: Mark;
  trend?: Mark & { tick: number };
  betaCrown?: Mark;
  syncs?: Hash[];
  timeline: TimelineItem[];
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
  gen++;
  flow = fresh();
  live = {};
  cache = null;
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

export const names = (name: string) => {
  const arena = `${name}.colosseo.eth`;
  return { symbol: name.toUpperCase(), xSymbol: `x${name.toUpperCase()}`, arena, alpha: `alpha${name}.${arena}`, beta: `beta${name}.${arena}`, crown: `crown.${arena}` };
};

export async function nameTaken(name: string) {
  const r = await ensAddr(publicClient, base(), names(name).arena);
  return !!r && r.addr !== zeroAddress;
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
  return (await retry(() => publicClient.readContract({ address: d.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d.poolId] })))[1];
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

async function claim(g: number, d: Deployment, step: Step, role: "alpha" | "beta", seat: Address): Promise<Mark> {
  const label = `${role}${flow.name} claims the crown`;
  const from = (await accountOf(role)).account.address;
  const slotLen = Number(await retry(() => slot(publicClient, d)));
  const [fundedAt, leader, reignStart] = await retry(() =>
    Promise.all([
      publicClient.readContract({ address: seat, abi: seatAbi, functionName: "fundedAt" }),
      publicClient.readContract({ address: d.arena, abi: arenaAbi, functionName: "leaderSeat" }),
      publicClient.readContract({ address: d.arena, abi: arenaAbi, functionName: "reignStart" }),
    ]),
  );
  const ready = Math.max(Number(fundedAt) + d.params.minAge, leader === zeroAddress ? 0 : Number(reignStart) + d.params.minReign);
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
    if (/MarginNotMet/.test(err)) await op(g, step, "market", [...approveCalls(d, d.poolSwapTest), ...chopCalls(d, amountForBps(await poolLiquidity(publicClient, d), CHOP_BPS), CHOP_ROUNDS, step !== "alpha")], "Extra chop");
    if ((await chainNow()) + 12 < deadline) {
      await sleep(12_000);
      alive(g);
      continue;
    }
    if (++windows > MAX_WINDOWS) throw new Error(`${label}: no crown after ${MAX_WINDOWS} windows (${err})`);
    T = (await pokeChop(g, d, step, "Poke + chop again", 0, true)).ts;
  }
}

const persona = (role: "alpha" | "beta", name: string): Persona =>
  role === "alpha"
    ? { label: `alpha${name}`, era: "blush", risk: "aggressive", bot: true, context: `alpha${name}: rule-based agent, narrow range around the price, earns most while the market chops. No LLM.` }
    : { label: `beta${name}`, era: "mint", risk: "safe", bot: true, context: `beta${name}: rule-based agent, wide range that survives big moves. No LLM.` };

const entry = (role: "alpha" | "beta", c: number): Entry =>
  role === "alpha"
    ? { tickLower: c - 120, tickUpper: c + 120, thesis: "The price will chop around here. A tight range earns the most fees while it stays in range.", mandate: toMandate({ minWidth: 240, maxWidth: 240 }) }
    : { tickLower: c - 600, tickUpper: c + 600, thesis: "Markets trend. A wide range earns less per swap but stays in range when the price runs.", mandate: toMandate({ minWidth: 600, maxWidth: 2400 }) };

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
        publicClient.readContract({ address: d0.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d0.poolId] }),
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
    setFlow({ arena: { fee: FEE, tickSpacing: SPACING, arena: d.arena, crownVault: d.crownVault, tx } });
  },

  async agents(g) {
    const d = await wizardDeployment();
    const c = Math.round((await tick(d)) / SPACING) * SPACING;
    const run = async (role: "alpha" | "beta") => {
      const p = persona(role, flow.name);
      const done = flow.agents?.[role] ?? saved(d, p.label);
      if (done) return done;
      const e = await enterSeat(await accountOf(role), d, p, entry(role, c), {
        onBusy: (s) => g === gen && setLive({ label: `${p.label}: ${s}` }),
        onOp: (o) =>
          void stamp(o.tx)
            .then((m) => g === gen && pushTimeline({ step: "agents", label: `${p.label}: ${o.label}`, ...m }))
            .catch(() => {}),
      });
      alive(g);
      setFlow({ agents: { ...flow.agents, [role]: e } });
      return e;
    };
    await Promise.all([run("alpha"), run("beta")]);
  },

  async alpha(g) {
    if (flow.alphaCrown) return;
    const d = await wizardDeployment();
    await pokeChop(g, d, "alpha", "Poke seats + chop");
    const m = await claim(g, d, "alpha", "alpha", seats().alpha.seat);
    setFlow({ alphaCrown: m });
  },

  async trend(g) {
    const d = await wizardDeployment();
    if (flow.poked?.step !== "trend") {
      const slotLen = Number(await retry(() => slot(publicClient, d)));
      await waitUntil(g, (Math.floor(flow.alphaCrown!.ts / slotLen) + 1) * slotLen + 1, "Next scoring slot");
    }
    const m = await pokeChop(g, d, "trend", "Trend up + poke + chop", TREND_BPS);
    if (!flow.trend) setFlow({ trend: { ...m, tick: await tick(d) } });
    await waitUntil(g, m.ts + d.params.window + MARGIN_S, "Scoring window");
  },

  async beta(g) {
    const d = await wizardDeployment();
    const { alpha, beta } = seats();
    if (!flow.betaCrown) setFlow({ betaCrown: await claim(g, d, "beta", "beta", beta.seat) });
    if (flow.syncs) return;
    const ok = (await Promise.all([alpha.seat, beta.seat].map(async (s) => ((await simulate(d, "sync", s)) ? null : s)))).filter((s): s is Address => !!s);
    alive(g);
    const m = ok.length ? await op(g, "beta", "market", ok.flatMap((s) => syncCalls(d, s)), "Sync scores to ENS") : null;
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
  } catch (e) {
    if (!(e instanceof Stopped) && g === gen) setLive({ error: reason(e) });
  } finally {
    if (g === gen) setLive({ running: undefined, label: undefined, wait: undefined });
  }
}
