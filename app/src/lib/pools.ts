import raw from "@deployment";
import { arenaDeployment, type Deployment } from "@colosseo/sdk";
import { useQuery } from "@tanstack/react-query";
import { deployment, publicClient } from "./env";

export type Pool = { id: string; label: string; fee: number; d: Deployment };
export type PoolSpec = { label: string; fee: number; tickSpacing: number };

const demoParam = new URLSearchParams(location.search).get("demo");
const demoLabel = demoParam === "1" ? "demo" : demoParam?.startsWith("demo") ? demoParam : null;
export const DEMO = demoLabel !== null;
const all: PoolSpec[] = (raw?.pools as PoolSpec[] | undefined) ?? [];
const specs = DEMO ? all.filter((s) => s.label === demoLabel) : all;

const main = (d: Deployment): Pool => ({ id: d.arena.toLowerCase(), label: d.arenaLabel, fee: d.poolKey.fee, d });

export async function loadPools(): Promise<Pool[]> {
  if (!deployment) return [];
  const d = deployment;
  const extra = await Promise.all(
    specs.map(async (s) => {
      const x = await arenaDeployment(publicClient, d, { ...d.poolKey, fee: s.fee, tickSpacing: s.tickSpacing }, s.label);
      return x ? main(x) : null;
    }),
  );
  return [...(DEMO ? [] : [main(d)]), ...extra.filter((p): p is Pool => !!p && p.id !== d.arena.toLowerCase())];
}

export const usePools = () => useQuery({ queryKey: ["pools"], queryFn: loadPools, staleTime: Infinity });

export const poolOf = (pools: Pool[], ref: string) => {
  const r = ref.toLowerCase();
  return pools.find((p) => p.id === r || p.label.toLowerCase() === r || String(p.fee) === r || `${p.fee / 10000}%` === r);
};
