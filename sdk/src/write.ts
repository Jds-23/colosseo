import {
  maxUint256,
  parseEventLogs,
  publicActions,
  zeroAddress,
  type Abi,
  type Account,
  type Address,
  type Chain,
  type ContractFunctionArgs,
  type ContractFunctionName,
  type Hash,
  type PublicClient,
  type TransactionReceipt,
  type Transport,
  type WalletClient,
} from "viem";
import {
  arenaAbi,
  arenaFactoryAbi,
  arenaNamerAbi,
  followVaultAbi,
  identityRegistryAbi,
  mockErc20Abi,
  permissionedResolverAbi,
  scorerAbi,
  vaultAbi,
} from "./abis";
import type { Deployment } from "./deployment";
import { MANDATE, encodeMandate, type Mandate } from "./ens";

export type Wallet = WalletClient<Transport, Chain, Account>;

export const NO_SWAP = { zeroForOne: false, amountSpecified: 0n, sqrtPriceLimitX96: 0n } as const;

export async function send<
  const abi extends Abi,
  name extends ContractFunctionName<abi, "nonpayable" | "payable">,
  const args extends ContractFunctionArgs<abi, "nonpayable" | "payable", name>,
>(wallet: Wallet, c: { address: Address; abi: abi; functionName: name; args?: args }): Promise<Hash> {
  const p = wallet.extend(publicActions);
  const call = { ...c, account: wallet.account } as any;
  const gas = await p.estimateContractGas(call);
  return wallet.writeContract({ ...call, chain: wallet.chain, gas: (gas * 3n) / 2n + 100_000n });
}

export async function confirm(wallet: Wallet, hash: Hash) {
  const r = await wallet.extend(publicActions).waitForTransactionReceipt({ hash });
  if (r.status !== "success") throw new Error(`transaction ${hash} reverted`);
  return r;
}

export function approve(wallet: Wallet, d: Deployment, token: Address, spender: Address, amount: bigint = maxUint256) {
  return send(wallet, { address: token, abi: mockErc20Abi, functionName: "approve", args: [spender, amount] });
}

export async function ensureApprovals(wallet: Wallet, d: Deployment, spender: Address) {
  const p = wallet.extend(publicActions);
  for (const token of [d.tokens.currency0, d.tokens.currency1]) {
    const a = await p.readContract({ address: token, abi: mockErc20Abi, functionName: "allowance", args: [wallet.account.address, spender] });
    if (a < maxUint256 >> 1n) await confirm(wallet, await approve(wallet, d, token, spender));
  }
}

export async function deposit(wallet: Wallet, d: Deployment, vault: Address, amount0Max: bigint, amount1Max: bigint, minShares = 0n) {
  await ensureApprovals(wallet, d, vault);
  return send(wallet, { address: vault, abi: vaultAbi, functionName: "deposit", args: [amount0Max, amount1Max, minShares] });
}

export function withdraw(wallet: Wallet, d: Deployment, vault: Address, shares: bigint, to: Address = wallet.account.address) {
  return send(wallet, { address: vault, abi: vaultAbi, functionName: "withdraw", args: [shares, to] });
}

export function followCreate(wallet: Wallet, d: Deployment, agentId: bigint) {
  return send(wallet, { address: d.factory, abi: arenaFactoryAbi, functionName: "createFollowVault", args: [d.poolId, agentId] });
}

export function followSync(wallet: Wallet, d: Deployment, vault: Address) {
  return send(wallet, { address: vault, abi: followVaultAbi, functionName: "sync", args: [NO_SWAP] });
}

export function agentRegister(wallet: Wallet, d: Deployment, uri: string) {
  return send(wallet, { address: d.sepolia.erc8004.identity, abi: identityRegistryAbi, functionName: "register", args: [uri] });
}

export type SeatOpen = {
  agentId?: bigint;
  label?: string;
  tickLower: number;
  tickUpper: number;
  amount0Max: bigint;
  amount1Max: bigint;
  minShares?: bigint;
};

