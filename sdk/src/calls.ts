import { encodeAbiParameters, encodeFunctionData, keccak256, maxUint256, type Address, type Hex, type PublicClient, type TransactionReceipt } from "viem";
import {
  arenaAbi,
  arenaFactoryAbi,
  followVaultAbi,
  identityRegistryAbi,
  lpNamerAbi,
  mockErc20Abi,
  modifyLiquidityTestAbi,
  permissionedResolverAbi,
  poolManagerAbi,
  poolSwapTestAbi,
  scorerAbi,
  vaultAbi,
} from "./abis";
import type { Deployment, PoolKey } from "./deployment";
import { APPETITE, CONTEXT, MANDATE, encodeAppetite, encodeMandate, type Appetite, type Mandate } from "./ens";
import { NO_SWAP, agentRecord, openedSeat, registeredAgent, type SeatOpen } from "./write";

export type Call = { to: Address; value?: bigint; data: Hex };

export const MIN_PRICE_LIMIT = 4295128739n + 1n;
export const MAX_PRICE_LIMIT = 1461446703485210103287273052203988822378723970341n;

const tokens = (d: Deployment) => [d.tokens.currency0, d.tokens.currency1];

export function mintCalls(d: Deployment, to: Address, amount: bigint): Call[] {
  return tokens(d).map((t) => ({ to: t, data: encodeFunctionData({ abi: mockErc20Abi, functionName: "mint", args: [to, amount] }) }));
}

export function approveCalls(d: Deployment, spender: Address): Call[] {
  return tokens(d).map((t) => ({ to: t, data: encodeFunctionData({ abi: mockErc20Abi, functionName: "approve", args: [spender, maxUint256] }) }));
}

export function registerCalls(d: Deployment, uri: string): Call[] {
  return [{ to: d.sepolia.erc8004.identity, data: encodeFunctionData({ abi: identityRegistryAbi, functionName: "register", args: [uri] }) }];
}

export function openSeatCalls(d: Deployment, o: SeatOpen): Call[] {
  const min = o.minShares ?? 0n;
  if (o.agentId !== undefined && !o.label) throw new Error("agent seat needs a label");
  const data =
    o.agentId === undefined
      ? encodeFunctionData({ abi: arenaAbi, functionName: "openSeat", args: [o.tickLower, o.tickUpper, o.amount0Max, o.amount1Max, min] })
      : encodeFunctionData({
          abi: arenaAbi,
          functionName: "openAgentSeat",
          args: [o.agentId, o.label!, o.tickLower, o.tickUpper, o.amount0Max, o.amount1Max, min],
        });
  return [...approveCalls(d, d.arena), { to: d.arena, data }];
}

export function rebalanceCalls(d: Deployment, seat: Address, tickLower: number, tickUpper: number): Call[] {
  return [{ to: d.arena, data: encodeFunctionData({ abi: arenaAbi, functionName: "rebalanceSeat", args: [seat, tickLower, tickUpper, NO_SWAP, NO_SWAP] }) }];
}

export function closeSeatCalls(d: Deployment, seat: Address): Call[] {
  return [{ to: d.arena, data: encodeFunctionData({ abi: arenaAbi, functionName: "closeSeat", args: [seat] }) }];
}

export function claimCrownCalls(d: Deployment, seat: Address): Call[] {
  return [{ to: d.arena, data: encodeFunctionData({ abi: arenaAbi, functionName: "claimCrown", args: [seat, NO_SWAP] }) }];
}

export function abdicateCalls(d: Deployment): Call[] {
  return [{ to: d.arena, data: encodeFunctionData({ abi: arenaAbi, functionName: "abdicate", args: [NO_SWAP] }) }];
}

export function syncCalls(d: Deployment, seat: Address): Call[] {
  return [{ to: d.arena, data: encodeFunctionData({ abi: arenaAbi, functionName: "sync", args: [seat] }) }];
}

export function pokeCalls(d: Deployment, seats: Address[]): Call[] {
  return seats.map((s) => ({ to: d.scorer, data: encodeFunctionData({ abi: scorerAbi, functionName: "poke", args: [s] }) }));
}

export function textCalls(resolver: Address, name: Hex, key: string, value: string): Call[] {
  return [{ to: resolver, data: encodeFunctionData({ abi: permissionedResolverAbi, functionName: "setText", args: [name, key, value] }) }];
}

export function mandateCalls(resolver: Address, name: Hex, m: Mandate): Call[] {
  return [{ to: resolver, data: encodeFunctionData({ abi: permissionedResolverAbi, functionName: "setData", args: [name, MANDATE, encodeMandate(m)] }) }];
}

export function appetiteCalls(resolver: Address, name: Hex, a: Appetite): Call[] {
  return [{ to: resolver, data: encodeFunctionData({ abi: permissionedResolverAbi, functionName: "setData", args: [name, APPETITE, encodeAppetite(a)] }) }];
}

export function claimCalls(d: Deployment, label: string): Call[] {
  if (!d.lpNamer) throw new Error("deployment has no lpNamer");
  return [{ to: d.lpNamer, data: encodeFunctionData({ abi: lpNamerAbi, functionName: "claim", args: [label] }) }];
}

export function adoptMandateCalls(d: Deployment, agentId: bigint): Call[] {
  return [{ to: d.arena, data: encodeFunctionData({ abi: arenaAbi, functionName: "adoptMandate", args: [agentId] }) }];
}

