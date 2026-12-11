import raw from "@deployment";
import { baseSepolia, chainOf, loadDeployment, forkChain, type Deployment } from "@colosseo/sdk";
import { createPublicClient, http, type Hash, type PublicClient } from "viem";

const arenaParam = new URLSearchParams(location.search).get("arena")?.toLowerCase();
export const ARENA_KEY = (a: string) => `colosseo.arena.${a.toLowerCase()}`;
const saved = arenaParam ? JSON.parse(localStorage.getItem(ARENA_KEY(arenaParam)) ?? "null") : null;
export const customArena: boolean = !!saved;
export const deployment: Deployment | null = raw && raw.arena ? loadDeployment({ ...raw, ...saved }) : null;
export const chain = deployment ? chainOf(deployment) : forkChain;
export const rpcUrl: string = import.meta.env.VITE_RPC_URL || chain.rpcUrls.default.http[0];
export const publicClient = createPublicClient({ chain, transport: http(rpcUrl, { retryCount: 1 }), batch: { multicall: true } }) as PublicClient;
export const explorer: string | null = (raw?.explorer as string | undefined) || import.meta.env.VITE_EXPLORER_URL || (chain.id === baseSepolia.id ? baseSepolia.blockExplorers.default.url : null);
export const adminUrl: string | null = import.meta.env.DEV ? import.meta.env.VITE_ADMIN_RPC || rpcUrl : null;

export const txUrl = (hash: Hash) => (explorer ? `${explorer.replace(/\/$/, "")}/tx/${hash}` : null);
export const addressUrl = (a: string) => (explorer ? `${explorer.replace(/\/$/, "")}/address/${a}` : null);
export const userOpUrl = (hash: Hash) => `https://base-sepolia.blockscout.com/op/${hash}`;
