import { THESIS, arenaStatus, followVaultOf, leaderboard, vaultInfo } from "@colosseo/sdk";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useRef, useState, type FormEvent, type ReactNode } from "react";
import { manager, nameOf, useManager, type FeedItem, type ThreadItem } from "../agents/manager";
import { PERSONAS } from "../agents/personas";
import { publicClient as client } from "../lib/env";
import { errText, scorePct, short, tokens } from "../lib/format";
import { regimeFor } from "../lib/market";
import { usePools, type Pool } from "../lib/pools";
import { ActionButton, TxLink } from "./ui";
import "../styles/chat.css";
import "../styles/pools.css";

const REGIME = /^(calm|choppy|trend up|trend down):\s*([\s\S]*)$/;

const did = (a: Extract<FeedItem, { kind: "agent" }>) => {
  const txs = a.items.flatMap((i) => (i.kind === "tx" ? [i.text] : []));
  if (txs.includes("Claim crown")) return "claimed the crown";
  if (txs.some((t) => t.startsWith("Rebalance"))) return "moved its range";
  if (a.items.some((i) => i.kind === "error")) return "blocked";
  return a.done ? "held" : "thinking…";
};

const personaOf = (name: string) => PERSONAS.find((p) => name === p.label || name.startsWith(`${p.label}-`));

export function Pools() {
  const pools = usePools();
  const st = useManager();
  const qc = useQueryClient();
  const txs = st.feed.reduce((n, x) => n + ("items" in x ? x.items.filter((i) => i.kind === "tx").length : 0), 0);

  useEffect(() => {
    void qc.invalidateQueries({ queryKey: ["pool-board"] });
  }, [txs, st.stepping, qc]);

  return (
    <div className="pools">
      <Milestones pools={pools.data ?? []} />
      <section className="pools__board">
        {pools.isLoading && <p className="chat__thinking">Loading pools…</p>}
        {pools.error && <p className="msg--error">{errText(pools.error)}</p>}
        {pools.data?.map((p) => <PoolCard key={p.id} pool={p} feed={st.feed} />)}
      </section>
      <Feed />
    </div>
  );
}

function Milestones({ pools }: { pools: Pool[] }) {
  const st = useManager();
  const m = st.milestones;
  const [now, setNow] = useState(Date.now());

  useEffect(() => {
    if (!st.running) return;
    const t = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(t);
  }, [st.running]);

  const seated = Object.values(m.seated).reduce((a, b) => a + b, 0);
  const max = pools.reduce((a, p) => a + p.d.params.maxSeats, 0);
  const round = Math.max(0, ...Object.values(st.rounds));
  const next = st.stepping ? "round running" : st.running && st.nextAt ? `next round in ${Math.max(0, Math.ceil((st.nextAt - now) / 1000))}s` : null;
  const steps: [string, boolean, ReactNode][] = [
    ["Seat agents", seated > 0, `${seated}/${max} seated`],
    ["Market running", round > 0, [st.phase, round ? `round ${round} · ${regimeFor(round).name}` : "not started", next].filter(Boolean).join(" · ")],
    [
      "Crown claimed",
      !!m.firstCrown,
      m.firstCrown ? (
        <>
          {m.firstCrown.who} on {m.firstCrown.pool} {m.firstCrown.tx && <TxLink hash={m.firstCrown.tx} />}
        </>
      ) : (
        "no leader yet"
      ),
    ],
    [
      "Scores on-chain",
      !!m.lastSync,
      m.lastSync ? (
        <>
          synced {new Date(m.lastSync.at).toLocaleTimeString()} {m.lastSync.tx && <TxLink hash={m.lastSync.tx} />}
        </>
      ) : (
        "not synced yet"
      ),
    ],
  ];

  return (
    <ol className="milestones">
      {steps.map(([title, on, text], i) => (
        <li key={title} className={`milestone${on ? " is-on" : ""}`}>
          <span className="step__num">{on ? "✓" : i + 1}</span>
          <span className="milestone__body">
            <span className="milestone__title">{title}</span>
            <span className="milestone__text">{text}</span>
          </span>
        </li>
      ))}
    </ol>
  );
}

