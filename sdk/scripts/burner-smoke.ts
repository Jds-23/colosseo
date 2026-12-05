import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { createPublicClient, createWalletClient, http, parseEther, type PublicClient } from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { chainOf, createAdmin, enterBatched, isDelegated, loadDeployment, type Wallet } from "../src/index";

const path = resolve(process.argv[2] ?? "../deployments/fork.json");
const d = loadDeployment(JSON.parse(readFileSync(path, "utf8")));
const chain = chainOf(d);
const url = process.env.RPC ?? chain.rpcUrls.default.http[0];
const client = createPublicClient({ chain, transport: http(url) }) as PublicClient;
const account = privateKeyToAccount(generatePrivateKey());
const wallet = createWalletClient({ chain, account, transport: http(url) }) as Wallet;

await client.request({ method: "anvil_impersonateAccount" as any, params: [account.address] as any });
await createAdmin(url, d).fund(account.address, parseEther("1"), parseEther("1000"));
await client.request({ method: "anvil_stopImpersonatingAccount" as any, params: [account.address] as any });
const label = `burner${Date.now() % 100000}`;
const r = await enterBatched(wallet, d, {
  label,
  tickLower: -600,
  tickUpper: 600,
  amount0Max: parseEther("10"),
  amount1Max: parseEther("10"),
  context: "burner smoke",
});
const delegated = await isDelegated(client, d, account.address);
console.log(JSON.stringify({ burner: account.address, ...r, agentId: r.agentId.toString(), delegated }, null, 2));
if (!delegated || !r.seat) throw new Error("burner smoke failed");
