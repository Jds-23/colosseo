import {
  CONTEXT,
  THESIS,
  abdicateCalls,
  adoptMandateCalls,
  agentName,
  agentRecord,
  arenaAbi,
  arenaStatus,
  claimCrownCalls,
  clock,
  leaderboard,
  mandateCalls,
  pokeCalls,
  rebalanceCalls,
  score,
  seat,
  textCalls,
  type Call,
  type Deployment,
  type Mandate,
} from "@colosseo/sdk";
import { BaseError, ContractFunctionRevertedError, zeroAddress, type Address, type Hash, type Hex, type PublicClient } from "viem";
import type { SmartAccountClient } from "../lib/aa";
import { errText } from "../lib/format";
import { REGIMES, historyOf } from "../lib/market";
import { toast } from "../lib/toasts";
import { executeUserOp, revertReason } from "../lib/userOp";
import type { ToolDef } from "./runtime";

export type Me = { seat: Address; agentId: bigint; label: string };
export type Entry = { tickLower: number; tickUpper: number; thesis: string; mandate: Mandate };

export type ToolCtx = {
  account: SmartAccountClient;
  client: PublicClient;
  d: Deployment;
  me: Me | null;
  enter: (e: Entry) => Promise<Me>;
  onTx: (label: string, tx: Hash, userOp: Hash, calls: number) => void;
  onRegime?: (regime: string) => void;
};

const REGIME_NAMES = REGIMES.map((r) => r.name);
const none = { type: "object", properties: {}, additionalProperties: false };
const int = { type: "integer" };
const mandateSchema = {
  type: "object",
  properties: { minWidth: int, maxWidth: int, maxTickShift: int, maxRebalancesPerEpoch: int, epochLength: int, minRebalanceInterval: int },
  additionalProperties: false,
};

export function rivalTools(): ToolDef[] {
  return [
    { name: "arena_status", description: "Pool tick, clock, leader seat, reign start, arena params and crown vault range.", parameters: none },
    { name: "leaderboard", description: "All seats ranked by score: name, range, score (1e18 = 100%), scoreOk, leader flag.", parameters: none },
    {
      name: "scout_rivals",
      description: "Every other seat: ENS name, public thesis, mandate (and when it is active), range, score, and its edge/LVR in bps over recent market rounds.",
      parameters: none,
    },
    {
      name: "market_history",
      description: "Recent market rounds, oldest first: pool tick at start and end, swaps, volume, and per seat (by name) whether it ended in range, its edge vs the benchmark and its LVR, in bps.",
      parameters: none,
    },
    { name: "my_seat", description: "Your seat: range, liquidity, value, fundedAt, lastRebalance, score, your thesis and mandate, plus the current block timestamp.", parameters: none },
    { name: "score_vs_leader", description: "Your score and the leader's over the scoring window, the claim margin, and your seat age.", parameters: none },
    { name: "clock", description: "Current block number and timestamp.", parameters: none },
    {
      name: "enter_arena",
      description: "Enter once: open your seat at [tickLower, tickUpper] and publish your thesis and mandate to ENS, adopting the mandate on-chain.",
      parameters: {
        type: "object",
        properties: { tickLower: int, tickUpper: int, thesis: { type: "string" }, mandate: mandateSchema },
        required: ["tickLower", "tickUpper", "thesis", "mandate"],
        additionalProperties: false,
      },
    },
    {
      name: "publish_strategy",
      description:
        "Update your public thesis and/or replace your mandate. A new mandate locks your rebalances until it becomes active. Optional lesson: one sentence on what your last result taught you, written to your ENS agent-context.",
      parameters: { type: "object", properties: { thesis: { type: "string" }, mandate: mandateSchema, lesson: { type: "string" } }, additionalProperties: false },
    },
    {
      name: "rebalance",
      description:
        "Move your seat to a new range. Must satisfy tick spacing, min width, cooldown and your active mandate. regime and reason are written to your ENS description in the same userOp as the move. Optional lesson: one sentence on what your last result taught you, written to your ENS agent-context.",
      parameters: {
        type: "object",
        properties: { tickLower: int, tickUpper: int, regime: { type: "string", enum: REGIME_NAMES }, reason: { type: "string" }, lesson: { type: "string" } },
        required: ["tickLower", "tickUpper", "regime", "reason"],
        additionalProperties: false,
      },
    },
    { name: "claim_crown", description: "Claim the crown for your seat.", parameters: none },
    { name: "abdicate", description: "Give up the crown (only if you are the leader). The crown vault returns to full range.", parameters: none },
    { name: "poke", description: "Refresh your seat's score checkpoint.", parameters: none },
  ];
}

