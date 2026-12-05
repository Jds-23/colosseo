import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { paymaster } from "@pimlico/mock-paymaster";
import { createTestClient, http, parseEther } from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";

const anvilRpc = "http://127.0.0.1:8545";
const altoRpc = "http://127.0.0.1:14337";
const entryPoint07 = "0x0000000071727De22E5E9d8BAf0edAc6f37da032";

const executor = generatePrivateKey();
const utility = generatePrivateKey();
const anvil = createTestClient({ mode: "anvil", transport: http(anvilRpc) });
for (const key of [executor, utility]) {
  await anvil.setBalance({ address: privateKeyToAccount(key).address, value: parseEther("1000") });
}

const alto = spawn(
  "alto",
  [
    ["--rpc-url", anvilRpc],
    ["--port", "14337"],
    ["--entrypoints", entryPoint07],
    ["--v7-executor-private-keys", executor],
    ["--utility-private-key", utility],
    ["--safe-mode", "false"],
    ["--deploy-simulations-contract", "true"],
    ["--glamsterdam-enabled", "true"],
    ["--static-max-priority-fee-per-gas", "1"],
    ["--max-block-range", "9"],
    ["--simulation-call-gas-limit", "15000000"],
    ["--binary-search-max-retries", "10"],
    ["--binary-search-gas-allowance", "12000000"],
    ["--public-client-log-level", "warn"],
    ["--rpc-log-level", "warn"],
  ]
    .flat()
    .concat(process.argv.slice(2)),
  { stdio: "inherit" },
);
const pm = paymaster({ anvilRpc, altoRpc, port: 4338, host: "127.0.0.1" });

const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "*",
  "access-control-allow-methods": "POST, OPTIONS",
};
const bundler = createServer(async (req, res) => {
  if (req.method !== "POST") return res.writeHead(204, cors).end();
  let body = "";
  for await (const chunk of req) body += chunk;
  const r = await fetch(altoRpc, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: body.replaceAll('"zd_getUserOperationGasPrice"', '"pimlico_getUserOperationGasPrice"'),
  }).catch(() => undefined);
  if (!r) return res.writeHead(502, cors).end();
  res.writeHead(r.status, { ...cors, "content-type": "application/json" }).end(await r.text());
});

const stop = (code: number) => {
  alto.kill();
  bundler.close();
  pm.stop().finally(() => process.exit(code));
};
process.on("SIGINT", () => stop(0));
process.on("SIGTERM", () => stop(0));
alto.on("exit", (code) => stop(code ?? 1));

const ping = () =>
  fetch(altoRpc, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] }),
  }).then((r) => r.ok, () => false);
while (!(await ping())) await new Promise((r) => setTimeout(r, 500));
await pm.start();
bundler.listen(4337, "127.0.0.1");
setInterval(() => anvil.mine({ blocks: 1 }).catch(() => {}), 2000);
console.log("bundler   http://127.0.0.1:4337\npaymaster http://127.0.0.1:4338");
