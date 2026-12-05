import { encodeFunctionData, maxUint256, publicActions, type Address, type Hash, type Hex, type PublicClient } from "viem";
import { encodeExecuteData } from "viem/experimental/erc7821";
import { arenaAbi, identityRegistryAbi, mockErc20Abi, permissionedResolverAbi } from "./abis";
import type { Deployment } from "./deployment";
import { CONTEXT } from "./ens";
import { agentRecord, confirm, openedSeat, registeredAgent, type Wallet } from "./write";

export type Call = { to: Address; value?: bigint; data: Hex };

const delegatedCode = (d: Deployment, code?: Hex) => !!d.burnerDelegate && code?.toLowerCase() === `0xef0100${d.burnerDelegate.slice(2)}`.toLowerCase();

export async function isDelegated(client: PublicClient, d: Deployment, addr: Address) {
  return delegatedCode(d, await client.getCode({ address: addr }));
}

export async function batch(wallet: Wallet, d: Deployment, calls: Call[]): Promise<Hash> {
  if (!d.burnerDelegate) throw new Error("deployment has no burnerDelegate");
  const p = wallet.extend(publicActions);
  const authorizationList = delegatedCode(d, await p.getCode({ address: wallet.account.address }))
    ? undefined
    : [await wallet.signAuthorization({ account: wallet.account, contractAddress: d.burnerDelegate, executor: "self" })];
  const tx = {
    account: wallet.account,
    to: wallet.account.address,
    data: encodeExecuteData({ calls: calls.map((c) => ({ to: c.to, value: c.value ?? 0n, data: c.data })) }),
    authorizationList,
  };
  const gas = await p.estimateGas(tx);
  return wallet.sendTransaction({ ...tx, chain: wallet.chain, gas: (gas * 3n) / 2n + 100_000n });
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

export async function enterBatched(wallet: Wallet, d: Deployment, o: EnterBatched) {
  const owner = wallet.account.address;
  const hashes: Hash[] = [];
  const run = async (calls: Call[]) => {
    const h = await batch(wallet, d, calls);
    hashes.push(h);
    return confirm(wallet, h);
  };

  const r1 = await run([
    { to: d.sepolia.erc8004.identity, data: encodeFunctionData({ abi: identityRegistryAbi, functionName: "register", args: [o.uri ?? `data:,${o.label}`] }) },
  ]);
  const agentId = registeredAgent(r1, d, owner);
  if (agentId === null) throw new Error("agent registration not found");

  const approve = (token: Address): Call => ({
    to: token,
    data: encodeFunctionData({ abi: mockErc20Abi, functionName: "approve", args: [d.arena, maxUint256] }),
  });
  const r2 = await run([
    approve(d.tokens.currency0),
    approve(d.tokens.currency1),
    {
      to: d.arena,
      data: encodeFunctionData({
        abi: arenaAbi,
        functionName: "openAgentSeat",
        args: [agentId, o.label, o.tickLower, o.tickUpper, o.amount0Max, o.amount1Max, 0n],
      }),
    },
  ]);
  const seat = openedSeat(r2, d);
  if (!seat) throw new Error("seat not found");

  const { resolver, name } = await agentRecord(wallet, d, agentId);
  if (o.context)
    await run([{ to: resolver, data: encodeFunctionData({ abi: permissionedResolverAbi, functionName: "setText", args: [name, CONTEXT, o.context] }) }]);

  return { agentId, seat, name, hashes };
}
