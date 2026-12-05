import { approve, mockErc20Abi, type Wallet } from "@colosseo/sdk";
import type { Address, Hash, TransactionReceipt } from "viem";
import { deployment as d, publicClient } from "./env";

type Send = (wallet: Wallet, label: string, fn: () => Promise<Hash>) => Promise<TransactionReceipt>;

export async function approveBoth(wallet: Wallet, send: Send, spender: Address, need0: bigint, need1: bigint) {
  const pairs = [
    [d!.tokens.currency0, need0, "token0"],
    [d!.tokens.currency1, need1, "token1"],
  ] as const;
  for (const [token, need, name] of pairs) {
    if (need === 0n) continue;
    const a = await publicClient.readContract({ address: token, abi: mockErc20Abi, functionName: "allowance", args: [wallet.account.address, spender] });
    if (a < need) await send(wallet, `Approve ${name}`, () => approve(wallet, d!, token, spender));
  }
}
