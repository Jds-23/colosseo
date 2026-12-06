import type { Call } from "@colosseo/sdk";
import { useQueryClient } from "@tanstack/react-query";
import { createContext, useCallback, useContext, useRef, useState, type ReactNode } from "react";
import type { Hash, TransactionReceipt } from "viem";
import { errText } from "./format";
import { sendCalls, UserOpError } from "./userOp";
import { useWallet } from "./wallet";

export type Tx = { id: number; label: string; hash?: Hash; userOp?: Hash; calls?: number; sponsored?: boolean; status: "pending" | "ok" | "failed"; detail?: string; at: number };

type Ctx = {
  txs: Tx[];
  send: (label: string, calls: Call[]) => Promise<TransactionReceipt>;
  task: (label: string, fn: () => Promise<string | void>) => Promise<void>;
  pending: (label: string) => boolean;
  busy: boolean;
  locked: () => boolean;
  lock: <T>(fn: () => Promise<T>) => Promise<T>;
  clear: () => void;
};

const TxCtx = createContext<Ctx | null>(null);

export function TxProvider({ children }: { children: ReactNode }) {
  const qc = useQueryClient();
  const { signer } = useWallet();
  const [txs, setTxs] = useState<Tx[]>([]);
  const next = useRef(1);
  const inflight = useRef(0);
  const [busy, setBusy] = useState(false);

  const patch = (id: number, p: Partial<Tx>) => setTxs((all) => all.map((t) => (t.id === id ? { ...t, ...p } : t)));
  const start = (label: string, p: Partial<Tx> = {}) => {
    const id = next.current++;
    setTxs((all) => [{ id, label, status: "pending" as const, at: Date.now(), ...p }, ...all].slice(0, 30));
    return id;
  };
  const hold = () => {
    inflight.current++;
    setBusy(true);
  };
  const release = () => {
    if (--inflight.current === 0) setBusy(false);
  };

  const lock = useCallback(async <T,>(fn: () => Promise<T>) => {
    hold();
    try {
      return await fn();
    } finally {
      release();
    }
  }, []);

  const send = useCallback(
    async (label: string, calls: Call[]) => {
      const id = start(label, { calls: calls.length });
      hold();
      try {
        if (!signer) throw new Error("No wallet");
        const { receipt, sponsored } = await sendCalls(signer, calls, (s) => {
          if (s.phase === "bundling") patch(id, { userOp: s.userOpHash });
          if (s.phase === "retrying") patch(id, { detail: `Retrying: ${s.error}` });
        });
        patch(id, { status: "ok", hash: receipt.transactionHash, sponsored, detail: undefined });
        return receipt;
      } catch (e) {
        patch(id, { status: "failed", detail: errText(e), ...(e instanceof UserOpError && e.txHash ? { hash: e.txHash } : {}) });
        throw e;
      } finally {
        release();
        qc.invalidateQueries();
      }
    },
    [qc, signer],
  );

  const task = useCallback(
    async (label: string, fn: () => Promise<string | void>) => {
      const id = start(label);
      try {
        const detail = await fn();
        patch(id, { status: "ok", detail: detail || undefined });
      } catch (e) {
        patch(id, { status: "failed", detail: errText(e) });
        throw e;
      } finally {
        qc.invalidateQueries();
      }
    },
    [qc],
  );

  return (
    <TxCtx.Provider value={{ txs, send, task, pending: (l) => txs.some((t) => t.label === l && t.status === "pending"), busy, locked: () => inflight.current > 0, lock, clear: () => setTxs([]) }}>
      {children}
    </TxCtx.Provider>
  );
}

export function useTxs() {
  const c = useContext(TxCtx);
  if (!c) throw new Error("TxProvider missing");
  return c;
}