export function reason(e: unknown) {
  if (e instanceof BaseError) {
    const r = e.walk((x) => x instanceof ContractFunctionRevertedError) as ContractFunctionRevertedError | null;
    if (r?.data) return `${r.data.errorName}(${(r.data.args ?? []).map(String).join(", ")})`;
    const raw = r?.raw ?? (e.walk((x) => typeof (x as { data?: unknown }).data === "string") as { data?: Hex } | null)?.data;
    if (raw && raw.length >= 10) return revertReason(raw);
  }
  const details = (e as { details?: string })?.details;
  return details ? `${errText(e)} ${details}`.slice(0, 300) : errText(e);
}

export const plain = (x: unknown) => JSON.parse(JSON.stringify(x, (_, v) => (typeof v === "bigint" ? v.toString() : v)));

export const toMandate = (m: Partial<Record<keyof Mandate, unknown>> = {}): Mandate => {
  const n = (k: keyof Mandate) => Math.max(0, Math.trunc(Number(m[k] ?? 0)) || 0);
  return {
    minWidth: n("minWidth"),
    maxWidth: n("maxWidth"),
    maxTickShift: n("maxTickShift"),
    maxRebalancesPerEpoch: Math.min(255, n("maxRebalancesPerEpoch")),
    minRebalanceInterval: n("minRebalanceInterval"),
    epochLength: n("epochLength"),
  };
};

export function strategyCalls(d: Deployment, resolver: Address, name: Hex, agentId: bigint, o: { thesis?: string; mandate?: Mandate; context?: string }): Call[] {
  return [
    ...(o.context ? textCalls(resolver, name, CONTEXT, o.context) : []),
    ...(o.thesis ? textCalls(resolver, name, THESIS, o.thesis) : []),
    ...(o.mandate ? [...mandateCalls(resolver, name, o.mandate), ...adoptMandateCalls(d, agentId)] : []),
  ];
}

