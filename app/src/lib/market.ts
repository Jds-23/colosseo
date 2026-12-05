import { MAX_PRICE_LIMIT, MIN_PRICE_LIMIT, alignCalls, approveCalls, colosseoHookAbi, createAdmin, mintCalls, mockErc20Abi, noiseCalls, pokeCalls, scorerAbi, seatAbi, slot, stateViewAbi, swapCall, type Call } from "@colosseo/sdk";
import { formatEther, parseEther, type Address } from "viem";
import { cheats, createSmartAccountClient, storedKey, type SmartAccountClient } from "./aa";
import { adminUrl, deployment as d, publicClient } from "./env";
import { executeUserOp, type UserOpState } from "./userOp";

export const NOISE = parseEther("60");
const MINT = parseEther("1000000");
const Q128 = 2n ** 128n;
const WAD = 10n ** 18n;

export const admin = adminUrl && cheats && d ? createAdmin(adminUrl, d) : null;

let market: Promise<SmartAccountClient> | null = null;
export const marketClient = () => (market ??= createSmartAccountClient(storedKey("colosseo.market")));

async function topUp(me: Address): Promise<Call[]> {
  const bal = await publicClient.readContract({ address: d!.tokens.currency0, abi: mockErc20Abi, functionName: "balanceOf", args: [me] });
  return bal < NOISE * 20n ? mintCalls(d!, me, MINT) : [];
}

export type Regime = { name: string; chop: bigint; trend: bigint; jitter: bigint; align: boolean };

export const REGIMES: Regime[] = [
  { name: "calm", chop: parseEther("20"), trend: 0n, jitter: parseEther("2"), align: true },
  { name: "choppy", chop: parseEther("60"), trend: 0n, jitter: parseEther("15"), align: true },
  { name: "trend up", chop: parseEther("20"), trend: parseEther("15"), jitter: parseEther("4"), align: false },
  { name: "trend down", chop: parseEther("20"), trend: -parseEther("15"), jitter: parseEther("4"), align: false },
];

export const SEED = Number(new URLSearchParams(location.search).get("seed") ?? 40) >>> 0;
const prng = (s: number) => () => {
  s = (Math.imul(s ^ (s >>> 15), 2246822507) + 0x6d2b79f5) >>> 0;
  return s / 2 ** 32;
};
const rand = prng(SEED);
const jit = prng(SEED ^ 0x9e3779b9);
const schedule: Regime[] = [];

export function regimeFor(round: number) {
  while (schedule.length < round) {
    const prev = schedule.at(-1);
    let next = REGIMES[Math.floor(rand() * REGIMES.length)];
    while (next === prev) next = REGIMES[Math.floor(rand() * REGIMES.length)];
    schedule.push(...Array(3 + Math.floor(rand() * 3)).fill(next));
  }
  return schedule[round - 1];
}

function regimeCalls(r: Regime): Call[] {
  const calls = r.chop ? noiseCalls(d!, r.chop) : approveCalls(d!, d!.poolSwapTest);
  const move = r.trend + (r.jitter * BigInt(Math.round((jit() * 2 - 1) * 1000))) / 1000n;
  if (move > 0n) calls.push(swapCall(d!, false, -move, MAX_PRICE_LIMIT));
  if (move < 0n) calls.push(swapCall(d!, true, move, MIN_PRICE_LIMIT));
  return calls;
}

export type SeatRound = { seat: Address; inRange: boolean; edgeBps: number; lvrBps: number };
export type MarketRound = { round: number; regime: string; tickStart: number; tickEnd: number; swaps: number; volume: number; seats: SeatRound[] };

export const history: MarketRound[] = [];

const tick = async () => (await publicClient.readContract({ address: d!.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d!.poolId] }))[1];

