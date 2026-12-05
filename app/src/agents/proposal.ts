import type { Call } from "@colosseo/sdk";
import type { Hash, TransactionReceipt } from "viem";
import { errText } from "../lib/format";

export type Proposal = { id: string; title: string; lines: string[]; calls: Call[] };
export type ProposalStatus = "pending" | "running" | "done" | "rejected" | "failed";
export type ProposalState = Proposal & { status: ProposalStatus; tx?: Hash; error?: string };
export type Decision = { ok: boolean; tx?: Hash; error?: string };
export type Send = (label: string, calls: Call[]) => Promise<TransactionReceipt>;

export type ChatItem =
  | { kind: "user"; id: string; text: string }
  | { kind: "assistant"; id: string; text: string }
  | { kind: "tool"; id: string; name: string; input?: unknown; result?: unknown; failed?: boolean }
  | { kind: "proposal"; id: string; proposalId: string }
  | { kind: "error"; id: string; text: string };

export type ProposalBus = ReturnType<typeof createProposalBus>;

export function createProposalBus() {
  const items = new Map<string, ProposalState>();
  const waiters = new Map<string, (d: Decision) => void>();
  const subs = new Set<(p: ProposalState) => void>();

  const set = (p: ProposalState) => {
    items.set(p.id, p);
    subs.forEach((f) => f(p));
  };

  const settle = (id: string, d: Decision) => {
    waiters.get(id)?.(d);
    waiters.delete(id);
  };

  return {
    propose(p: Omit<Proposal, "id">): Promise<Decision> {
      const id = crypto.randomUUID();
      const done = new Promise<Decision>((r) => waiters.set(id, r));
      set({ ...p, id, status: "pending" });
      return done;
    },
    async decide(id: string, approve: boolean, send: Send) {
      const p = items.get(id);
      if (!p || p.status !== "pending") return;
      if (!approve) {
        set({ ...p, status: "rejected" });
        return settle(id, { ok: false, error: "The user rejected this." });
      }
      set({ ...p, status: "running" });
      try {
        const r = await send(p.title, p.calls);
        set({ ...p, status: "done", tx: r.transactionHash });
        settle(id, { ok: true, tx: r.transactionHash });
      } catch (e) {
        set({ ...p, status: "failed", error: errText(e) });
        settle(id, { ok: false, error: errText(e) });
      }
    },
    get: (id: string) => items.get(id),
    subscribe(f: (p: ProposalState) => void) {
      subs.add(f);
      return () => void subs.delete(f);
    },
    rejectAll() {
      for (const p of items.values()) {
        if (p.status !== "pending") continue;
        set({ ...p, status: "rejected" });
        settle(p.id, { ok: false, error: "Cancelled." });
      }
    },
  };
}
