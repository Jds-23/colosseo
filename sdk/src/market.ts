import type { PublicClient } from "viem";
import { colosseoHookAbi, scorerAbi, stateViewAbi } from "./abis";
import { MAX_PRICE_LIMIT, MIN_PRICE_LIMIT, approveCalls, swapCall, type Call } from "./calls";
import type { Deployment } from "./deployment";

export async function slot(client: Pick<PublicClient, "readContract">, d: Deployment) {
  return BigInt(await client.readContract({ address: d.scorer, abi: scorerAbi, functionName: "slot" }));
}

export function noiseCalls(d: Deployment, amount: bigint): Call[] {
  return [...approveCalls(d, d.poolSwapTest), swapCall(d, true, -amount, MIN_PRICE_LIMIT), swapCall(d, false, amount, MAX_PRICE_LIMIT)];
}

export async function alignCalls(client: Pick<PublicClient, "readContract">, d: Deployment): Promise<Call[]> {
  const [[h], [s]] = await Promise.all([
    client.readContract({ address: d.hook, abi: colosseoHookAbi, functionName: "closeState", args: [d.poolId] }),
    client.readContract({ address: d.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d.poolId] }),
  ]);
  if (s === h) return [];
  return [...approveCalls(d, d.poolSwapTest), swapCall(d, s > h, -(10n ** 30n), h)];
}

export async function poolLiquidity(client: Pick<PublicClient, "readContract">, d: Deployment) {
  return client.readContract({ address: d.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getLiquidity", args: [d.poolId] });
}

export const amountForBps = (L: bigint, bps: number) => BigInt(Math.round(Number(L) * (Math.sqrt(1 + Math.abs(bps) / 1e4) - 1)));
