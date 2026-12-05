import { useEffect, useMemo, useRef, useState } from "react";
import { createConcierge } from "../agents/concierge";
import { manager, type ThreadItem } from "../agents/manager";
import { PERSONAS } from "../agents/personas";
import { createProposalBus, type ChatItem, type ProposalState } from "../agents/proposal";
import { claudeError, type AgentEvent } from "../agents/runtime";
import { deployment, publicClient } from "../lib/env";
import { errText, short } from "../lib/format";
import { useWallet } from "../lib/wallet";
import { ConfirmCard } from "./ConfirmCard";
import "../styles/chat.css";

type Concierge = Awaited<ReturnType<typeof createConcierge>>;
type Ask = { kind: "ask"; agent: string; question: string; items: ThreadItem[]; done: boolean };

const KICKOFF = "The user just opened the app. Greet them and check their wallet.";
const STARTERS = ["Fund my wallet", "I want to invest", "Show my portfolio", "Rebalance to lower risk"];

const text = (x: unknown) => (x === undefined ? "" : typeof x === "string" ? x : JSON.stringify(x, (_, v) => (typeof v === "bigint" ? v.toString() : v)));
const clip = (s: string, n: number) => (s.length > n ? `${s.slice(0, n)}…` : s);
const firstLine = (s: string) => s.split("\n").map((l) => l.trim()).find(Boolean) ?? "";
const bad = (r: any) => r?.ok === false;

const inputLine = (name: string, input: unknown) => {
  if (name === "exec") return firstLine(String((input as { code?: string } | undefined)?.code ?? ""));
  if (input && typeof input === "object") return Object.entries(input).map(([k, v]) => `${k}=${clip(text(v), 24)}`).join(" ");
  return text(input);
};

const resultLine = (r: unknown) => {
  const x = r as any;
  if (bad(x) && x.error) return `error: ${x.error}`;
  if (x?.ok === true && x.tx) return `ok tx ${short(x.tx)}`;
  return firstLine(text(r));
};

function ToolChip({ item, running }: { item: Extract<ChatItem, { kind: "tool" }>; running: boolean }) {
  const [open, setOpen] = useState(false);
  const pending = item.result === undefined && !item.failed;
  const summary = pending ? inputLine(item.name, item.input) : resultLine(item.result);
  return (
    <div className={`chip${item.failed ? " chip--bad" : ""}${open ? " chip--open" : ""}`}>
      <button className="chip__head" onClick={() => setOpen(!open)}>
        <span className="chip__icon">{item.failed ? "✕" : pending ? (running ? "◌" : "·") : "✓"}</span>
        <span className="chip__name">{item.name}</span>
        <span className="chip__sum">{clip(summary, 90)}</span>
      </button>
      {open && (
        <div className="chip__body">
          <pre>{item.name === "exec" ? String((item.input as { code?: string } | undefined)?.code ?? "") : text(item.input)}</pre>
          {!pending && <pre className="chip__out">{text(item.result)}</pre>}
        </div>
      )}
    </div>
  );
}

const askOf = (agent: string, question: string) =>
  ((manager.state().feed as { kind: string }[]).filter((f) => f.kind === "ask") as Ask[])
    .reverse()
    .find((a) => a.agent.toLowerCase() === agent.toLowerCase() && a.question.trim() === question.trim());

function StrategyThread({ item, running }: { item: Extract<ChatItem, { kind: "tool" }>; running: boolean }) {
  const input = (item.input ?? {}) as { agent?: string; pool?: string; question?: string };
  const r = item.result as { ok?: boolean; agent?: string; pool?: string; answer?: string; error?: string } | undefined;
  const pending = r === undefined && !item.failed;
  const [live, setLive] = useState<ThreadItem[]>([]);
  const agent = String(r?.agent ?? input.agent ?? "strategy");
  const question = String(input.question ?? "");

  useEffect(() => {
    if (!pending) return;
    const pick = () => setLive(askOf(agent, question)?.items ?? []);
    pick();
    return manager.subscribe(pick);
  }, [pending, agent, question]);

  const era = PERSONAS.find((p) => p.label === agent.toLowerCase())?.era ?? "butter";
  const steps = live.filter((x) => x.kind !== "text");
  const draft = [...live].reverse().find((x) => x.kind === "text")?.text;
  return (
    <div className={`thread${item.failed ? " thread--bad" : ""}`}>
      <div className="thread__head">
        <span className={`thread__dot thread__dot--${era}`} />
        <span className="thread__name">{agent}</span>
        {(r?.pool ?? input.pool) && <span className="thread__pool">{r?.pool ?? input.pool}</span>}
      </div>
      <div className="thread__q">{question}</div>
      {steps.map((x, i) => (
        <div key={i} className={`thread__step${x.kind === "error" ? " thread__step--bad" : ""}`}>
          {x.kind === "tx" && x.tx ? `${x.text || "tx"} ${short(x.tx)}` : clip(x.text, 120)}
        </div>
      ))}
      {pending ? (
        <div className="thread__answer thread__answer--live">{draft ?? (running ? "thinking…" : "waiting")}</div>
      ) : item.failed || r?.ok === false ? (
        <div className="thread__answer thread__answer--bad">{r?.error ?? text(item.result)}</div>
      ) : (
        <div className="thread__answer">{r?.answer ?? text(item.result)}</div>
      )}
    </div>
  );
}

