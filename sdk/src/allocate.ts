import { encodeFunctionData, zeroAddress, type Address, type PublicClient } from "viem";
import { accountantAbi, arenaAbi, mockErc20Abi, vaultAbi } from "./abis";
import { followCreateCalls, migrateCalls, withdrawCalls, type Call } from "./calls";
import type { Deployment } from "./deployment";
import { REIGNS, SCORE, SCORED_AT, STATUS, type Appetite, type Mandate } from "./ens";
import { agent, followVaultOf, seats } from "./read";

export type Candidate = {
  d: Deployment;
  kind: "crown" | "follow";
  agentId: bigint;
  name: string | null;
  vault: Address | null;
  status: string | null;
  scoreBps: number | null;
  reigns: number;
  scoredAt: bigint | null;
  mandate: Mandate | null;
};

export type Holding = { vault: Address; d: Deployment; shares: bigint; value: bigint; exitFee: bigint };

export type Decision =
  | { action: "hold"; reasons: string[]; best: Candidate | null }
  | { action: "prepare"; reasons: string[]; target: Candidate }
  | { action: "move"; reasons: string[]; target: Candidate & { vault: Address }; from: Holding };

export type DecideInput = {
  holding: Holding | null;
  candidates: Candidate[];
  appetite: Appetite;
  block: bigint;
  movesToday: number;
};

const label = (c: Candidate) => `${c.kind === "crown" ? "crown" : c.name ?? `agent ${c.agentId}`}@${c.d.arenaLabel}`;

export function reject(c: Candidate, a: Appetite, block: bigint): string | null {
  if (c.status !== "seated" && c.status !== "crowned") return `status ${c.status ?? "unknown"}`;
  if (c.scoreBps === null) return "no score";
  if (c.scoredAt === null || block - c.scoredAt > BigInt(a.maxStaleBlocks)) return "score stale";
  if (c.reigns < a.minReigns) return `${c.reigns} reigns < ${a.minReigns}`;
  if (!c.mandate) return "no mandate";
  const m = c.mandate;
  if (m.minWidth < a.minWidth) return `mandate min width ${m.minWidth} < your min ${a.minWidth}`;
  if (m.maxWidth > a.maxWidth) return `mandate max width ${m.maxWidth} > your max ${a.maxWidth}`;
  if (m.maxRebalancesPerEpoch > a.maxRebalancesPerEpoch) return `mandate ${m.maxRebalancesPerEpoch} rebalances per epoch > your max ${a.maxRebalancesPerEpoch}`;
  return null;
}

export function decide({ holding, candidates, appetite, block, movesToday }: DecideInput): Decision {
  const ok = candidates.filter((c) => reject(c, appetite, block) === null);
  const best = ok.sort((x, y) => y.scoreBps! - x.scoreBps! || Number(y.kind === "crown") - Number(x.kind === "crown"))[0] ?? null;
  if (!holding) return { action: "hold", reasons: ["no position"], best };
  if (!best) return { action: "hold", reasons: ["no candidate fits appetite", ...candidates.map((c) => `${label(c)} rejected: ${reject(c, appetite, block)}`)], best };
  const current = candidates.find((c) => c.vault?.toLowerCase() === holding.vault.toLowerCase()) ?? null;
  if (current && best.vault?.toLowerCase() === holding.vault.toLowerCase()) return { action: "hold", reasons: [`already in best: ${label(best)}`], best };
  if (movesToday >= appetite.maxMovesPerDay) return { action: "hold", reasons: [`${movesToday} moves today, limit ${appetite.maxMovesPerDay}`], best };
  const why = current ? reject(current, appetite, block) : "current vault is not scored (crown vacant or unknown vault)";
  const costBps = holding.value === 0n ? 0 : Number((holding.exitFee * 10_000n) / holding.value);
  const reasons: string[] = [];
  if (why) reasons.push(`current ${current ? label(current) : holding.vault} unfit: ${why}`);
  else {
    const edge = best.scoreBps! - current!.scoreBps!;
    const need = appetite.minMarginBps + costBps;
    if (edge <= need) return { action: "hold", reasons: [`edge ${edge}bps <= margin ${appetite.minMarginBps} + exit fee ${costBps}bps`], best };
    reasons.push(`${label(best)} beats ${label(current!)} by ${edge}bps > ${need}bps`);
  }
  if (!best.vault) return { action: "prepare", reasons: [...reasons, `create follow vault for ${label(best)}`], target: best };
  return { action: "move", reasons, target: { ...best, vault: best.vault }, from: holding };
}

