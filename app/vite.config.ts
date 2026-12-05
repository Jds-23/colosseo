import { existsSync } from "node:fs";
import { resolve } from "node:path";
import react from "@vitejs/plugin-react";
import { defineConfig, loadEnv } from "vite";

const root = resolve(import.meta.dirname, "..");

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, root, "VITE_");
  const key = loadEnv(mode, root, "").ANTHROPIC_API_KEY ?? "";
  const wanted = resolve(root, env.VITE_DEPLOYMENT ?? "deployments/fork.json");
  const deployment = existsSync(wanted) ? wanted : resolve(import.meta.dirname, "src/lib/no-deployment.json");
  return {
    plugins: [react()],
    envDir: root,
    resolve: { alias: { "@deployment": deployment } },
    optimizeDeps: { exclude: ["@sqlite.org/sqlite-wasm"] },
    server: {
      fs: { allow: [root] },
      proxy: {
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