async function snap(seats: Address[]) {
  return Promise.all(
    seats.map(async (seat) => {
      const [lo, hi, l, value, book] = await Promise.all([
        publicClient.readContract({ address: seat, abi: seatAbi, functionName: "tickLower" }),
        publicClient.readContract({ address: seat, abi: seatAbi, functionName: "tickUpper" }),
        publicClient.readContract({ address: seat, abi: seatAbi, functionName: "liquidity" }),
        publicClient.readContract({ address: seat, abi: seatAbi, functionName: "totalValue" }),
        publicClient.readContract({ address: d!.scorer, abi: scorerAbi, functionName: "books", args: [seat] }),
      ]);
      const [lvr] = await publicClient.readContract({ address: d!.hook, abi: colosseoHookAbi, functionName: "lvrGrowthInside", args: [d!.poolId, lo, hi] });
      return { seat, lo, hi, l, value, i: book[0], lvr };
    }),
  );
}

const bps = (x: bigint, value: bigint) => (value ? Number((x * 1_000_000n) / value) / 100 : 0);

export type MarketOp = { label: string; calls: number; userOpHash: `0x${string}`; txHash: `0x${string}` };

export async function pokeSeats(seats: Address[]) {
  if (seats.length) await executeUserOp(await marketClient(), pokeCalls(d!, seats));
}

export async function whilePoking<T>(seats: Address[], work: Promise<T>): Promise<T> {
  let inflight: Promise<void> | null = null;
  const t = setInterval(() => {
    inflight ??= pokeSeats(seats)
      .catch(() => {})
      .finally(() => (inflight = null));
  }, 60_000);
  try {
    return await work;
  } finally {
    clearInterval(t);
    await inflight;
  }
}

export async function marketRound(o: { rounds: number; align: boolean; seats: Address[]; regime?: Regime; round?: number; onState?: (s: UserOpState) => void }) {
  const client = await marketClient();
  const ops: MarketOp[] = [];
  const run = async (label: string, calls: Call[]) => {
    if (!calls.length) return;
    const { receipt, userOpHash } = await executeUserOp(client, calls, o.onState);
    ops.push({ label, calls: calls.length, userOpHash, txHash: receipt.transactionHash });
  };
  const r = o.regime;
  const [tickStart, before] = await Promise.all([tick(), r ? snap(o.seats) : []]);
  const step = admin ? (await slot(publicClient, d!)) / BigInt(Math.max(o.rounds, 1)) : 0n;
  let swaps = 0;
  let volume = 0n;
  for (let i = 0; i < o.rounds; i++) {
    if (admin) await admin.timeSkip(step);
    const calls = r ? regimeCalls(r) : noiseCalls(d!, NOISE);
    swaps += r ? (r.chop ? 2 : 0) + (r.trend || r.jitter ? 1 : 0) : 2;
    volume += r ? r.chop * 2n + (r.trend < 0n ? -r.trend : r.trend) : NOISE * 2n;
    await run(r ? "Market swaps" : "Swap noise", [...(i === 0 ? await topUp(client.account.address) : []), ...calls]);
  }
  const align = r ? r.align && o.align : o.align;
  await run(align ? "Align + poke" : "Poke seats", [...(align ? await alignCalls(publicClient, d!) : []), ...pokeCalls(d!, o.seats)]);
  if (r) {
    const [tickEnd, after] = await Promise.all([tick(), snap(o.seats)]);
    history.push({
      round: o.round ?? history.length + 1,
      regime: r.name,
      tickStart,
      tickEnd,
      swaps,
      volume: Number(formatEther(volume)),
      seats: after.flatMap((a) => {
        const b = before.find((x) => x.seat === a.seat);
        if (!b || b.lo !== a.lo || b.hi !== a.hi) return [];
        return [{ seat: a.seat, inRange: tickEnd >= a.lo && tickEnd < a.hi, edgeBps: bps(a.i - b.i, WAD), lvrBps: bps((a.l * (a.lvr - b.lvr)) / Q128, a.value) }];
      }),
    });
    if (history.length > 20) history.shift();
  }
  return { ops, skipped: step * BigInt(o.rounds) };
}
