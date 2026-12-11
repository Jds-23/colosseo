import type { Wallet } from "@colosseo/sdk";
import { createContext, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import { createWalletClient, http, toHex, type Address, type Hash } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { createConfig, useConnect, useConnection, useDisconnect, useWalletClient } from "wagmi";
import { injected } from "wagmi/connectors";
import { createSmartAccountClient, storedKey, type SmartAccountClient } from "./aa";
import { chain, explorer, publicClient, rpcUrl } from "./env";
import { posthog } from "./posthog";

export const wagmiConfig = createConfig({
  chains: [chain],
  connectors: [injected()],
  transports: { [chain.id]: http(rpcUrl) },
});

type Mode = "burner" | "injected" | null;

export type Signer = { kind: "kernel"; client: SmartAccountClient } | { kind: "eoa"; wallet: Wallet };

type Ctx = {
  mode: Mode;
  address: Address | null;
  signer: Signer | null;
  burnerError: string | null;
  wrongChain: boolean;
  hasInjected: boolean;
  connecting: boolean;
  pickBurner: () => void;
  pickInjected: () => void;
  disconnect: () => void;
  addChain: () => Promise<void>;
  funder: Address | null;
  sweep: (to: Address) => Promise<{ hash: Hash; value: bigint }>;
};

const WalletCtx = createContext<Ctx | null>(null);

export const BURNER = "colosseo.burner";
const MODE = "colosseo.wallet";

const ethereum = () => (window as unknown as { ethereum?: { request: (a: { method: string; params?: unknown[] }) => Promise<unknown> } }).ethereum;

export function WalletProvider({ children }: { children: ReactNode }) {
  const [mode, setModeState] = useState<Mode>(() => localStorage.getItem(MODE) as Mode);
  const conn = useConnection();
  const connect = useConnect();
  const disconnectInjected = useDisconnect();
  const { data: injectedClient } = useWalletClient({ chainId: chain.id });

  const setMode = (m: Mode) => {
    if (m) localStorage.setItem(MODE, m);
    else localStorage.removeItem(MODE);
    setModeState(m);
  };

  const burnerAddress = useMemo(() => (mode === "burner" ? privateKeyToAccount(storedKey(BURNER)).address : null), [mode]);
  const [kernel, setKernel] = useState<SmartAccountClient | null>(null);
  const [burnerError, setBurnerError] = useState<string | null>(null);

  useEffect(() => {
    setKernel(null);
    setBurnerError(null);
    if (mode !== "burner") return;
    let live = true;
    createSmartAccountClient(storedKey(BURNER)).then(
      (c) => live && setKernel(c),
      (e) => live && setBurnerError(String(e?.shortMessage ?? e?.message ?? e)),
    );
    return () => {
      live = false;
    };
  }, [mode]);

  const injectedOn = mode === "injected" && conn.status === "connected";
  const wrongChain = injectedOn && conn.chainId !== chain.id;
  const address = mode === "burner" ? burnerAddress : injectedOn ? (conn.address ?? null) : null;
  const signer: Signer | null =
    mode === "burner"
      ? kernel && { kind: "kernel", client: kernel }
      : injectedOn && !wrongChain && injectedClient
        ? { kind: "eoa", wallet: injectedClient as Wallet }
        : null;
  useEffect(() => {
    if (!address || !posthog.__loaded) return;
    const id = address.toLowerCase();
    if (posthog.get_distinct_id() === id) return;
    posthog.identify(id, { wallet_address: id, wallet_mode: mode });
  }, [address, mode]);

  const addChain = async () => {
    const eth = ethereum();
    if (!eth) throw new Error("No browser wallet found");
    await eth.request({
      method: "wallet_addEthereumChain",
      params: [
        {
          chainId: toHex(chain.id),
          chainName: chain.name,
          nativeCurrency: chain.nativeCurrency,
          rpcUrls: [rpcUrl],
          ...(explorer ? { blockExplorerUrls: [explorer] } : {}),
        },
      ],
    });
    await eth.request({ method: "wallet_switchEthereumChain", params: [{ chainId: toHex(chain.id) }] });
  };

  const sweep = async (to: Address) => {
    const account = privateKeyToAccount(storedKey(BURNER));
    const balance = await publicClient.getBalance({ address: account.address });
    const gas = await publicClient.estimateGas({ account, to, value: 1n });
    const { maxFeePerGas, maxPriorityFeePerGas } = await publicClient.estimateFeesPerGas();
    const value = balance - gas * maxFeePerGas;
    if (value <= 0n) throw new Error("Nothing to sweep");
    const c = createWalletClient({ account, chain, transport: http(rpcUrl) });
    const hash = await c.sendTransaction({ to, value, gas, maxFeePerGas, maxPriorityFeePerGas });
    await publicClient.waitForTransactionReceipt({ hash });
    return { hash, value };
  };

  const value: Ctx = {
    mode,
    address,
    signer,
    burnerError,
    wrongChain,
    hasInjected: !!ethereum(),
    connecting: connect.isPending,
    pickBurner: () => setMode("burner"),
    pickInjected: () => {
      setMode("injected");
      if (conn.status !== "connected") connect.mutate({ connector: wagmiConfig.connectors[0] });
    },
    disconnect: () => {
      if (mode === "injected") disconnectInjected.mutate();
      setMode(null);
      if (posthog.__loaded) posthog.reset();
    },
    addChain,
    funder: conn.status === "connected" ? (conn.address ?? null) : null,
    sweep,
  };

  return <WalletCtx.Provider value={value}>{children}</WalletCtx.Provider>;
}

export function useWallet() {
  const c = useContext(WalletCtx);
  if (!c) throw new Error("WalletProvider missing");
  return c;
}