const num = (s: string | null | undefined) => (s == null || s === "" || Number.isNaN(Number(s)) ? null : Number(s));

export async function candidates(client: PublicClient, arenas: Deployment[]): Promise<Candidate[]> {
  const all = await Promise.all(
    arenas.map(async (d) => {
      const [list, leaderSeat] = await Promise.all([seats(client, d), client.readContract({ address: d.arena, abi: arenaAbi, functionName: "leaderSeat" })]);
      const rows = await Promise.all(
        list
          .filter((s) => s.agentId !== null)
          .map(async (s) => {
            const [a, vault] = await Promise.all([agent(client, d, s.agentId!), followVaultOf(client, d, s.agentId!)]);
            const scoredAt = num(a.texts[SCORED_AT]);
            const c: Candidate = {
              d,
              kind: "follow",
              agentId: s.agentId!,
              name: a.name,
              vault,
              status: a.texts[STATUS] ?? null,
              scoreBps: num(a.texts[SCORE]),
              reigns: num(a.texts[REIGNS]) ?? 0,
              scoredAt: scoredAt === null ? null : BigInt(scoredAt),
              mandate: a.mandate,
            };
            return s.seat === leaderSeat && leaderSeat !== zeroAddress ? [c, { ...c, kind: "crown" as const, vault: d.crownVault }] : [c];
          }),
      );
      return rows.flat();
    }),
  );
  return all.flat();
}

export async function holding(client: PublicClient, user: Address, cs: Candidate[]): Promise<Holding | null> {
  const vaults = [...new Map(cs.filter((c) => c.vault).map((c) => [c.vault!.toLowerCase(), c])).values()];
  const rows = await Promise.all(
    vaults.map(async (c) => {
      const v = { address: c.vault!, abi: vaultAbi } as const;
      const [shares, supply, total] = await client.multicall({
        allowFailure: false,
        contracts: [
          { ...v, functionName: "balanceOf", args: [user] },
          { ...v, functionName: "totalSupply" },
          { ...v, functionName: "totalValue" },
        ],
      });
      return { vault: c.vault!, d: c.d, shares, value: supply === 0n ? 0n : (shares * total) / supply };
    }),
  );
  const top = rows.filter((r) => r.shares > 0n).sort((a, b) => (b.value > a.value ? 1 : -1))[0];
  if (!top) return null;
  const accountant = await client.readContract({ address: top.vault, abi: vaultAbi, functionName: "accountant" });
  const [exitFee] = await client.readContract({
    address: accountant,
    abi: accountantAbi,
    functionName: "previewExitFee",
    args: [user, top.shares],
  });
  return { ...top, exitFee };
}

export function prepareCalls(target: Candidate): Call[] {
  return followCreateCalls(target.d, target.agentId);
}

export async function moveCalls(client: PublicClient, from: Holding, to: Address, toD: Deployment, user: Address): Promise<Call[]> {
  if (from.d.poolId === toD.poolId) return migrateCalls(from.vault, from.shares, to);
  const { result } = await client.simulateContract({ account: user, address: from.vault, abi: vaultAbi, functionName: "withdraw", args: [from.shares, user] });
  const [a0, a1] = result.map((x) => (x * 999n) / 1000n);
  const approve = (token: Address, amount: bigint): Call => ({ to: token, data: encodeFunctionData({ abi: mockErc20Abi, functionName: "approve", args: [to, amount] }) });
  return [
    ...withdrawCalls(from.vault, from.shares, user),
    approve(toD.tokens.currency0, a0),
    approve(toD.tokens.currency1, a1),
    { to, data: encodeFunctionData({ abi: vaultAbi, functionName: "deposit", args: [a0, a1, 0n] }) },
  ];
}
