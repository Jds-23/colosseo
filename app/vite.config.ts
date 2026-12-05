import { existsSync } from "node:fs";
import { resolve } from "node:path";
import react from "@vitejs/plugin-react";
import { defineConfig, loadEnv } from "vite";

const root = resolve(import.meta.dirname, "..");

export default defineConfig(({ command, mode }) => {
  const env = loadEnv(mode, root, "VITE_");
  const wanted = resolve(root, env.VITE_DEPLOYMENT ?? "deployments/tenderly.json");
  const deployment = existsSync(wanted) ? wanted : resolve(import.meta.dirname, "src/lib/no-deployment.json");
  return {
    plugins: [react()],
    envDir: root,
    envPrefix: command === "serve" ? ["VITE_", "VNET_"] : ["VITE_"],
    resolve: { alias: { "@deployment": deployment } },
    server: { fs: { allow: [root] } },
  };
});
