import {
  candidates,
  decide,
  driftBps,
  ensAppetite,
  holding,
  lpRecord,
  mockErc20Abi,
  moveCalls,
  prepareCalls,
  type Appetite,
  type Call,
  type Candidate,
  type Decision,
} from "@colosseo/sdk";
import { useSyncExternalStore } from "react";
import { encodeFunctionData, toFunctionSelector, type Address, type Hash, type Hex } from "viem";
import { ensureSession } from "../lib/aa";
import { deployment, publicClient as client } from "../lib/env";
import { errText, same, short } from "../lib/format";
import { loadPools } from "../lib/pools";
import { queryClient } from "../lib/queries";
import { toast } from "../lib/toasts";
import { curatedOf } from "../lib/session";
import { executeUserOp } from "../lib/userOp";
import { MODEL } from "./manager";

const PACE = 30;
const DAY = 86400;
const MAX = 50;
const MAX_WIDTH = 1774544;
const DEAD = "0x000000000000000000000000000000000000dEaD";
const MOVES = "colosseo.autopilot.moves";
const LOCAL = "colosseo.autopilot.appetite";
const LOG = "colosseo.autopilot.log";

export const DEFAULT_APPETITE: Appetite = {
  minWidth: 600,
  maxWidth: MAX_WIDTH,
  maxRebalancesPerEpoch: 255,
  minReigns: 0,
  minMarginBps: 10,
  maxStaleBlocks: 7200,
  maxMovesPerDay: 3,
};

export const APPETITE_FIELDS: { key: keyof Appetite; label: string; max: number; min: number }[] = [
  { key: "minWidth", label: "Min range width (ticks)", min: 0, max: MAX_WIDTH },
  { key: "maxWidth", label: "Max range width (ticks)", min: 0, max: MAX_WIDTH },
  { key: "maxRebalancesPerEpoch", label: "Max rebalances per epoch", min: 0, max: 255 },
  { key: "minReigns", label: "Min reigns as leader", min: 0, max: 65535 },
  { key: "minMarginBps", label: "Min score edge to move (bps)", min: 0, max: 10000 },
  { key: "maxStaleBlocks", label: "Max score age (blocks)", min: 1, max: 4294967295 },
  { key: "maxMovesPerDay", label: "Max moves per day", min: 1, max: 255 },
];

export function clampAppetite(x: Partial<Record<keyof Appetite, unknown>>, base: Appetite = DEFAULT_APPETITE): Appetite {
  const a = { ...base };
  for (const f of APPETITE_FIELDS) {
    const n = Math.round(Number(x[f.key]));
    if (x[f.key] !== undefined && x[f.key] !== null && x[f.key] !== "" && Number.isFinite(n)) a[f.key] = Math.min(f.max, Math.max(f.min, n));
  }
  if (a.minWidth > a.maxWidth) a.minWidth = a.maxWidth;
  return a;
}

export const localAppetite = () => {
  const x = JSON.parse(localStorage.getItem(LOCAL) ?? "null");
  return x ? clampAppetite(x) : null;
};
export const saveLocalAppetite = (a: Appetite) => localStorage.setItem(LOCAL, JSON.stringify(a));

export async function appetiteOf(user: Address): Promise<{ appetite: Appetite; source: "ens" | "local" | "default"; name: string | null }> {
  const rec = deployment ? await lpRecord(client, deployment, user) : null;
  const ens = rec ? await ensAppetite(client, deployment!, rec.ens) : null;
  if (ens) return { appetite: ens, source: "ens", name: rec!.ens };
  const local = localAppetite();
  return local ? { appetite: local, source: "local", name: rec?.ens ?? null } : { appetite: DEFAULT_APPETITE, source: "default", name: rec?.ens ?? null };
}

const movesToday = () => {
  const now = Date.now();
  const xs = (JSON.parse(localStorage.getItem(MOVES) ?? "[]") as number[]).filter((t) => now - t < DAY * 1000);
  localStorage.setItem(MOVES, JSON.stringify(xs));
  return xs;
};
const noteMove = () => localStorage.setItem(MOVES, JSON.stringify([...movesToday(), Date.now()]));

const tag = (c: Candidate) => `${c.kind === "crown" ? "crown" : c.name?.split(".")[0] ?? `agent #${c.agentId}`}@${c.d.arenaLabel}`;

