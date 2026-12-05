import {
  abdicate,
  arenaAbi,
  arenaStatus,
  clock,
  confirm,
  crownClaim,
  crownVaultAbi,
  leaderboard,
  poke,
  score,
  seat,
  seatAbi,
  seatRebalance,
  type Deployment,
  type Wallet,
} from "@colosseo/sdk";
import { BaseError, ContractFunctionRevertedError, decodeErrorResult, zeroAddress, type Address, type Hash, type Hex, type PublicClient } from "viem";
import { errText } from "../lib/format";
import type { ToolDef } from "./runtime";

export type ToolCtx = {
  wallet: Wallet;
  client: PublicClient;
  d: Deployment;
  seat: Address;
  agentId: bigint;
  label: string;
  onTx: (label: string, hash: Hash) => void;
};

const none = { type: "object", properties: {}, additionalProperties: false };

export function rivalTools(): ToolDef[] {
  return [
    { name: "arena_status", description: "Pool tick, clock, leader seat, reign start, arena params and crown vault range.", parameters: none },
    { name: "leaderboard", description: "All seats ranked by score: name, range, score (1e18 = 100%), scoreOk, leader flag, canClaim vs leader.", parameters: none },
    { name: "my_seat", description: "Your seat: range, liquidity, value, fundedAt, lastRebalance, score, scoreOk, plus the current block timestamp.", parameters: none },
    { name: "score_vs_leader", description: "Your score vs the leader's over the scoring window, the 10 bps margin, and whether claim_crown would pass the score check.", parameters: none },
    { name: "clock", description: "Current block number and timestamp.", parameters: none },
    {
      name: "rebalance",
      description: "Move your seat to a new range. Ticks must be multiples of 10, tickUpper - tickLower >= 200, at most once per 600s.",
      parameters: {
        type: "object",
        properties: { tickLower: { type: "integer" }, tickUpper: { type: "integer" } },
        required: ["tickLower", "tickUpper"],
        additionalProperties: false,
      },
    },
    { name: "claim_crown", description: "Claim the crown for your seat. Needs seat age >= 1800s, reign age >= 120s, and score > leader + 10 bps.", parameters: none },
    { name: "abdicate", description: "Give up the crown (only if you are the leader). The crown vault returns to full range.", parameters: none },
    { name: "poke", description: "Refresh your seat's score checkpoint.", parameters: none },
  ];
}

const errorsAbi = [...arenaAbi, ...seatAbi, ...crownVaultAbi].filter((x) => x.type === "error");

export function reason(e: unknown) {
  if (e instanceof BaseError) {
    const r = e.walk((x) => x instanceof ContractFunctionRevertedError) as ContractFunctionRevertedError | null;
    if (r?.data) return `${r.data.errorName}(${(r.data.args ?? []).map(String).join(", ")})`;
    const raw = r?.raw ?? (e.walk((x) => typeof (x as { data?: unknown }).data === "string") as { data?: Hex } | null)?.data;
    if (raw && raw.length >= 10) {
      try {
        const x = decodeErrorResult({ abi: errorsAbi, data: raw });
        return `${x.errorName}(${(x.args ?? []).map(String).join(", ")})`;
      } catch {
        return `revert ${raw.slice(0, 10)}`;
      }
    }
  }
  return errText(e);
}

export const plain = (x: unknown) => JSON.parse(JSON.stringify(x, (_, v) => (typeof v === "bigint" ? v.toString() : v)));

export function makeCallTool(ctx: ToolCtx) {
  const { wallet, client, d } = ctx;
  const leaderSeat = () => client.readContract({ address: d.arena, abi: arenaAbi, functionName: "leaderSeat" });

  const write = async (label: string, fn: () => Promise<Hash>) => {
    try {
      const hash = await fn();
      await confirm(wallet, hash);
      ctx.onTx(label, hash);
      return { ok: true, hash };
    } catch (e) {
      return { ok: false, error: reason(e) };
    }
  };

  const tools: Record<string, (input: any) => Promise<unknown>> = {
    arena_status: async () => {
      const s = await arenaStatus(client, d);
      return { clock: s.clock, tick: s.pool.tick, leader: s.leader, leaderSeat: s.leaderSeat, reignStart: s.reignStart, params: s.params, crownVault: s.crownVault, crown: s.crown?.name };
    },
    leaderboard: async () =>
      (await leaderboard(client, d)).map((r) => ({
        rank: r.rank,
        name: r.name,
        seat: r.seat,
        mine: r.seat.toLowerCase() === ctx.seat.toLowerCase(),
        tickLower: r.tickLower,
        tickUpper: r.tickUpper,
        score: r.score,
        scoreOk: r.scoreOk,
        isLeader: r.isLeader,
        vsLeader: r.vsLeader,
      })),
    my_seat: async () => ({ label: ctx.label, ...(await seat(client, d, ctx.seat)), now: (await clock(client)).timestamp }),
    score_vs_leader: async () => {
      const l = await leaderSeat();
      const margin = BigInt(d.params.marginBps) * 10n ** 14n;
      if (l.toLowerCase() === ctx.seat.toLowerCase()) {
        const s = await score(client, d, ctx.seat);
        return { leaderSeat: l, youAreLeader: true, mine: s.seat, leader: s.seat, ok: s.ok, margin, canClaim: false };
      }
      const s = await score(client, d, ctx.seat, l);
      return { leaderSeat: l === zeroAddress ? null : l, mine: s.seat, leader: s.other, ok: s.ok, margin, canClaim: s.ok && s.seat > s.other + margin };
    },
    clock: () => clock(client),
    rebalance: (i: { tickLower: number; tickUpper: number }) =>
      write(`Rebalance ${i.tickLower}→${i.tickUpper}`, () => seatRebalance(wallet, d, ctx.seat, Number(i.tickLower), Number(i.tickUpper))),
    claim_crown: () => write("Claim crown", () => crownClaim(wallet, d, ctx.seat)),
    abdicate: () => write("Abdicate", () => abdicate(wallet, d)),
    poke: () => write("Poke", () => poke(wallet, d, ctx.seat)),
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
