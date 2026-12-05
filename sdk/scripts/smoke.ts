import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { createPublicClient, http } from "viem";
import { arenaStatus, chainOf, leaderboard, loadDeployment } from "../src/index";

const path = resolve(process.argv[2] ?? "../deployments/tenderly.json");
const d = loadDeployment(JSON.parse(readFileSync(path, "utf8")));
const chain = chainOf(d);
const client = createPublicClient({ chain, transport: http(process.env.RPC ?? chain.rpcUrls.default.http[0]) });

const json = (v: unknown) => JSON.stringify(v, (_, x) => (typeof x === "bigint" ? x.toString() : x), 2);

console.log(json({ arenaStatus: await arenaStatus(client, d) }));
console.log(json({ leaderboard: await leaderboard(client, d) }));
