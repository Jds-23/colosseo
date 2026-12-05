import type { Wallet } from "@colosseo/sdk";
import { createContext, useContext, useMemo, useState, type ReactNode } from "react";
import { createWalletClient, http, toHex, type Address, type Hex } from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { createConfig, useConnect, useConnection, useDisconnect, useWalletClient } from "wagmi";
import { injected } from "wagmi/connectors";
import { chain, explorer, rpcUrl } from "./env";

export const wagmiConfig = createConfig({
  chains: [chain],
  connectors: [injected()],
  transports: { [chain.id]: http(rpcUrl) },
});

type Mode = "burner" | "injected" | null;

type Ctx = {
  mode: Mode;
  address: Address | null;
  wallet: Wallet | null;
  wrongChain: boolean;
  hasInjected: boolean;
  connecting: boolean;
  pickBurner: () => void;
  pickInjected: () => void;
  disconnect: () => void;
  addChain: () => Promise<void>;
};

const WalletCtx = createContext<Ctx | null>(null);

const BURNER = "colosseo.burner";
const MODE = "colosseo.wallet";

function burnerKey(): Hex {
  let k = localStorage.getItem(BURNER) as Hex | null;
  if (!k) {
    k = generatePrivateKey();
    localStorage.setItem(BURNER, k);
  }
  return k;
}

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

  const burner = useMemo(
    () => (mode === "burner" ? (createWalletClient({ account: privateKeyToAccount(burnerKey()), chain, transport: http(rpcUrl) }) as Wallet) : null),
    [mode],
  );

  const injectedOn = mode === "injected" && conn.status === "connected";
  const wrongChain = injectedOn && conn.chainId !== chain.id;
  const address = mode === "burner" ? burner!.account.address : injectedOn ? (conn.address ?? null) : null;
  const wallet = mode === "burner" ? burner : injectedOn && !wrongChain ? ((injectedClient as Wallet | undefined) ?? null) : null;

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

  const value: Ctx = {
    mode,
    address,
    wallet,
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
    },
    addChain,
  };

  return <WalletCtx.Provider value={value}>{children}</WalletCtx.Provider>;
}

export function useWallet() {
  const c = useContext(WalletCtx);
  if (!c) throw new Error("WalletProvider missing");
  return c;
}