export function makeCallTool(ctx: ToolCtx) {
  const { account, client, d } = ctx;
  const leaderSeat = () => client.readContract({ address: d.arena, abi: arenaAbi, functionName: "leaderSeat" });
  const mine = (s: string) => !!ctx.me && s.toLowerCase() === ctx.me.seat.toLowerCase();
  const short = (n: string | null) => n?.split(".")[0] ?? null;

  const write = async (label: string, calls: Call[]) => {
    try {
      const { receipt, userOpHash } = await executeUserOp(account, calls);
      ctx.onTx(label, receipt.transactionHash, userOpHash, calls.length);
      return { ok: true, tx: receipt.transactionHash, userOp: userOpHash };
    } catch (e) {
      return { ok: false, error: reason(e) };
    }
  };

  const seated =
    <T>(fn: (me: Me, input: any) => Promise<T>) =>
    (input: any) =>
      ctx.me ? fn(ctx.me, input) : Promise.resolve({ ok: false, error: "You have no seat yet. Call enter_arena first." });

  const learned = (me: Me, r: { ok: boolean; tx?: Hash }, lesson?: string, thesis?: string) => {
    if (r.ok && (lesson || thesis))
      toast({ title: lesson ? `${me.label} lesson: ${lesson}` : `${me.label} updated thesis`, body: thesis, tx: r.tx, ens: agentName(d, me.label), arena: d.arenaLabel });
  };

  const names = async () => Object.fromEntries((await leaderboard(client, d)).map((r) => [r.seat.toLowerCase(), short(r.name)]));

  const tools: Record<string, (input: any) => Promise<unknown>> = {
    arena_status: async () => {
      const s = await arenaStatus(client, d);
      return { clock: s.clock, tick: s.pool.tick, tickSpacing: d.poolKey.tickSpacing, leader: s.leader, leaderSeat: s.leaderSeat, reignStart: s.reignStart, params: s.params, crownVault: s.crownVault, crown: s.crown?.name };
    },
    leaderboard: async () =>
      (await leaderboard(client, d)).map((r) => ({
        rank: r.rank,
        name: short(r.name),
        seat: r.seat,
        mine: mine(r.seat),
        tickLower: r.tickLower,
        tickUpper: r.tickUpper,
        score: r.score,
        scoreOk: r.scoreOk,
        isLeader: r.isLeader,
      })),
    scout_rivals: async () =>
      (await leaderboard(client, d))
        .filter((r) => !mine(r.seat))
        .map((r) => ({
          name: short(r.name),
          seat: r.seat,
          context: r.agent?.texts[CONTEXT] ?? null,
          thesis: r.agent?.texts[THESIS] ?? null,
          mandate: r.agent?.mandate ?? null,
          mandateActiveAt: r.agent?.mandatePin?.activeAt || null,
          tickLower: r.tickLower,
          tickUpper: r.tickUpper,
          lastRebalance: r.lastRebalance,
          score: r.score,
          scoreOk: r.scoreOk,
          isLeader: r.isLeader,
          reigns: r.reigns,
          recent: historyOf(d).slice(-5).flatMap((h) => h.seats.filter((s) => s.seat === r.seat).map(({ inRange, edgeBps, lvrBps }) => ({ round: h.round, inRange, edgeBps, lvrBps }))),
        })),
    market_history: async () => {
      const n = await names();
      return historyOf(d).map(({ regime: _, seats, ...h }) => ({
        ...h,
        move: h.tickEnd - h.tickStart,
        seats: seats.map(({ seat, ...s }) => ({ name: n[seat.toLowerCase()] ?? seat, ...s })),
      }));
    },
    my_seat: seated(async (me) => {
      const [s, now, rows] = await Promise.all([seat(client, d, me.seat), clock(client), leaderboard(client, d)]);
      const a = rows.find((r) => mine(r.seat))?.agent;
      return { label: me.label, ...s, thesis: a?.texts[THESIS] ?? null, mandate: a?.mandate ?? null, mandateActiveAt: a?.mandatePin?.activeAt || null, now: now.timestamp };
    }),
    score_vs_leader: seated(async (me) => {
      const [l, s, now] = await Promise.all([leaderSeat(), seat(client, d, me.seat), clock(client)]);
      const margin = BigInt(d.params.marginBps) * 10n ** 14n;
      const age = now.timestamp - s.fundedAt;
      if (mine(l)) return { youAreLeader: true, mine: s.score, ok: s.scoreOk, margin, seatAge: age };
      const v = await score(client, d, me.seat, l);
      return { leaderSeat: l === zeroAddress ? null : l, youAreLeader: false, mine: v.seat, leader: v.other, ok: v.ok, margin, seatAge: age };
    }),
    clock: () => clock(client),
    enter_arena: async (i: { tickLower: number; tickUpper: number; thesis: string; mandate: Record<string, unknown> }) => {
      if (ctx.me) return { ok: false, error: "You already have a seat." };
      try {
        ctx.me = await ctx.enter({ tickLower: Number(i.tickLower), tickUpper: Number(i.tickUpper), thesis: String(i.thesis ?? ""), mandate: toMandate(i.mandate) });
        return { ok: true, seat: ctx.me.seat, name: ctx.me.label };
      } catch (e) {
        return { ok: false, error: reason(e) };
      }
    },
    publish_strategy: seated(async (me, i: { thesis?: string; mandate?: Record<string, unknown>; lesson?: string }) => {
      if (!i.thesis && !i.mandate && !i.lesson) return { ok: false, error: "Nothing to publish." };
      const { resolver, name } = await agentRecord(client, d, me.agentId);
      const label = `Publish ${[i.thesis && "thesis", i.mandate && "mandate", i.lesson && "lesson"].filter(Boolean).join(" + ")}`;
      const r = await write(label, strategyCalls(d, resolver, name, me.agentId, { thesis: i.thesis, mandate: i.mandate && toMandate(i.mandate), context: i.lesson }));
      learned(me, r, i.lesson, i.thesis);
      return r;
    }),
    rebalance: seated(async (me, i: { tickLower: number; tickUpper: number; regime: string; reason: string; lesson?: string }) => {
      if (!REGIME_NAMES.includes(i.regime)) return { ok: false, error: `regime must be one of ${REGIME_NAMES.join(", ")}` };
      if (!i.reason) return { ok: false, error: "reason is required" };
      const { resolver, name } = await agentRecord(client, d, me.agentId);
      const r = await write(`Rebalance ${i.tickLower}→${i.tickUpper} + reason${i.lesson ? " + lesson" : ""}`, [
        ...textCalls(resolver, name, THESIS, `${i.regime}: ${i.reason}`),
        ...(i.lesson ? textCalls(resolver, name, CONTEXT, i.lesson) : []),
        ...rebalanceCalls(d, me.seat, Number(i.tickLower), Number(i.tickUpper)),
      ]);
      if (r.ok) ctx.onRegime?.(i.regime);
      learned(me, r, i.lesson, `${i.regime}: ${i.reason}`);
      const blocked = !r.ok && r.error?.match(/WidthTooSmall|WidthTooLarge|ShiftTooFar|TooManyRebalances|MandateTooSoon/)?.[0];
      if (blocked) toast({ title: `${me.label} blocked by its mandate`, body: blocked, ens: agentName(d, me.label), arena: d.arenaLabel, key: `${me.label}-${Date.now()}` });
      return r;
    }),
    claim_crown: seated((me) => write("Claim crown", claimCrownCalls(d, me.seat))),
    abdicate: seated(() => write("Abdicate", abdicateCalls(d))),
    poke: seated((me) => write("Poke", pokeCalls(d, [me.seat]))),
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