function PoolCard({ pool, feed }: { pool: Pool; feed: FeedItem[] }) {
  const board = useQuery({
    queryKey: ["pool-board", pool.id],
    refetchInterval: 15_000,
    queryFn: async () => {
      const [rows, status] = await Promise.all([leaderboard(client, pool.d), arenaStatus(client, pool.d)]);
      const tvl = await Promise.all(
        rows.map(async (r) => {
          const v = r.agentId == null ? null : await followVaultOf(client, pool.d, r.agentId);
          return v ? (await vaultInfo(client, v)).totalValue : null;
        }),
      );
      return { rows, tick: status.pool.tick, tvl };
    },
  });
  const rows = board.data?.rows ?? [];
  const tick = board.data?.tick ?? 0;
  const lo = Math.min(tick, ...rows.map((r) => r.tickLower));
  const hi = Math.max(tick, ...rows.map((r) => r.tickUpper));
  const pad = Math.max(60, (hi - lo) * 0.1);
  const at = (t: number) => ((t - lo + pad) / (hi - lo + 2 * pad)) * 100;
  const leader = rows.find((r) => r.isLeader);
  const regimeOf = (agent: string) => {
    const x = [...feed].reverse().find((x) => x.kind === "agent" && x.pool === pool.label && x.agent === agent && x.regime);
    return x?.kind === "agent" ? x.regime : undefined;
  };

  return (
    <article className="pool">
      <header className="pool__head">
        <span className="pool__name">{pool.label}</span>
        <span className="pool__fee">{(pool.fee / 10000).toFixed(2)}% fee</span>
        {board.data && <span className="pool__tick">tick {tick}</span>}
      </header>
      {board.isLoading && <p className="chat__thinking">Reading the arena…</p>}
      {board.error && <p className="msg--error">{errText(board.error)}</p>}
      {board.data && !rows.length && <p className="chat__hint">No strategies seated yet. Step a round to seat them.</p>}
      {rows.length > 0 && (
        <p className={`pool__winner${leader ? "" : " is-open"}`}>
          {leader ? (
            <>
              <strong>{nameOf(leader)} is winning</strong> · score {leader.scoreOk ? scorePct(leader.score) : "warming"} · the LPs' crown vault copies its range
            </>
          ) : (
            <>
              <strong>Crown is open</strong> · no winner yet
            </>
          )}
        </p>
      )}
      <ul className="lanes">
        {rows.map((r, i) => {
          const name = nameOf(r);
          const p = personaOf(name);
          const thesis = r.agent?.texts[THESIS] ?? "";
          const m = thesis.match(REGIME);
          const regime = m?.[1] ?? (p && regimeOf(p.label));
          const tvl = board.data?.tvl[i];
          return (
            <li key={r.seat} className={`lane${r.isLeader ? " is-leader" : ""}`}>
              <div className="lane__top">
                <span className={`lane__dot rp-era--${p?.era ?? "butter"}`} />
                <span className="lane__name">{name}</span>
                <span className="lane__risk">{p?.risk ?? "outside"}</span>
                {r.isLeader && <span className="tag tag--butter">crown</span>}
                <span className="lane__score">{r.scoreOk ? scorePct(r.score) : "warming"}</span>
              </div>
              <div className="lane__bar" title={`[${r.tickLower}, ${r.tickUpper}] · tick ${tick}`}>
                <span className={`lane__range rp-era--${p?.era ?? "butter"}`} style={{ left: `${at(r.tickLower)}%`, width: `${Math.max(1, at(r.tickUpper) - at(r.tickLower))}%` }} />
                <span className="lane__tick" style={{ left: `${at(tick)}%` }} />
              </div>
              <div className="lane__meta">
                <span>
                  [{r.tickLower}, {r.tickUpper}]
                </span>
                {regime && <span className="lane__regime">{regime}</span>}
                {tvl != null && <span>followers {tokens(tvl, 2)}</span>}
              </div>
              {(m?.[2] || thesis) && <p className="lane__reason">{m?.[2] || thesis}</p>}
            </li>
          );
        })}
      </ul>
    </article>
  );
}

type Group = { id: string; head: Extract<FeedItem, { kind: "round" }>; agents: Extract<FeedItem, { kind: "agent" }>[] } | { id: string; item: FeedItem };

const grouped = (feed: FeedItem[]) => {
  const out: Group[] = [];
  for (const x of feed) {
    if (x.kind === "round") out.push({ id: x.id, head: x, agents: [] });
    else if (x.kind === "agent" && x.round > 0) {
      const g = [...out].reverse().find((g) => "head" in g && g.head.pool === x.pool && g.head.round === x.round);
      if (g && "head" in g) g.agents.push(x);
      else out.push({ id: x.id, item: x });
    } else out.push({ id: x.id, item: x });
  }
  return out;
};

