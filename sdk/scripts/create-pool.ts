import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { createPublicClient, createWalletClient, http, parseEther, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { mockErc20Abi } from "../src/abis";
import { arenaDeployment, chainOf, createArenaCalls, loadDeployment, mintCalls } from "../src/index";

const [file, label, fee = "3000", tickSpacing = "60", drift] = process.argv.slice(2);
if (!file || !label) throw new Error("usage: create-pool <deployment.json> <label> [fee] [tickSpacing] [maxDriftBps]");

try {
  process.loadEnvFile(resolve(import.meta.dirname, "../../.env"));
} catch {}

const path = resolve(file);
const raw = JSON.parse(readFileSync(path, "utf8"));
const d = loadDeployment(raw);
const chain = chainOf(d);
const transport = http(process.env.RPC ?? chain.rpcUrls.default.http[0]);
const client = createPublicClient({ chain, transport });
const account = privateKeyToAccount(process.env.PRIVATE_KEY as Hex);
const wallet = createWalletClient({ chain, transport, account });
const key = { ...d.poolKey, fee: Number(fee), tickSpacing: Number(tickSpacing) };
const params = {
  ...(process.env.WINDOW ? { window: Number(process.env.WINDOW) } : {}),
  ...(process.env.MIN_AGE ? { minAge: Number(process.env.MIN_AGE) } : {}),
};

let found = await arenaDeployment(client, d, key, label);
if (found) {
  console.log(`arena exists: ${found.arena}`);
} else {
  const me = account.address;
  const [bal, allowed] = await Promise.all([
    client.readContract({ address: d.tokens.currency0, abi: mockErc20Abi, functionName: "balanceOf", args: [me] }),
    client.readContract({ address: d.tokens.currency0, abi: mockErc20Abi, functionName: "allowance", args: [me, d.modifyLiquidityTest!] }),
  ]);
  const calls = [...(bal < parseEther("10000") ? mintCalls(d, me, parseEther("1000000")) : []), ...createArenaCalls(d, key, label, { approve: allowed === 0n, maxDriftBps: drift ? Number(drift) : undefined, params })];
  for (const c of calls) {
    const hash = await wallet.sendTransaction({ to: c.to, data: c.data, value: c.value });
    const r = await client.waitForTransactionReceipt({ hash });
    if (r.status !== "success") throw new Error(`transaction ${hash} reverted`);
    console.log(`sent ${hash}`);
  }
  found = await arenaDeployment(client, d, key, label);
  if (!found) throw new Error("arena not found after create");
  console.log(`arena created: ${found.arena}`);
}

const pools: { label: string; fee: number; tickSpacing: number }[] = raw.pools ?? [];
if (!pools.some((p) => p.fee === key.fee && p.tickSpacing === key.tickSpacing)) {
  raw.pools = [...pools, { label, fee: key.fee, tickSpacing: key.tickSpacing }];
  writeFileSync(path, JSON.stringify(raw, null, 2));
  console.log(`added ${label} to ${path}`);
}
