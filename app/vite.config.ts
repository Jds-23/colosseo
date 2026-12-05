import { existsSync } from "node:fs";
import { resolve } from "node:path";
import react from "@vitejs/plugin-react";
import { defineConfig, loadEnv } from "vite";
import { mockClaude } from "./mock-claude";

const root = resolve(import.meta.dirname, "..");

export default defineConfig(({ mode, command }) => {
  const env = loadEnv(mode, root, "VITE_");
  const all = loadEnv(mode, root, "");
  const key = all.ANTHROPIC_API_KEY ?? "";
  const mock = !key || all.MOCK_CLAUDE === "1";
  const wanted = resolve(root, env.VITE_DEPLOYMENT ?? "deployments/fork.json");
  const deployment = existsSync(wanted) ? wanted : resolve(import.meta.dirname, "src/lib/no-deployment.json");
  if (command === "serve") console.log(`claude: ${mock ? "mock" : "api"}`);
  return {
    plugins: [react(), ...(mock ? [mockClaude()] : [])],
    envDir: root,
    resolve: { alias: { "@deployment": deployment } },
    optimizeDeps: { exclude: ["@sqlite.org/sqlite-wasm"] },
    server: {
      fs: { allow: [root] },
      proxy: mock
        ? undefined
        : {
            "/api/anthropic": {
              target: "https://api.anthropic.com",
              changeOrigin: true,
              rewrite: (p) => p.replace(/^\/api\/anthropic/, ""),
              configure: (proxy) => proxy.on("proxyReq", (r) => r.setHeader("x-api-key", key)),
            },
          },
    },
  };
});