export function Chat() {
  const { address, signer, pickBurner, pickInjected, hasInjected, burnerError, connecting } = useWallet();
  const bus = useMemo(createProposalBus, []);
  const [items, setItems] = useState<ChatItem[]>([]);
  const [proposals, setProposals] = useState<Record<string, ProposalState>>({});
  const [busy, setBusy] = useState(false);
  const [ready, setReady] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [draft, setDraft] = useState("");
  const agent = useRef<Concierge | null>(null);
  const scroller = useRef<HTMLDivElement>(null);
  const seen = useRef(new Set<string>());

  const push = (it: ChatItem) => setItems((xs) => [...xs, it]);

  useEffect(
    () =>
      bus.subscribe((p) => {
        if (!seen.current.has(p.id)) {
          seen.current.add(p.id);
          push({ kind: "proposal", id: `proposal-${p.id}`, proposalId: p.id });
        }
        setProposals((m) => ({ ...m, [p.id]: p }));
      }),
    [bus],
  );

  useEffect(() => {
    const el = scroller.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [items, proposals, busy]);

  const run = async (prompt: string, hidden = false) => {
    const a = agent.current;
    if (!a || busy) return;
    if (!hidden) push({ kind: "user", id: crypto.randomUUID(), text: prompt });
    setBusy(true);
    setNotice(null);
    try {
      await a.ask(prompt);
    } catch (e) {
      if (agent.current === a) push({ kind: "error", id: crypto.randomUUID(), text: claudeError(errText(e))?.message ?? errText(e) });
    } finally {
      if (agent.current === a) setBusy(false);
    }
  };

  useEffect(() => {
    if (!address || !deployment) return;
    let live = true;
    let mine: Concierge | null = null;
    setItems([]);
    setProposals({});
    setReady(false);
    setBusy(false);
    setNotice(null);

    const onEvent = (e: AgentEvent) => {
      if (!live) return;
      const c = e.type === "run.failed" || e.type === "model.attempt.retrying" ? claudeError(JSON.stringify(e.payload)) : null;
      if (e.type === "model.attempt.retrying") return setNotice(c?.message ?? "Claude is busy, retrying…");
      if (e.type === "assistant.delta") setNotice(null);
      if ((e.type === "tool.call" || e.type === "tool.result") && !e.payload.host) return;
      const id = e.payload.item_id as string | undefined;
      const callId = e.payload.call_id as string | undefined;
      setItems((xs) => {
        const next = [...xs];
        const at = id ? next.findIndex((x) => x.kind === "assistant" && x.id === id) : -1;
        if (e.type === "assistant.delta") {
          const delta = String(e.payload.text ?? "");
          const cur = next[at];
          if (cur?.kind === "assistant") next[at] = { ...cur, text: cur.text + delta };
          else next.push({ kind: "assistant", id: id ?? crypto.randomUUID(), text: delta });
        } else if (e.type === "assistant.message") {
          const t = String(e.payload.text ?? "");
          const cur = next[at];
          if (cur?.kind === "assistant") next[at] = { ...cur, text: t || cur.text };
          else if (t) next.push({ kind: "assistant", id: id ?? crypto.randomUUID(), text: t });
        } else if (e.type === "tool.call") {
          next.push({ kind: "tool", id: callId ?? crypto.randomUUID(), name: String(e.payload.tool ?? "tool"), input: e.payload.arguments });
        } else if (e.type === "tool.result") {
          const i = callId ? next.findIndex((x) => x.kind === "tool" && x.id === callId) : next.map((x) => x.kind === "tool" && x.result === undefined).lastIndexOf(true);
          const cur = next[i];
          if (cur?.kind !== "tool") return xs;
          const failed = e.payload.status === "error" || e.payload.status === "failed" || bad(e.payload.result);
          next[i] = { ...cur, result: e.payload.result ?? e.payload.status ?? "", failed };
        } else if (e.type === "run.failed") {
          next.push({ kind: "error", id: crypto.randomUUID(), text: c?.message ?? clip(text(e.payload.error ?? e.payload), 240) });
        } else return xs;
        return next;
      });
    };

    createConcierge({ bus, client: publicClient, d: deployment, user: address, onEvent }).then(
      (a) => {
        if (!live) return a.dispose();
        mine = a;
        agent.current = a;
        setReady(true);
        setBusy(true);
        a.ask(KICKOFF)
          .catch((e) => live && push({ kind: "error", id: crypto.randomUUID(), text: claudeError(errText(e))?.message ?? errText(e) }))
          .finally(() => live && setBusy(false));
      },
      (e) => live && push({ kind: "error", id: crypto.randomUUID(), text: errText(e) }),
    );

    return () => {
      live = false;
      agent.current = null;
      mine?.dispose();
      bus.rejectAll();
    };
  }, [address, bus]);

  const submit = () => {
    const t = draft.trim();
    if (!t || busy || !ready) return;
    setDraft("");
    run(t);
  };

  if (!deployment)
    return (
      <div className="chat chat--center">
        <p className="chat__hint">No arena deployment found for this network.</p>
      </div>
    );

  if (!address)
    return (
      <div className="chat chat--center">
        <div className="chat__connect">
          <p className="chat__kicker">colosseo</p>
          <h2>Your LP concierge</h2>
          <p className="chat__hint">Pick a wallet to start. The burner is a gas-free smart account kept in this browser.</p>
          <div className="chat__connect-actions">
            <button className="rp-btn rp-btn--primary rp-btn--sm" onClick={pickBurner}>
              Use burner wallet
            </button>
            {hasInjected && (
              <button className="rp-btn rp-btn--outline rp-btn--sm" disabled={connecting} onClick={pickInjected}>
                {connecting ? "Connecting…" : "Browser wallet"}
              </button>
            )}
          </div>
        </div>
      </div>
    );

  const spoke = items.some((x) => x.kind === "user");

  return (
    <div className="chat">
      <div className="chat__log" ref={scroller}>
        <div className="chat__inner">
          {items.length === 0 && (
            <div className="chat__empty">
              <p className="chat__kicker">concierge · {short(address)}</p>
              <p>Hi. I manage your liquidity: fund your wallet, pick a risk level, invest, rebalance.</p>
            </div>
          )}
          {items.map((it) => {
            if (it.kind === "user")
              return (
                <div key={it.id} className="msg msg--user">
                  {it.text}
                </div>
              );
            if (it.kind === "assistant")
              return (
                <div key={it.id} className="msg msg--assistant">
                  {it.text}
                </div>
              );
            if (it.kind === "tool")
              return it.name === "ask_strategy" ? <StrategyThread key={it.id} item={it} running={busy} /> : <ToolChip key={it.id} item={it} running={busy} />;
            if (it.kind === "proposal") {
              const p = proposals[it.proposalId] ?? bus.get(it.proposalId);
              return p ? <ConfirmCard key={it.id} p={p} bus={bus} /> : null;
            }
            return (
              <div key={it.id} className="msg msg--error">
                {it.text}
              </div>
            );
          })}
          {(busy || !ready) && <div className="chat__thinking">{notice ?? (ready ? "thinking…" : "starting concierge…")}</div>}
          {burnerError && <div className="msg msg--error">{burnerError}</div>}
        </div>
      </div>
      <div className="chat__dock">
        {!spoke && (
          <div className="chat__starters">
            {STARTERS.map((s) => (
              <button key={s} className="starter" disabled={busy || !ready} onClick={() => run(s)}>
                {s}
              </button>
            ))}
          </div>
        )}
        <form
          className="chat__form"
          onSubmit={(e) => {
            e.preventDefault();
            submit();
          }}
        >
          <textarea
            className="chat__input"
            rows={1}
            value={draft}
            placeholder={signer ? "Ask your concierge…" : "Ask your concierge… (wallet still loading)"}
            disabled={busy || !ready}
            onChange={(e) => setDraft(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) {
                e.preventDefault();
                submit();
              }
            }}
          />
          <button className="rp-btn rp-btn--primary rp-btn--sm" type="submit" disabled={busy || !ready || !draft.trim()}>
            Send
          </button>
        </form>
      </div>
    </div>
  );
}
