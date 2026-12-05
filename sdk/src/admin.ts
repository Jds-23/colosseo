import { createWalletClient, http, MethodNotFoundRpcError, publicActions, toHex, type Address } from "viem";
import { colosseoHookAbi, mockErc20Abi, poolSwapTestAbi, scorerAbi, stateViewAbi } from "./abis";
import { chainOf, type Deployment } from "./deployment";
import { confirm, ensureApprovals, send, type Wallet } from "./write";

const MIN_PRICE_LIMIT = 4295128739n + 1n;
const MAX_PRICE_LIMIT = 1461446703485210103287273052203988822378723970341n;

export function createAdmin(url: string, d: Deployment, from: Address = d.deployer!) {
  const chain = chainOf(d);
  const as = (account: Address) => createWalletClient({ chain, account, transport: http(url) }) as Wallet;
  const wallet = as(from);
  const client = wallet.extend(publicActions);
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

  const unlocked = rpc("anvil_autoImpersonateAccount", [true]).catch(() => null);

  const setBalance = (addr: Address, wei: bigint) => rpcOr("tenderly_setBalance", "anvil_setBalance", [addr, toHex(wei)]);

  const fund = async (addr: Address, eth: bigint, tokens: bigint) => {
    await Promise.all([unlocked, setBalance(addr, eth)]);
    const w = as(addr);
    for (const t of [d.tokens.currency0, d.tokens.currency1])
      await confirm(w, await send(w, { address: t, abi: mockErc20Abi, functionName: "mint", args: [addr, tokens] }));
    const [token0, token1] = await Promise.all(
      [d.tokens.currency0, d.tokens.currency1].map((t) => client.readContract({ address: t, abi: mockErc20Abi, functionName: "balanceOf", args: [addr] })),
    );
    return { address: addr, eth, token0, token1 };
  };

  const timeSkip = async (secs: bigint | number) => {
    await rpc("evm_increaseTime", [toHex(BigInt(secs))]);
    await rpc("evm_mine", []);
    return { skipped: BigInt(secs), clock: await clock() };
  };

  const mine = async (n: bigint | number) => {
    await rpcOr("evm_increaseBlocks", "anvil_mine", [toHex(BigInt(n))]);
    return { mined: BigInt(n), clock: await clock() };
  };

  const swap = async (zeroForOne: boolean, amountSpecified: bigint, sqrtPriceLimitX96: bigint) => {
    await unlocked;
    return confirm(
      wallet,
      await send(wallet, {
        address: d.poolSwapTest,
        abi: poolSwapTestAbi,
        functionName: "swap",
        args: [d.poolKey, { zeroForOne, amountSpecified, sqrtPriceLimitX96 }, { takeClaims: false, settleUsingBurn: false }, "0x"],
      }),
    );
  };

  const ready = async (amount: bigint) => {
    const bal = await client.readContract({ address: d.tokens.currency0, abi: mockErc20Abi, functionName: "balanceOf", args: [from] });
    if (bal < amount * 4n) await fund(from, 10n ** 20n, amount * 100n);
    await ensureApprovals(wallet, d, d.poolSwapTest);
  };

  const noise = async (rounds: number, amount: bigint) => {
    await ready(amount);
    const w = BigInt(await client.readContract({ address: d.scorer, abi: scorerAbi, functionName: "slot" }));
    const step = w / BigInt(Math.max(rounds, 1));
    for (let i = 0; i < rounds; i++) {
      await timeSkip(step);
      await swap(true, -amount, MIN_PRICE_LIMIT);
      await swap(false, amount, MAX_PRICE_LIMIT);
    }
    return { rounds, amount, secondsAdvanced: step * BigInt(rounds), clock: await clock() };
  };

  const align = async () => {
    const [[h], [s]] = await Promise.all([
      client.readContract({ address: d.hook, abi: colosseoHookAbi, functionName: "closeState", args: [d.poolId] }),
      client.readContract({ address: d.sepolia.uniswap.stateView, abi: stateViewAbi, functionName: "getSlot0", args: [d.poolId] }),
    ]);
    if (s !== h) {
      await ensureApprovals(wallet, d, d.poolSwapTest);
      await swap(s > h, -(10n ** 30n), h);
    }
    return { sqrtPriceX96: h, moved: s !== h };
  };

  const windows = async (n: number, amount: bigint) => {
    for (let i = 0; i < n; i++) await noise(10, amount);
    await align();
    return { windows: n, clock: await clock() };
  };

  return { client, wallet, as, clock, setBalance, fund, timeSkip, mine, noise, align, windows };
}

export type Admin = ReturnType<typeof createAdmin>;
