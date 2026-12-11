export const STEPS = 600;
export const STEP_MS = 60;
export const LO = 80;
export const HI = 120;
export const MIN_WIDTH = 2;
export const MAX_WIDTH = 30;
export const WINDOW = 67;
export const MARGIN = 20;
export const MOVE_COST = 8;
export const UNIT = 0.005;
const REF = HI - LO;
const FEE = 1;
const FLOW = 0.1;
const LVR = 4.5;
const BITE = 1.2;

export type Regime = "calm" | "chop" | "trend";
export type Range = { lo: number; hi: number };
export type Path = { price: number[]; regime: Regime[] };
export type Who = "you" | "kestrel" | "full";

export function rng(seed: number) {
  let s = seed >>> 0 || 1;
  return () => {
    s ^= s << 13;
    s ^= s >>> 17;
    s ^= s << 5;
    return (s >>> 0) / 4294967296;
  };
}

function gauss(r: () => number) {
  return Math.sqrt(-2 * Math.log(r() || 1e-9)) * Math.cos(2 * Math.PI * r());
}

export function makePath(seed: number): Path {
  const r = rng(seed);
  const price = [100];
  const regime: Regime[] = ["calm"];
  let mode: Regime = "calm";
  let left = 70 + Math.floor(r() * 50);
  let anchor = 100;
  let drift = 0;
  const next: Record<Regime, Regime[]> = { calm: ["chop", "trend"], chop: ["calm", "trend"], trend: ["calm", "chop"] };
  for (let i = 1; i <= STEPS; i++) {
    const p = price[i - 1];
    if (--left <= 0) {
      mode = next[mode][r() < 0.5 ? 0 : 1];
      left = 70 + Math.floor(r() * 80);
      anchor = p;
      drift = (p > 100 ? -1 : 1) * (0.07 + r() * 0.05) * (r() < 0.8 ? 1 : -1);
    }
    let d = 0;
    if (mode === "calm") d = 0.07 * gauss(r) + 0.02 * (anchor - p);
    if (mode === "chop") d = 0.32 * gauss(r) + 0.08 * (anchor - p);
    if (mode === "trend") {
      if ((p > HI - 6 && drift > 0) || (p < LO + 6 && drift < 0)) drift = -drift;
      d = drift + 0.12 * gauss(r);
    }
    price.push(Math.min(HI - 2, Math.max(LO + 2, p + d)));
    regime.push(mode);
  }
  return { price, regime };
}

export function inRange(r: Range, p: number) {
  return p >= r.lo && p <= r.hi;
}

export function stepScore(r: Range | null, prev: number, p: number) {
  if (r && !inRange(r, p)) return { fee: 0, lvr: 0 };
  const c = r ? REF / (r.hi - r.lo) : 1;
  const d = p - prev;
  return { fee: FEE * c * (FLOW + Math.abs(d)), lvr: LVR * c ** BITE * d * d };
}

export function clampRange(lo: number, hi: number): Range {
  const w = Math.min(MAX_WIDTH, Math.max(MIN_WIDTH, hi - lo));
  const l = Math.min(HI - w, Math.max(LO, lo));
  return { lo: l, hi: l + w };
}

export type Kestrel = { range: Range; last: number };

export function kestrelStep(k: Kestrel, price: number[], i: number): boolean {
  if (i - k.last < 30) return false;
  const n = Math.min(10, i);
  let vol = 0;
  for (let j = i - n + 1; j <= i; j++) vol += Math.abs(price[j] - price[j - 1]);
  vol /= Math.max(1, n);
  const half = vol < 0.1 ? 2 : 15;
  const p = price[i];
  const w = k.range.hi - k.range.lo;
  const off = Math.abs(p - (k.range.lo + k.range.hi) / 2) > w * 0.3;
  const resize = Math.abs(half * 2 - w) / w > 0.45;
  if (!off && !resize) return false;
  k.range = clampRange(p - half, p + half);
  k.last = i;
  return true;
}

export function windowSum(hist: number[], i: number) {
  return hist[i] - hist[Math.max(0, i - WINDOW)];
}

export type Game = {
  path: Path;
  i: number;
  you: Range;
  trail: Range[];
  kestrel: Kestrel;
  cum: Record<Who, number[]>;
  fees: number;
  lvr: number;
  cost: number;
  inside: number;
  pending: number;
  crown: Who;
  change: { who: Who; at: number } | null;
};

export function newGame(seed: number, you: Range): Game {
  return {
    path: makePath(seed),
    i: 0,
    you,
    trail: [you],
    kestrel: { range: { lo: 97, hi: 103 }, last: 0 },
    cum: { you: [0], kestrel: [0], full: [0] },
    fees: 0,
    lvr: 0,
    cost: 0,
    inside: 0,
    pending: 0,
    crown: "full",
    change: null,
  };
}

export function advance(g: Game) {
  const i = ++g.i;
  const prev = g.path.price[i - 1];
  const p = g.path.price[i];
  const kMoved = kestrelStep(g.kestrel, g.path.price, i - 1);
  const y = stepScore(g.you, prev, p);
  const k = stepScore(g.kestrel.range, prev, p);
  const f = stepScore(null, prev, p);
  g.fees += y.fee;
  g.lvr += y.lvr;
  g.cost += g.pending;
  if (inRange(g.you, p)) g.inside++;
  g.cum.you.push(g.cum.you[i - 1] + y.fee - y.lvr - g.pending);
  g.cum.kestrel.push(g.cum.kestrel[i - 1] + k.fee - k.lvr - (kMoved ? MOVE_COST : 0));
  g.cum.full.push(g.cum.full[i - 1] + f.fee - f.lvr);
  g.pending = 0;
  g.trail.push(g.you);
  if (i < WINDOW) return;
  const bar = windowSum(g.cum[g.crown], i) + MARGIN;
  let best: Who | null = null;
  for (const w of ["you", "kestrel", "full"] as Who[]) {
    if (w !== g.crown && windowSum(g.cum[w], i) > bar && (!best || windowSum(g.cum[w], i) > windowSum(g.cum[best], i))) best = w;
  }
  if (best) {
    g.crown = best;
    g.change = { who: best, at: i };
  }
}

export function edge(g: Game, w: Who) {
  return (g.cum[w][g.i] - g.cum.full[g.i]) * UNIT;
}
