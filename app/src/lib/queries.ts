import {
  agent,
  arenaStatus,
  balances,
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

export const usePosition = (vault: Address, user: Address | null) =>
  useQuery({ queryKey: ["position", vault, user], queryFn: () => position(client, vault, user!), enabled: !!user, ...poll() });

export const useBalances = (user: Address | null) =>
  useQuery({ queryKey: ["balances", user], queryFn: () => balances(client, d!, user!), enabled: !!d && !!user, ...poll() });

export const useAgent = (id: bigint) =>
  useQuery({ queryKey: ["agent", String(id)], queryFn: () => agent(client, d!, id), enabled: !!d, ...poll(POLL * 2) });
