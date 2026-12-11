import { useSyncExternalStore } from "react";
import type { Hash } from "viem";
import { DEMO } from "./pools";

export type Toast = { id: string; at: number; title: string; body?: string; tx?: Hash; name?: string; arena?: string };

const LIFE = 90_000;
const on = DEMO || new URLSearchParams(location.search).get("toasts") === "1";

let list: Toast[] = [];
const subs = new Set<() => void>();
const seen = new Set<string>();
const emit = (next: Toast[]) => {
  list = next;
  for (const cb of subs) cb();
};
let seq = 0;

export const dismiss = (id: string) => emit(list.filter((t) => t.id !== id));

export function toast(t: Omit<Toast, "id" | "at"> & { key?: string }) {
  if (!on) return;
  const { key, ...rest } = t;
  const k = key ?? t.tx ?? t.title;
  if (seen.has(k)) return;
  seen.add(k);
  const id = `${Date.now().toString(36)}-${(seq++).toString(36)}`;
  emit([{ ...rest, id, at: Date.now() }, ...list]);
  setTimeout(() => dismiss(id), LIFE);
}

const subscribe = (cb: () => void) => {
  subs.add(cb);
  return () => {
    subs.delete(cb);
  };
};

export const useToasts = () => useSyncExternalStore(subscribe, () => list);
