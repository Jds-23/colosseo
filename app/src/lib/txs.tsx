import { confirm, type Wallet } from "@colosseo/sdk";
import { useQueryClient } from "@tanstack/react-query";
import { createContext, useCallback, useContext, useRef, useState, type ReactNode } from "react";
import type { Hash, TransactionReceipt } from "viem";
import { errText } from "./format";

export type Tx = { id: number; label: string; hash?: Hash; status: "pending" | "ok" | "failed"; detail?: string; at: number };

type Ctx = {
  txs: Tx[];
  send: (wallet: Wallet, label: string, fn: () => Promise<Hash>) => Promise<TransactionReceipt>;
  task: (label: string, fn: () => Promise<string | void>) => Promise<void>;
  clear: () => void;
};

const TxCtx = createContext<Ctx | null>(null);

export function TxProvider({ children }: { children: ReactNode }) {
  const qc = useQueryClient();
  const [txs, setTxs] = useState<Tx[]>([]);
  const next = useRef(1);

  const patch = (id: number, p: Partial<Tx>) => setTxs((all) => all.map((t) => (t.id === id ? { ...t, ...p } : t)));
  const start = (label: string) => {
    const id = next.current++;
    setTxs((all) => [{ id, label, status: "pending" as const, at: Date.now() }, ...all].slice(0, 30));
    return id;
  };

  const send = useCallback(async (wallet: Wallet, label: string, fn: () => Promise<Hash>) => {
    const id = start(label);
    try {
      const hash = await fn();
      patch(id, { hash });
      const r = await confirm(wallet, hash);
      patch(id, { status: "ok" });
      return r;
    } catch (e) {
      patch(id, { status: "failed", detail: errText(e) });
      throw e;
    } finally {
      qc.invalidateQueries();
    }
  }, [qc]);

  const task = useCallback(async (label: string, fn: () => Promise<string | void>) => {
    const id = start(label);
    try {
      const detail = await fn();
      patch(id, { status: "ok", detail: detail || undefined });
    } catch (e) {
      patch(id, { status: "failed", detail: errText(e) });
    } finally {
      qc.invalidateQueries();
    }
  }, [qc]);

  return <TxCtx.Provider value={{ txs, send, task, clear: () => setTxs([]) }}>{children}</TxCtx.Provider>;
}

export function useTxs() {
  const c = useContext(TxCtx);
  if (!c) throw new Error("TxProvider missing");
  return c;
}
