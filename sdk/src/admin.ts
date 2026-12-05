import { createPublicClient, http, MethodNotFoundRpcError, toHex, type Address } from "viem";
import { chainOf, type Deployment } from "./deployment";

export function createAdmin(url: string, d: Deployment) {
  const client = createPublicClient({ chain: chainOf(d), transport: http(url) });
  const rpc = (method: string, params: unknown[]) => client.request({ method: method as any, params: params as any });

  const clock = async () => {
    const b = await client.getBlock();
    return { block: b.number, timestamp: b.timestamp };
  };

  const rpcOr = (method: string, fallback: string, params: unknown[]) =>
    rpc(method, params).catch((e) => {
      if (e?.code !== MethodNotFoundRpcError.code) throw e;
      return rpc(fallback, params);
    });

  const setBalance = (addr: Address, wei: bigint) => rpcOr("tenderly_setBalance", "anvil_setBalance", [addr, toHex(wei)]);

  const timeSkip = async (secs: bigint | number) => {
    await rpc("evm_increaseTime", [toHex(BigInt(secs))]);
    await rpc("evm_mine", []);
    return { skipped: BigInt(secs), clock: await clock() };
  };

  const mine = async (n: bigint | number) => {
    await rpcOr("evm_increaseBlocks", "anvil_mine", [toHex(BigInt(n))]);
    return { mined: BigInt(n), clock: await clock() };
  };

  return { client, clock, setBalance, timeSkip, mine };
}

export type Admin = ReturnType<typeof createAdmin>;