export async function seatOpen(wallet: Wallet, d: Deployment, o: SeatOpen) {
  await ensureApprovals(wallet, d, d.arena);
  const min = o.minShares ?? 0n;
  if (o.agentId === undefined)
    return send(wallet, { address: d.arena, abi: arenaAbi, functionName: "openSeat", args: [o.tickLower, o.tickUpper, o.amount0Max, o.amount1Max, min] });
  if (!o.label) throw new Error("agent seat needs a label");
  return send(wallet, {
    address: d.arena,
    abi: arenaAbi,
    functionName: "openAgentSeat",
    args: [o.agentId, o.label, o.tickLower, o.tickUpper, o.amount0Max, o.amount1Max, min],
  });
}

export function seatRebalance(wallet: Wallet, d: Deployment, seat: Address, tickLower: number, tickUpper: number) {
  return send(wallet, { address: d.arena, abi: arenaAbi, functionName: "rebalanceSeat", args: [seat, tickLower, tickUpper, NO_SWAP, NO_SWAP] });
}

export function seatClose(wallet: Wallet, d: Deployment, seat: Address) {
  return send(wallet, { address: d.arena, abi: arenaAbi, functionName: "closeSeat", args: [seat] });
}

export async function agentRecord(client: Pick<PublicClient, "readContract">, d: Deployment, agentId: bigint) {
  const [resolver, name] = await Promise.all([
    client.readContract({ address: d.namer, abi: arenaNamerAbi, functionName: "resolverOf", args: [agentId] }),
    client.readContract({ address: d.namer, abi: arenaNamerAbi, functionName: "nameOf", args: [agentId] }),
  ]);
  if (resolver === zeroAddress) throw new Error(`agent ${agentId} has not entered this arena`);
  return { resolver, name };
}

export async function mandateSet(wallet: Wallet, d: Deployment, agentId: bigint, m: Mandate) {
  const { resolver, name } = await agentRecord(wallet.extend(publicActions), d, agentId);
  return send(wallet, { address: resolver, abi: permissionedResolverAbi, functionName: "setData", args: [name, MANDATE, encodeMandate(m)] });
}

export function mandateAdopt(wallet: Wallet, d: Deployment, agentId: bigint) {
  return send(wallet, { address: d.arena, abi: arenaAbi, functionName: "adoptMandate", args: [agentId] });
}

export async function textSet(wallet: Wallet, d: Deployment, agentId: bigint, key: string, value: string) {
  const { resolver, name } = await agentRecord(wallet.extend(publicActions), d, agentId);
  return send(wallet, { address: resolver, abi: permissionedResolverAbi, functionName: "setText", args: [name, key, value] });
}

export function crownClaim(wallet: Wallet, d: Deployment, seat: Address) {
  return send(wallet, { address: d.arena, abi: arenaAbi, functionName: "claimCrown", args: [seat, NO_SWAP] });
}

export function abdicate(wallet: Wallet, d: Deployment) {
  return send(wallet, { address: d.arena, abi: arenaAbi, functionName: "abdicate", args: [NO_SWAP] });
}

export function sync(wallet: Wallet, d: Deployment, seat: Address) {
  return send(wallet, { address: d.arena, abi: arenaAbi, functionName: "sync", args: [seat] });
}

export function poke(wallet: Wallet, d: Deployment, seat: Address) {
  return send(wallet, { address: d.scorer, abi: scorerAbi, functionName: "poke", args: [seat] });
}

export function openedSeat(receipt: TransactionReceipt, d: Deployment) {
  const e = parseEventLogs({ abi: arenaAbi, eventName: "SeatOpened", logs: receipt.logs }).find((l) => l.address.toLowerCase() === d.arena.toLowerCase());
  return e?.args.seat ?? null;
}

export function registeredAgent(receipt: TransactionReceipt, d: Deployment, owner: Address) {
  const e = parseEventLogs({ abi: identityRegistryAbi, eventName: "Transfer", logs: receipt.logs }).find(
    (l) => l.address.toLowerCase() === d.sepolia.erc8004.identity.toLowerCase() && l.args.to.toLowerCase() === owner.toLowerCase(),
  );
  return e?.args.tokenId ?? null;
}

export function createdFollowVault(receipt: TransactionReceipt, d: Deployment) {
  const e = parseEventLogs({ abi: arenaFactoryAbi, eventName: "FollowVaultCreated", logs: receipt.logs }).find((l) => l.address.toLowerCase() === d.factory.toLowerCase());
  return e?.args.vault ?? null;
}
