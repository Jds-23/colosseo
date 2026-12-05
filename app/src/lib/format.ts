import { formatUnits, parseUnits, type Address } from "viem";

export function tokens(v: bigint | null | undefined, digits = 4) {
  if (v == null) return "–";
  const n = Number(formatUnits(v, 18));
  return n.toLocaleString("en-US", { maximumFractionDigits: Math.abs(n) >= 1000 ? 1 : digits });
}

export function scorePct(v: bigint | null | undefined) {
  if (v == null) return "–";
  const n = Number(formatUnits(v, 16));
  return `${n > 0 ? "+" : ""}${n.toFixed(3)}%`;
}

export function price(tick: number) {
  const p = 1.0001 ** tick;
  return p.toLocaleString("en-US", { maximumSignificantDigits: 5 });
}

export const short = (a: string | null | undefined) => (a ? `${a.slice(0, 6)}…${a.slice(-4)}` : "–");

export const same = (a?: Address | string | null, b?: Address | string | null) => !!a && !!b && a.toLowerCase() === b.toLowerCase();

export function amount(s: string) {
  try {
    return parseUnits(s.trim() || "0", 18);
  } catch {
    return null;
  }
}

export function errText(e: unknown) {
  const x = e as { shortMessage?: string; message?: string };
  const t = (x?.shortMessage || x?.message || String(e)).replace(/\s+/g, " ").trim();
  return t.length > 220 ? `${t.slice(0, 220)}…` : t;
}
