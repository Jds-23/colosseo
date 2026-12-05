import {
  agent,
  arenaStatus,
  balances,
  followVaultAbi,
  followVaultOf,
  leaderboard,
  position,
  vaultInfo,
} from "@colosseo/sdk";
import { QueryClient, useQuery } from "@tanstack/react-query";
import type { Address } from "viem";
import { deployment as d, publicClient as client } from "./env";

export const queryClient = new QueryClient({ defaultOptions: { queries: { retry: 1, refetchOnWindowFocus: false } } });

const POLL = 12_000;
const poll = (ms = POLL) => ({ refetchInterval: (q: { state: { status: string } }) => (q.state.status === "error" ? false : ms), retry: 1, retryOnMount: false });

export const useStatus = () =>
  useQuery({ queryKey: ["status"], queryFn: () => arenaStatus(client, d!), enabled: !!d, ...poll() });

export const useBoard = () =>
  useQuery({ queryKey: ["board"], queryFn: () => leaderboard(client, d!), enabled: !!d, ...poll() });

export const useCrownVault = () =>
  useQuery({ queryKey: ["crownVault"], queryFn: () => vaultInfo(client, d!.crownVault), enabled: !!d, ...poll() });

export const useFollowVaults = (agentIds: bigint[]) =>
  useQuery({
    queryKey: ["follow", agentIds.map(String)],
    enabled: !!d,
    ...poll(),
    queryFn: async () => {
      const out = await Promise.all(
        agentIds.map(async (agentId) => {
          const v = await followVaultOf(client, d!, agentId);
          if (!v) return null;
          const [info, seat] = await Promise.all([
            vaultInfo(client, v),
            client.readContract({ address: v, abi: followVaultAbi, functionName: "seat" }),
          ]);
          return { ...info, agentId, seat };
        }),
      );
      return out.filter((x) => x !== null);
    },
  });

export type FollowVault = NonNullable<ReturnType<typeof useFollowVaults>["data"]>[number];

export const usePosition = (vault: Address, user: Address | null) =>
  useQuery({ queryKey: ["position", vault, user], queryFn: () => position(client, vault, user!), enabled: !!user, ...poll() });

export const useBalances = (user: Address | null) =>
  useQuery({ queryKey: ["balances", user], queryFn: () => balances(client, d!, user!), enabled: !!d && !!user, ...poll() });

export const useAgent = (id: bigint) =>
  useQuery({ queryKey: ["agent", String(id)], queryFn: () => agent(client, d!, id), enabled: !!d, ...poll(POLL * 2) });
