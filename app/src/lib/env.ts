import raw from "@deployment";
import { chainOf, loadDeployment, vnetChain, type Deployment } from "@colosseo/sdk";
import { createPublicClient, http, type Hash, type PublicClient } from "viem";

export const deployment: Deployment | null = raw && raw.arena ? loadDeployment(raw) : null;
export const chain = deployment ? chainOf(deployment) : vnetChain;
export const rpcUrl: string = import.meta.env.VITE_RPC_URL || chain.rpcUrls.default.http[0];
export const publicClient = createPublicClient({ chain, transport: http(rpcUrl, { retryCount: 1 }), batch: { multicall: true } }) as PublicClient;
export const explorer: string | null = (raw?.explorer as string | undefined) || import.meta.env.VITE_EXPLORER_URL || null;
export const adminUrl: string | null = import.meta.env.VNET_SEPOLIA_ADMIN_URL || null;

export const txUrl = (hash: Hash) => (explorer ? `${explorer.replace(/\/$/, "")}/tx/${hash}` : null);