export type Option = { vault: Address; label: string };
export type View = {
  holding: { vault: Address; label: string; agent: string | null; arena: string; value: bigint; shares: bigint } | null;
  appetite: Appetite;
  source: "ens" | "local" | "default";
  name: string | null;
  options: Option[];
  movesToday: number;
  block: bigint;
};
export type Entry = { id: string; at: number; action: Decision["action"] | "guardrail"; reasons: string[]; text?: string; tx?: Hash; error?: string; count: number };
export type AutopilotState = { running: boolean; ticking: boolean; log: Entry[]; view: View | null; error?: string };

let st: AutopilotState = { running: false, ticking: false, log: JSON.parse(localStorage.getItem(LOG) ?? "[]"), view: null };
const subs = new Set<(s: AutopilotState) => void>();
const emit = (p: Partial<AutopilotState>) => {
  st = { ...st, ...p };
  if (p.log) localStorage.setItem(LOG, JSON.stringify(p.log, (_, v) => (typeof v === "bigint" ? v.toString() : v)));
  for (const cb of subs) cb(st);
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function read(user: Address) {
  const arenas = (await loadPools()).map((p) => p.d);
  const [cs, pref, block] = await Promise.all([candidates(client, arenas), appetiteOf(user), client.getBlockNumber()]);
  const crowns: Candidate[] = arenas
    .filter((d) => !cs.some((c) => same(c.vault, d.crownVault)))
    .map((d) => ({ d, kind: "crown", agentId: 0n, name: null, vault: d.crownVault, status: null, scoreBps: null, reigns: 0, scoredAt: null, mandate: null }));
  const all = [...cs, ...crowns];
  const h = await holding(client, user, all);
  const moves = movesToday().length;
  const dec = decide({ holding: h, candidates: cs, appetite: pref.appetite, block, movesToday: moves });
  const at = h && all.find((c) => same(c.vault, h.vault));
  const options = [...new Map(all.filter((c) => c.vault).map((c) => [c.vault!.toLowerCase(), { vault: c.vault!, label: c.kind === "crown" ? `Crown vault · ${c.d.arenaLabel}` : `Follow ${tag(c)}` }])).values()].sort(
    (x, y) => Number(y.label.startsWith("Crown")) - Number(x.label.startsWith("Crown")),
  );
  const view: View = {
    holding: h && {
      vault: h.vault,
      label: at ? (at.kind === "crown" ? "Crown vault" : "Follow vault") : "Vault",
      agent: at?.name?.split(".")[0] ?? null,
      arena: h.d.arenaLabel,
      value: h.value,
      shares: h.shares,
    },
    ...pref,
    options,
    movesToday: moves,
    block,
  };
  return { arenas, cs, h, dec, view };
}

const SELECTORS: Record<string, string> = Object.fromEntries(
  ["CallViolatesParamRule()", "RateLimited()", "CallViolatesValueRules()", "CallTypeNotSupported()", "InvalidCallData()", "InvalidCallType()", "PolicyFailed(uint256)", "InvalidValidator()", "InvalidSignature()"].map((s) => [
    toFunctionSelector(s),
    s.split("(")[0],
  ]),
);

const VAULT_ERRORS: Record<string, string> = Object.fromEntries(
  ["Drift()", "Slippage()", "InsufficientShares()", "ZeroShares()", "ZeroLiquidity()", "InSync()", "UseSync()"].map((s) => [toFunctionSelector(s), s]),
);

export function policyError(err: unknown) {
  const x = err as { details?: string; message?: string };
  const text = `${errText(err)} ${x?.details ?? ""} ${x?.message ?? ""}`;
  if (/AA22/.test(text)) return "Blocked by session policy: the session key expired. Turn autopilot off and on to grant a new one.";
  const vault = Object.entries(VAULT_ERRORS).find(([sel, name]) => text.toLowerCase().includes(sel) || text.includes(name))?.[1];
  if (vault) return `Vault refused: ${vault}${vault === "Drift()" ? " — pool price moved too far from its last window close" : ""}; retrying next tick.`;
  if (!/AA2[34]/.test(text)) return errText(err);
  const sel = text.match(/AA2[34][\s\S]*?(0x[0-9a-fA-F]{8})/)?.[1];
  const name = sel && SELECTORS[sel.toLowerCase()];
  return `Blocked by session policy${name ? ` (${name})` : sel ? ` (${sel})` : ""}: the call is outside the curated vaults, or the daily limit was hit.`;
}

async function claude(system: string, prompt: string, maxTokens = 200) {
  const key = localStorage.getItem("colosseo.anthropicKey");
  const res = await fetch("/api/anthropic/v1/messages", {
    method: "POST",
    headers: { "content-type": "application/json", "anthropic-version": "2023-06-01", ...(key ? { "x-user-key": key } : {}) },
    body: JSON.stringify({ model: MODEL, max_tokens: maxTokens, system, messages: [{ role: "user", content: prompt }] }),
  });
  if (!res.ok || !res.headers.get("content-type")?.includes("json")) throw new Error(`claude ${res.status}`);
  const j = (await res.json()) as { content?: { type: string; text?: string }[] };
  const t = j.content?.find((b) => b.type === "text")?.text?.trim();
  if (!t) throw new Error("claude: empty reply");
  return t;
}

const plainJson = (x: unknown) => JSON.stringify(x, (_, v) => (typeof v === "bigint" ? v.toString() : v));

async function explain(dec: Decision, appetite: Appetite) {
  const facts = {
    action: dec.action,
    reasons: dec.reasons,
    target: dec.action === "hold" ? (dec.best ? tag(dec.best) : null) : tag(dec.target),
    appetite,
  };
  try {
    return await claude(
      "You explain an LP autopilot's decision to the liquidity provider it works for. Reply with 1-2 short plain sentences, no markdown, no jargon beyond vault and score. Use only the facts given; never invent numbers.",
      plainJson(facts),
    );
  } catch {
    return dec.reasons.join("; ");
  }
}

export async function draftAppetite(text: string, base: Appetite) {
  const fields = APPETITE_FIELDS.map((f) => `${f.key} (integer ${f.min}-${f.max}): ${f.label}`).join("\n");
  const reply = await claude(
    `Turn an LP's plain description of their taste into autopilot preferences. Fields:\n${fields}\nNarrow ranges are about 200-1000 ticks wide, wide ranges 5000+; full range is ${MAX_WIDTH}. Blocks are 12 seconds. Reply with one JSON object holding every field and nothing else.`,
    `Current: ${JSON.stringify(base)}\nTaste: ${text}`,
    300,
  );
  const s = reply.slice(reply.indexOf("{"), reply.lastIndexOf("}") + 1);
  let x: unknown;
  try {
    x = JSON.parse(s);
  } catch {
    throw new Error("Claude did not return valid JSON");
  }
  if (!x || typeof x !== "object") throw new Error("Claude did not return an object");
  return clampAppetite(x as Record<string, unknown>, base);
}

const sessionOf = async (owner: Hex, user: Address, arenas: Parameters<typeof curatedOf>[1], cs: Candidate[], a: Appetite) =>
  ensureSession(owner, curatedOf(user, arenas, cs, { maxMovesPerDay: Math.max(1, a.maxMovesPerDay), ttlSeconds: DAY }));

let seq = 0;
const uid = () => `${Date.now().toString(36)}-${(seq++).toString(36)}`;
let explained = false;

async function waiting(dec: Extract<Decision, { action: "move" }>) {
  for (const [d, vault] of [
    [dec.from.d, dec.from.vault],
    [dec.target.d, dec.target.vault],
  ] as const) {
    const { bps, cap } = await driftBps(client, d, vault);
    if (bps > cap)
      return `Waiting: ${d.arenaLabel} price moved ${bps}bps from its last window close (vault cap ${cap}bps). The vault refuses deposits and withdrawals until it settles.`;
  }
  return null;
}

async function tick(owner: Hex, user: Address) {
  const { arenas, cs, dec, view } = await read(user);
  emit({ view });
  const last = st.log[0];
  const first = !explained;
  explained = true;
  const wait = dec.action === "move" ? await waiting(dec) : null;
  const sameReasons = last?.action === dec.action && last.reasons.join() === dec.reasons.join();
  if (dec.action === "hold" && !first && sameReasons) {
    emit({ log: [{ ...last, at: Date.now(), count: last.count + 1 }, ...st.log.slice(1)] });
    return;
  }
  if (wait && sameReasons && last.text?.startsWith("Waiting:") && !last.tx && !last.error) {
    emit({ log: [{ ...last, at: Date.now(), text: wait, count: last.count + 1 }, ...st.log.slice(1)] });
    return;
  }
  const e: Entry = { id: uid(), at: Date.now(), action: dec.action, reasons: dec.reasons, text: wait ?? undefined, count: 1 };
  emit({ log: [e, ...st.log].slice(0, MAX) });
  const patch = (p: Partial<Entry>) => emit({ log: st.log.map((x) => (x.id === e.id ? { ...x, ...p } : x)) });
  if (wait) return;
  if (dec.action !== "hold" || first) void explain(dec, view.appetite).then((text) => patch({ text }));
  if (dec.action === "hold") return;
  let calls: Call[];
  try {
    calls = dec.action === "prepare" ? prepareCalls(dec.target) : await moveCalls(client, dec.from, dec.target.vault, dec.target.d, user);
    const session = await sessionOf(owner, user, arenas, cs, view.appetite);
    const { receipt } = await executeUserOp(session, calls);
    if (dec.action === "move") noteMove();
    patch({ tx: receipt.transactionHash });
    toast({
      title: dec.action === "prepare" ? `Follow vault created for ${tag(dec.target)}` : `Autopilot moved your LP: ${view.holding?.label ?? short(dec.from.vault)} → ${tag(dec.target)}`,
      tx: receipt.transactionHash,
      arena: dec.target.d.arenaLabel,
    });
    for (const k of ["position", "portfolio-vaults", "balances"]) void queryClient.invalidateQueries({ queryKey: [k] });
    emit({ view: (await read(user)).view });
  } catch (err) {
    patch({ error: policyError(err) });
  }
}

let looping = false;
async function loop(owner: Hex, user: Address) {
  if (looping) return;
  looping = true;
  explained = false;
  try {
    while (st.running) {
      emit({ ticking: true });
      try {
        await tick(owner, user);
        emit({ error: undefined });
      } catch (e) {
        emit({ error: errText(e) });
      } finally {
        emit({ ticking: false });
      }
      for (let i = 0; i < PACE && st.running; i++) await sleep(1000);
    }
  } finally {
    looping = false;
  }
}

export const autopilot = {
  async start(owner: Hex, user: Address) {
    if (st.running) return;
    if (deployment?.lpNamer && !(await lpRecord(client, deployment, user))) throw new Error("Claim your LP name first");
    if (st.running) return;
    emit({ running: true, error: undefined });
    void loop(owner, user);
  },
  stop() {
    emit({ running: false });
  },
  async refresh(user: Address) {
    try {
      emit({ view: (await read(user)).view });
    } catch (e) {
      emit({ error: errText(e) });
    }
  },
  async guardrail(owner: Hex, user: Address) {
    const e: Entry = { id: uid(), at: Date.now(), action: "guardrail", reasons: [`approve(${DEAD}, 0) on token0: spender is not a curated vault`], count: 1 };
    emit({ log: [e, ...st.log].slice(0, MAX) });
    const patch = (p: Partial<Entry>) => emit({ log: st.log.map((x) => (x.id === e.id ? { ...x, ...p } : x)) });
    try {
      const { arenas, cs, view } = await read(user);
      const session = await sessionOf(owner, user, arenas, cs, view.appetite);
      const call: Call = { to: arenas[0].tokens.currency0, data: encodeFunctionData({ abi: mockErc20Abi, functionName: "approve", args: [DEAD, 0n] }) };
      const { receipt } = await executeUserOp(session, [call]);
      patch({ tx: receipt.transactionHash, error: "The session key let a call outside the curated vaults through." });
    } catch (err) {
      patch({ text: policyError(err) });
    }
  },
  clear() {
    emit({ log: [] });
  },
  state: () => st,
  subscribe(cb: (s: AutopilotState) => void) {
    subs.add(cb);
    return () => {
      subs.delete(cb);
    };
  },
};

export const useAutopilot = () => useSyncExternalStore(autopilot.subscribe, autopilot.state);