function Feed() {
  const st = useManager();
  const [text, setText] = useState("");
  const [hint, setHint] = useState<string | null>(null);
  const [shut, setShut] = useState<Record<string, boolean>>({});
  const log = useRef<HTMLDivElement>(null);
  const groups = grouped(st.feed);
  const rounds = groups.filter((g) => "head" in g);
  const recent = new Set(rounds.slice(-2).map((g) => g.id));
  const agents = manager.agents();

  useEffect(() => {
    log.current?.scrollTo({ top: log.current.scrollHeight });
  }, [st.feed]);

  const send = (e: FormEvent) => {
    e.preventDefault();
    const m = text.trim().match(/^@([a-z0-9-]+)(?:@(\S+))?\s+([\s\S]+)$/i);
    if (!m) return setHint("Ask a strategy with @agent question, or @agent@pool question.");
    const [, agent, pool, q] = m;
    if (!agents.some((a) => a.agent === agent.toLowerCase())) return setHint(`No strategy named ${agent}. Try ${[...new Set(agents.map((a) => a.agent))].map((a) => `@${a}`).join(", ")}.`);
    setHint(null);
    setText("");
    manager.ask(pool ?? "", agent, q).catch((err) => setHint(errText(err)));
  };

  return (
    <section className="pools__feed">
      <div className="chat__log" ref={log}>
        <div className="feed-log">
          {!st.feed.length && (
            <div className="chat__empty">
              <p className="chat__kicker">Strategy manager</p>
              <p>Start the pools to run rounds: the market moves, then every strategy reads the arena and acts on its own account. Ask any of them with @name.</p>
            </div>
          )}
          {groups.map((g) =>
            "head" in g ? (
              <div key={g.id} className="round">
                <button className="round__head" onClick={() => setShut({ ...shut, [g.id]: !(shut[g.id] ?? !recent.has(g.id)) })}>
                  <span>{(shut[g.id] ?? !recent.has(g.id)) ? "▸" : "▾"}</span>
                  <span className="round__title">
                    Round {g.head.round} · {g.head.pool}
                  </span>
                  <span className="round__sum">
                    {g.agents.map((a, i) => (
                      <span key={a.id} className={did(a) === "claimed the crown" ? "is-crown" : undefined}>
                        {i ? " · " : ""}
                        {a.agent} {did(a)}
                      </span>
                    ))}
                  </span>
                </button>
                {!(shut[g.id] ?? !recent.has(g.id)) && (
                  <div className="round__body">
                    {g.agents.map((a) => (
                      <Thread key={a.id} title={a.agent} sub={a.regime} items={a.items} done={a.done} />
                    ))}
                  </div>
                )}
              </div>
            ) : g.item.kind === "event" ? (
              <p key={g.id} className={`feed-event${/took the crown/.test(g.item.text) ? " feed-event--crown" : ""}`}>
                {g.item.text}
              </p>
            ) : g.item.kind === "ask" ? (
              <div key={g.id} className="feed-ask">
                <p className="msg msg--user">
                  @{g.item.agent}@{g.item.pool} {g.item.question}
                </p>
                <Thread title={g.item.agent} sub={g.item.pool} items={g.item.items} done={g.item.done} />
              </div>
            ) : g.item.kind === "agent" ? (
              <Thread key={g.id} title={`${g.item.agent} enters ${g.item.pool}`} items={g.item.items} done={g.item.done} />
            ) : null,
          )}
          {st.error && <p className="msg msg--error">{st.error}</p>}
        </div>
      </div>
      <div className="chat__dock">
        <div className="chat__starters">
          <button className={`rp-btn rp-btn--sm ${st.running ? "rp-btn--outline" : "rp-btn--primary"}`} onClick={() => (st.running ? manager.stop() : manager.start())}>
            {st.running ? "Stop" : "Start pools"}
          </button>
          {Object.entries(st.rounds).map(([pool, n]) => (
            <span key={pool} className="feed-count">
              {pool} · round {n}
            </span>
          ))}
        </div>
        <details className="pools__controls">
          <summary>Controls</summary>
          <div className="chat__starters">
            <ActionButton className="starter" disabled={st.stepping} busyLabel="Round running…" onRun={manager.step}>
              {st.stepping ? "Round running…" : "Step round"}
            </ActionButton>
            <ActionButton className="starter" disabled={st.stepping} busyLabel="Swapping…" onRun={manager.noise}>
              Swap noise
            </ActionButton>
          </div>
          <form className="chat__form" onSubmit={send}>
            <input className="chat__input" value={text} onChange={(e) => setText(e.target.value)} placeholder="@hawk why so narrow?" spellCheck={false} />
            <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={!text.trim()}>
              Ask
            </button>
          </form>
          {hint && <p className="chat__hint">{hint}</p>}
        </details>
      </div>
    </section>
  );
}

function Thread({ title, sub, items, done }: { title: string; sub?: string; items: ThreadItem[]; done: boolean }) {
  const p = personaOf(title.split(" ")[0]);
  const reads = items.filter((it) => it.kind === "tool");
  const shown = items.filter((it) => it.kind !== "tool");
  return (
    <div className="thread">
      <div className="thread__head">
        <span className={`lane__dot rp-era--${p?.era ?? "butter"}`} />
        <span className="thread__name">{title}</span>
        {sub && <span className="lane__regime">{sub}</span>}
        {!done && <span className="chat__thinking">thinking…</span>}
      </div>
      <div className="thread__body">
        {reads.length > 0 && (
          <details className="thread__reads">
            <summary>
              read {reads.length} {reads.length === 1 ? "thing" : "things"}
            </summary>
            {reads.map((it, i) => (
              <code key={i} className="thread__line">
                → {it.text}
              </code>
            ))}
          </details>
        )}
        {shown.map((it, i) =>
          it.kind === "text" ? (
            <p key={i} className="thread__text">
              {it.text}
            </p>
          ) : it.kind === "tx" ? (
            <p key={i} className="thread__tx">
              ✓ {it.text} {it.tx && <TxLink hash={it.tx} />}
            </p>
          ) : (
            <code key={i} className={`thread__line${it.kind === "error" ? " is-bad" : ""}`}>
              {it.kind === "tool" ? "→ " : "✕ "}
              {it.text}
            </code>
          ),
        )}
      </div>
    </div>
  );
}