export function swapCall(d: Deployment, zeroForOne: boolean, amountSpecified: bigint, sqrtPriceLimitX96: bigint): Call {
  return {
    to: d.poolSwapTest,
    data: encodeFunctionData({
      abi: poolSwapTestAbi,
      functionName: "swap",
      args: [d.poolKey, { zeroForOne, amountSpecified, sqrtPriceLimitX96 }, { takeClaims: false, settleUsingBurn: false }, "0x"],
    }),
  };
}

export function swapCalls(d: Deployment, zeroForOne: boolean, amountSpecified: bigint, sqrtPriceLimitX96: bigint): Call[] {
  return [...approveCalls(d, d.poolSwapTest), swapCall(d, zeroForOne, amountSpecified, sqrtPriceLimitX96)];
}

export function depositCalls(d: Deployment, vault: Address, amount0Max: bigint, amount1Max: bigint, minShares = 0n): Call[] {
  return [...approveCalls(d, vault), { to: vault, data: encodeFunctionData({ abi: vaultAbi, functionName: "deposit", args: [amount0Max, amount1Max, minShares] }) }];
}

export function withdrawCalls(vault: Address, shares: bigint, to: Address): Call[] {
  return [{ to: vault, data: encodeFunctionData({ abi: vaultAbi, functionName: "withdraw", args: [shares, to] }) }];
}

export function migrateCalls(from: Address, shares: bigint, to: Address, minSharesOut = 0n): Call[] {
  return [{ to: from, data: encodeFunctionData({ abi: vaultAbi, functionName: "migrate", args: [shares, to, minSharesOut] }) }];
}

export function followCreateCalls(d: Deployment, agentId: bigint): Call[] {
  return [{ to: d.factory, data: encodeFunctionData({ abi: arenaFactoryAbi, functionName: "createFollowVault", args: [d.poolId, agentId] }) }];
}

export const SQRT_PRICE_1_1 = 79228162514264337593543950336n;

export const poolIdOf = (k: PoolKey): Hex =>
  keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }],
      [k.currency0, k.currency1, k.fee, k.tickSpacing, k.hooks],
    ),
  );

export function createArenaCalls(d: Deployment, key: PoolKey, label: string, o: { approve?: boolean; liquidity?: bigint; maxRebalCostBps?: number; maxDriftBps?: number; params?: Partial<Deployment["params"]> } = {}): Call[] {
  if (!d.modifyLiquidityTest) throw new Error("deployment has no modifyLiquidityTest");
  const p = { ...d.params, ...o.params };
  return [
    ...(o.approve === false ? [] : approveCalls(d, d.modifyLiquidityTest)),
    { to: d.sepolia.uniswap.poolManager, data: encodeFunctionData({ abi: poolManagerAbi, functionName: "initialize", args: [key, SQRT_PRICE_1_1] }) },
    {
      to: d.modifyLiquidityTest,
      data: encodeFunctionData({
        abi: modifyLiquidityTestAbi,
        functionName: "modifyLiquidity",
        args: [key, { tickLower: -60000, tickUpper: 60000, liquidityDelta: o.liquidity ?? 10n ** 21n, salt: "0x".padEnd(66, "0") as Hex }, "0x"],
      }),
    },
    {
      to: d.factory,
      data: encodeFunctionData({
        abi: arenaFactoryAbi,
        functionName: "createArena",
        args: [
          key,
          {
            seatSize: p.seatSize,
            maxSeats: p.maxSeats,
            window: p.window,
            minAge: p.minAge,
            minReign: p.minReign,
            marginBps: p.marginBps,
            minHalfWidth: p.minHalfWidth,
            perfBps: p.perfBps,
          },
          p.scoreWindow ?? p.window,
          o.maxRebalCostBps ?? 50,
          o.maxDriftBps ?? 50,
          label,
        ],
      }),
    },
  ];
}

export function followSyncCalls(vault: Address): Call[] {
  return [{ to: vault, data: encodeFunctionData({ abi: followVaultAbi, functionName: "sync", args: [NO_SWAP] }) }];
}

export type EnterBatched = {
  label: string;
  uri?: string;
  tickLower: number;
  tickUpper: number;
  amount0Max: bigint;
  amount1Max: bigint;
  context?: string;
};

export async function enterBatched(
  send: (calls: Call[]) => Promise<TransactionReceipt>,
  client: Pick<PublicClient, "readContract">,
  d: Deployment,
  owner: Address,
  o: EnterBatched,
) {
  const receipts: TransactionReceipt[] = [];
  const run = async (calls: Call[]) => {
    const r = await send(calls);
    receipts.push(r);
    return r;
  };

  const agentId = registeredAgent(await run(registerCalls(d, o.uri ?? `data:,${o.label}`)), d, owner);
  if (agentId === null) throw new Error("agent registration not found");

  const seat = openedSeat(
    await run(openSeatCalls(d, { agentId, label: o.label, tickLower: o.tickLower, tickUpper: o.tickUpper, amount0Max: o.amount0Max, amount1Max: o.amount1Max })),
    d,
  );
  if (!seat) throw new Error("seat not found");

  const { resolver, name } = await agentRecord(client, d, agentId);
  if (o.context) await run(textCalls(resolver, name, CONTEXT, o.context));

  return { agentId, seat, name, receipts };
}
