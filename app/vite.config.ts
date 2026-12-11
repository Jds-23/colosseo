import { existsSync } from "node:fs";
import { resolve } from "node:path";
import react from "@vitejs/plugin-react";
import { defineConfig, loadEnv, type ProxyOptions } from "vite";
import { mockClaude } from "./mock-claude";

const root = resolve(import.meta.dirname, "..");

export default defineConfig(({ mode, command }) => {
  const env = loadEnv(mode, root, "VITE_");
  const all = loadEnv(mode, root, "");
  const key = all.ANTHROPIC_API_KEY ?? "";
  const mock = !key || all.MOCK_CLAUDE === "1";
  const zerodev = all.ZERODEV_PROJECT_ID ?? "";
  const posthog = loadEnv(mode, import.meta.dirname, "VITE_POSTHOG_");
  const wanted = resolve(root, env.VITE_DEPLOYMENT ?? "deployments/base-sepolia.json");
  const deployment = existsSync(wanted) ? wanted : resolve(import.meta.dirname, "src/lib/no-deployment.json");
  const proxy: Record<string, ProxyOptions> = {};
  if (!mock)
    proxy["/api/anthropic"] = {
      target: "https://api.anthropic.com",
      changeOrigin: true,
      rewrite: (p) => p.replace(/^\/api\/anthropic/, ""),
      configure: (proxy) =>
        proxy.on("proxyReq", (r) => {
          r.setHeader("x-api-key", key);
          r.removeHeader("origin");
        }),
    };
  if (zerodev)
    proxy["/api/zerodev"] = {
      target: "https://rpc.zerodev.app",
      changeOrigin: true,
      rewrite: (p) => p.replace(/^\/api\/zerodev\/(\d+).*$/, `/api/v3/${zerodev}/chain/$1`),
    };
  proxy["/ingest/static"] = { target: "https://us-assets.i.posthog.com", changeOrigin: true, rewrite: (p) => p.replace(/^\/ingest/, "") };
  proxy["/ingest"] = { target: "https://us.i.posthog.com", changeOrigin: true, rewrite: (p) => p.replace(/^\/ingest/, "") };
  if (command === "serve") console.log(`claude: ${mock ? "mock" : "api"}\naa: ${env.VITE_AA ?? "auto"}`);
  return {
    plugins: [react(), mockClaude("/api/bot/v1/messages", true), ...(mock ? [mockClaude()] : [])],
    envDir: root,
    define: Object.fromEntries(Object.entries(posthog).map(([k, v]) => [`import.meta.env.${k}`, JSON.stringify(v)])),
    resolve: { alias: { "@deployment": deployment } },
    optimizeDeps: { exclude: ["@sqlite.org/sqlite-wasm"] },
    server: {
      fs: { allow: [root] },
      proxy,
    },
  };
});
