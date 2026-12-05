import { approveCalls, mockErc20Abi, type Call } from "@colosseo/sdk";
import { maxUint256, type Address } from "viem";
import { deployment as d, publicClient } from "./env";

export async function approvalCalls(owner: Address, spender: Address): Promise<Call[]> {
  const tokens = [d!.tokens.currency0, d!.tokens.currency1];
  const allowances = await Promise.all(tokens.map((t) => publicClient.readContract({ address: t, abi: mockErc20Abi, functionName: "allowance", args: [owner, spender] })));
  return approveCalls(d!, spender).filter((_, i) => allowances[i] < maxUint256 >> 1n);
}
