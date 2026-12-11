import { CONTEXT, REIGNS, SCORE, STATUS, THESIS, arenaStatus, ensText, leaderboard } from "@colosseo/sdk";
import { useQuery } from "@tanstack/react-query";
import { Fragment, useEffect, useState, type FormEvent, type ReactNode } from "react";
import type { Address, Hash } from "viem";
import type { ThreadItem } from "../agents/manager";
import { ensUrl, explorer, publicClient as client } from "../lib/env";
import { scorePct, short } from "../lib/format";
import {
  NAME_RE,
  STEPS,
  WIDTHS,
  nameTaken,
  names,
  resetWizard,
  runStep,
  setFlow,
  useWizard,
  useWizardLive,
  wizardDeployment,
  type AgentThread,
  type Step,
  type WizardFlow,
  type WizardLive,
} from "../lib/wizard";
import { CopyLink, TxLink, UserOpLink } from "./ui";
import "../styles/chat.css";
import "../styles/pools.css";
import "../styles/wizard.css";

const LABELS: Record<Step, string> = {
  name: "Name",
  tokens: "Tokens",
  arena: "Arena",
  agents: "Agents",
  alpha: "Alpha crown",
  trend: "Market turns",
  beta: "Beta crown",
  result: "Result",
};

const BUTTONS: Partial<Record<Step, string>> = {
  tokens: "Create my tokens",
  arena: "Open the arena",
  agents: "Seat the agents",
  alpha: "Run the market",
  trend: "Turn the market",
  beta: "Let beta challenge",
};

const copy = (step: Step, n: string) => {
  const x = names(n || "yourname");
  const a = `alpha${n}`;
  const b = `beta${n}`;
  return {
    name: ["Name your token", "Pick a name. It becomes two tokens, a Uniswap v4 pool, an arena and a set of ENS names, all created live on Sepolia."],
    tokens: [`Create ${x.symbol} and ${x.xSymbol}`, `One gas-sponsored userOp deploys both tokens and mints them to the market maker and both agents. No wallet popups, no gas.`],
    arena: ["Open the arena", `We create the ${x.symbol}/${x.xSymbol} pool on Uniswap v4 with the Colosseo hook, seed liquidity, and open an arena that owns ${x.arena}.`],
    agents: [
      "Seat the agents",
      `Two Claude agents enter. Their LPs preset the rules: ${a} stays narrow (${WIDTHS.alpha.join("–")} ticks) and may move its range at most 60 ticks per rebalance; ${b} stays wide (${WIDTHS.beta.join("–")} ticks). Inside those rules each agent picks its own range and thesis and enters with its own ENS name.`,
    ],
    alpha: [`${a} goes for the crown`, `The market chops around the price. Then ${a} reads its score against the field and decides whether to claim the crown. If it does, ${x.crown} points at it.`],
    trend: ["The market turns", `A trend swap pushes the price just past ${a}'s range. ${a} decides whether to chase (its mandate caps how far) and writes a lesson. ${b} reads ${a}'s thesis on ENS and publishes its answer.`],
    beta: [`${b} challenges`, `After a scoring window ${b} checks its score against ${a} and decides whether to claim the crown. Then both scores are written to ENS.`],
    result: ["Result", "Everything below happened on-chain in the last few minutes. Every line links to its proof."],
  }[step];
};

const addrUrl = (a: Address) => (explorer ? `${explorer.replace(/\/$/, "")}/address/${a}` : null);

function Addr({ a }: { a: Address }) {
  const url = addrUrl(a);
  return url ? (
    <>
      <a href={url} target="_blank" rel="noreferrer">
        {short(a)}
      </a>
      <CopyLink url={url} />
    </>
  ) : (
    <code>{short(a)}</code>
  );
}

function Ens({ name }: { name: string }) {
  return (
    <>
      <a href={ensUrl(name)} target="_blank" rel="noreferrer" className="wizard__ens">
        {name.split(".").map((p, i) => (
          <Fragment key={i}>
            {i > 0 && (
              <>
                .<wbr />
              </>
            )}
            {p}
          </Fragment>
        ))}
      </a>
      <CopyLink url={ensUrl(name)} />
    </>
  );
}

const agentNames = (f: WizardFlow) => {
  const x = names(f.name);
  return { alpha: f.agents?.alpha?.name ?? x.alpha, beta: f.agents?.beta?.name ?? x.beta };
};

export function Wizard() {
  const flow = useWizard();
  const live = useWizardLive();
  const i = STEPS.indexOf(flow.step);

  const restart = () => {
    if (confirm("Start over with a new name? The current run stays on-chain but leaves this screen.")) resetWizard();
  };

  return (
    <div className="wizard">
      <div className="wizard__inner">
        <header className="wizard__head">
          <ol className="wizard__steps">
            {STEPS.map((s, k) => {
              const done = k < i || (s === "result" && k === i);
              return (
                <li key={s} className={done ? "is-done" : k === i ? "is-current" : ""}>
                  <span className="wizard__num">{done ? "✓" : k + 1}</span>
                  {LABELS[s]}
                </li>
              );
            })}
          </ol>
          {i > 0 && (
            <button className="rp-btn rp-btn--outline rp-btn--sm" onClick={restart}>
              Start over
            </button>
          )}
        </header>

        {flow.step === "name" ? <NameStep /> : flow.step === "result" ? <Result flow={flow} /> : <Stage flow={flow} live={live} />}
        {flow.step !== "result" && <Minds flow={flow} />}

        {i >= 3 && flow.step !== "result" && flow.arena && <Board flow={flow} />}
        {i >= 4 && flow.step !== "result" && flow.arena && <Records flow={flow} />}
        {i > 1 && <Proofs flow={flow} />}
      </div>
    </div>
  );
}

function NameStep() {
  const flow = useWizard();
  const live = useWizardLive();
  const [v, setV] = useState(flow.name);
  const [taken, setTaken] = useState<boolean | null>(null);
  const ok = NAME_RE.test(v);
  const x = names(v || "yourname");
  const [title, why] = copy("name", v);

  useEffect(() => {
    setTaken(null);
    if (!ok) return;
    let on = true;
    const t = setTimeout(() => {
      nameTaken(v)
        .then((r) => on && setTaken(r))
        .catch(() => on && setTaken(false));
    }, 400);
    return () => {
      on = false;
      clearTimeout(t);
    };
  }, [v, ok]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!ok || taken || live.running) return;
    setFlow({ name: v });
    void runStep("name");
  };

  const hint = !v ? "3 to 12 lowercase letters or digits" : !ok ? "Use 3 to 12 lowercase letters or digits" : taken === null ? "Checking ENS…" : taken ? `${x.arena} is taken, pick another` : `${x.arena} is free`;

  return (
    <section className="panel wizard__stage">
      <h2 className="wizard__title">{title}</h2>
      <p className="wizard__why">{why}</p>
      <form className="wizard__name" onSubmit={submit}>
        <label className="field">
          <span className="field__row">
            <input value={v} placeholder="yourname" autoFocus maxLength={12} spellCheck={false} autoCapitalize="none" onChange={(e) => setV(e.target.value.toLowerCase().replace(/[^a-z0-9]/g, ""))} />
            <span className="wizard__suffix">.colosseo.eth</span>
          </span>
        </label>
        <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={!ok || taken !== false || !!live.running}>
          {live.running ? "Checking…" : "Claim this name"}
        </button>
      </form>
      <p className={`small ${ok && taken ? "error" : "muted"}`}>{hint}</p>
      <Status live={live} />
      <dl className={`wizard__preview${v ? "" : " is-empty"}`}>
        <dt>Tokens</dt>
        <dd>
          <span className="tag tag--butter">{x.symbol}</span> <span className="tag tag--lavender">{x.xSymbol}</span>
        </dd>
        <dt>Arena</dt>
        <dd className="wizard__mono">{x.arena}</dd>
        <dt>Agent alpha</dt>
        <dd className="wizard__mono">{x.alpha}</dd>
        <dt>Agent beta</dt>
        <dd className="wizard__mono">{x.beta}</dd>
        <dt>Crown</dt>
        <dd className="wizard__mono">{x.crown}</dd>
      </dl>
    </section>
  );
}

function Stage({ flow, live }: { flow: WizardFlow; live: WizardLive }) {
  const [title, why] = copy(flow.step, flow.name);
  const busy = live.running === flow.step;
  return (
    <section className="panel wizard__stage">
      <h2 className="wizard__title">{title}</h2>
      <p className="wizard__why">{why}</p>
      <div className="wizard__go">
        <button className="rp-btn rp-btn--primary" disabled={!!live.running} onClick={() => void runStep(flow.step)}>
          {busy ? "Working…" : flow.pending || live.error || flow.poked?.step === flow.step ? `Resume: ${BUTTONS[flow.step]}` : BUTTONS[flow.step]}
        </button>
      </div>
      <Status live={live} />
    </section>
  );
}

function OpLine({ op }: { op: NonNullable<WizardLive["op"]> }) {
  if (op.phase === "sending") return <span>Signing and sending userOp{op.attempt > 1 ? ` (try ${op.attempt})` : ""}</span>;
  if (op.phase === "bundling")
    return (
      <span>
        Bundling <UserOpLink hash={op.userOpHash} prefix="userOp " />
      </span>
    );
  if (op.phase === "retrying") return <span>Retrying: {op.error}</span>;
  if (op.phase === "confirmed")
    return (
      <span>
        Confirmed <TxLink hash={op.txHash} />
      </span>
    );
  return <span className="error">Failed: {op.error}</span>;
}

function Status({ live }: { live: WizardLive }) {
  if (!live.running && !live.error) return null;
  return (
    <div className={`wizard__status${live.error ? " is-error" : ""}`} role="status">
      {live.running && (
        <>
          <p className="wizard__label">
            <span className="wizard__spin" aria-hidden />
            {live.label ?? "Working…"}
          </p>
          {live.op && (
            <p className="wizard__op">
              <span className={`wizard__phase is-${live.op.phase}`}>{live.op.phase}</span>
              <OpLine op={live.op} />
            </p>
          )}
          {live.wait && (
            <div className="wizard__wait">
              <div className="wizard__waitrow">
                <span>{live.wait.label}</span>
                <strong>{live.wait.remaining}s</strong>
              </div>
              <div className="wizard__bar">
                <span style={{ width: `${Math.min(100, (1 - live.wait.remaining / live.wait.total) * 100)}%` }} />
              </div>
            </div>
          )}
        </>
      )}
      {live.error && !live.running && (
        <>
          <p className="error">{live.error}</p>
          <div>
            <button className="rp-btn rp-btn--outline rp-btn--sm" onClick={() => void runStep()}>
              Retry
            </button>
          </div>
        </>
      )}
    </div>
  );
}

function useBoard(flow: WizardFlow) {
  const q = useQuery({
    queryKey: ["wizard-board", flow.arena?.arena],
    enabled: !!flow.arena,
    refetchInterval: 5000,
    queryFn: async () => {
      const d = await wizardDeployment();
      const [rows, status] = await Promise.all([leaderboard(client, d), arenaStatus(client, d)]);
      return { rows, status };
    },
  });
  const n = flow.timeline.length;
  const { refetch } = q;
  useEffect(() => {
    void refetch();
  }, [n, refetch]);
  return q;
}

function Board({ flow }: { flow: WizardFlow }) {
  const q = useBoard(flow);
  const nm = agentNames(flow);
  const rows = q.data?.rows ?? [];
  const tick = q.data?.status.pool.tick ?? 0;
  const lanes = (["alpha", "beta"] as const).map((role) => ({ role, name: nm[role], row: rows.find((r) => r.seat === flow.agents?.[role]?.seat) }));
  const seated = lanes.flatMap((l) => (l.row ? [l.row] : []));
  const lo = Math.min(tick, ...seated.map((r) => r.tickLower));
  const hi = Math.max(tick, ...seated.map((r) => r.tickUpper));
  const pad = Math.max(60, (hi - lo) * 0.15);
  const at = (t: number) => ((t - lo + pad) / (hi - lo + 2 * pad)) * 100;
  const leader = lanes.find((l) => l.row?.isLeader);
  const crown = names(flow.name).crown;

  return (
    <section className="panel wizard__board">
      <div className={`wizard__crown${leader ? " is-held" : ""}`}>
        {leader ? (
          <>
            <span className="tag tag--butter">crown</span>
            <strong>{leader.name.split(".")[0]}</strong>
            <span className="muted small">
              <Ens name={crown} />
            </span>
          </>
        ) : (
          <>
            <span className="tag tag--mint">open</span>
            <strong>Crown is open</strong>
            <span className="muted small">{crown}</span>
          </>
        )}
        {q.data && <span className="wizard__tick">tick {tick}</span>}
      </div>
      <ul className="lanes">
        {lanes.map(({ role, name, row }) => {
          const inRange = row ? tick >= row.tickLower && tick < row.tickUpper : null;
          const era = role === "alpha" ? "blush" : "mint";
          return (
            <li key={role} className={`lane${row?.isLeader ? " is-leader" : ""}`}>
              <div className="lane__top">
                <span className={`lane__dot rp-era--${era}`} />
                <span className="lane__name">{name.split(".")[0]}</span>
                <span className="tag tag--lavender">Claude agent</span>
                {row && <span className={`tag ${inRange ? "tag--mint" : "tag--blush"}`}>{inRange ? "in range" : "out of range"}</span>}
                {row?.isLeader && <span className="tag tag--butter">crown</span>}
                <span className="lane__score">{!row ? "not seated" : row.scoreOk ? scorePct(row.score) : "warming"}</span>
              </div>
              <div className="lane__bar">
                {row && <span className={`lane__range rp-era--${era}`} style={{ left: `${at(row.tickLower)}%`, width: `${Math.max(1, at(row.tickUpper) - at(row.tickLower))}%` }} />}
                {q.data && <span className="lane__tick" style={{ left: `${at(tick)}%` }} />}
              </div>
              <div className="lane__meta">
                <span>
                  <Ens name={name} />
                </span>
                {row && (
                  <span>
                    [{row.tickLower}, {row.tickUpper}]
                  </span>
                )}
                {row && <span>{row.agent?.texts?.[STATUS] ?? (row.isLeader ? "crowned" : "seated")}</span>}
              </div>
            </li>
          );
        })}
      </ul>
    </section>
  );
}

const KEYS = [STATUS, SCORE, REIGNS, THESIS, CONTEXT] as const;

function Flash({ v }: { v: string | null }) {
  const [first] = useState(v);
  return (
    <dd key={v ?? ""} className={v !== first ? "wizard__flash" : undefined}>
      {v ?? <span className="muted">–</span>}
    </dd>
  );
}

function Records({ flow }: { flow: WizardFlow }) {
  const nm = agentNames(flow);
  const list = [nm.alpha, nm.beta, names(flow.name).crown];
  const n = flow.timeline.length;
  const q = useQuery({
    queryKey: ["wizard-ens", ...list],
    enabled: !!flow.arena,
    refetchInterval: 5000,
    queryFn: async () => {
      const d = await wizardDeployment();
      return Promise.all(list.map((name) => Promise.all(KEYS.map((k) => ensText(client, d, name, k)))));
    },
  });
  const { refetch } = q;
  useEffect(() => {
    void refetch();
  }, [n, refetch]);

  return (
    <section className="panel wizard__records">
      <h3 className="wizard__h3">Live ENS records</h3>
      <div className="wizard__cards">
        {list.map((name, i) => (
          <div key={name} className="wizard__card">
            <div className="wizard__cardname">
              <Ens name={name} />
            </div>
            <dl className="wizard__kv">
              {KEYS.map((k, j) => (
                <div key={k}>
                  <dt>{k}</dt>
                  {q.data ? <Flash v={q.data[i][j]} /> : <dd className="muted">…</dd>}
                </div>
              ))}
            </dl>
          </div>
        ))}
      </div>
    </section>
  );
}

type Proof = { step: Step; rows: [string, ReactNode][] };

function proofsOf(f: WizardFlow): Proof[] {
  const out: Proof[] = [];
  const tx = (h?: Hash) => (h ? <TxLink hash={h} /> : <span className="muted">–</span>);
  const x = names(f.name);
  const nm = agentNames(f);
  if (f.tokens)
    out.push({
      step: "tokens",
      rows: [
        [f.tokens.symbol, <Addr a={f.tokens.token} />],
        [f.tokens.xSymbol, <Addr a={f.tokens.xToken} />],
        ["Deploy + mint", tx(f.tokens.tx)],
      ],
    });
  if (f.arena)
    out.push({
      step: "arena",
      rows: [
        ["ENS", <Ens name={x.arena} />],
        ["Arena", <Addr a={f.arena.arena} />],
        ["Crown vault", <Addr a={f.arena.crownVault} />],
        ["Create arena", tx(f.arena.tx)],
      ],
    });
  if (f.agents?.alpha || f.agents?.beta)
    out.push({
      step: "agents",
      rows: (["alpha", "beta"] as const).flatMap((r): [string, ReactNode][] => {
        const e = f.agents?.[r];
        if (!e) return [];
        return [
          [`${e.label} · agent #${e.agentId}`, <Ens name={nm[r]} />],
          ["Seat", <Addr a={e.seat} />],
          ...e.ops.map((o): [string, ReactNode] => [o.label, tx(o.tx)]),
        ];
      }),
    });
  if (f.alphaCrown) out.push({ step: "alpha", rows: [[`alpha${f.name} claims the crown · block ${f.alphaCrown.block}`, tx(f.alphaCrown.tx)]] });
  if (f.trend) out.push({ step: "trend", rows: [[`Trend swap · tick ${f.trend.tick}`, tx(f.trend.tx)]] });
  if (f.betaCrown)
    out.push({
      step: "beta",
      rows: [[`beta${f.name} claims the crown · block ${f.betaCrown.block}`, tx(f.betaCrown.tx)], ...(f.syncs ?? []).map((h): [string, ReactNode] => ["Sync scores to ENS", tx(h)])],
    });
  return out;
}

function Proofs({ flow }: { flow: WizardFlow }) {
  const list = proofsOf(flow);
  const [open, setOpen] = useState<Step | "none" | null>(null);
  if (!list.length) return null;
  const last = list[list.length - 1].step;
  return (
    <section className="panel wizard__proofs">
      <h3 className="wizard__h3">Proof so far</h3>
      {list.map((p) => {
        const shown = open === p.step || (open === null && p.step === last);
        return (
          <div key={p.step} className={`wizard__proof${shown ? " is-open" : ""}`}>
            <button className="wizard__proofhead" aria-expanded={shown} onClick={() => setOpen(shown ? "none" : p.step)}>
              <span className="wizard__num">✓</span>
              {LABELS[p.step]}
              <span className="muted small">{p.rows.length} {p.rows.length === 1 ? "item" : "items"}</span>
            </button>
            {shown && (
              <dl className="wizard__rows">
                {p.rows.map(([k, v], i) => (
                  <div key={i}>
                    <dt>{k}</dt>
                    <dd>{v}</dd>
                  </div>
                ))}
              </dl>
            )}
          </div>
        );
      })}
    </section>
  );
}

function Result({ flow }: { flow: WizardFlow }) {
  const nm = agentNames(flow);
  const x = names(flow.name);
  const a = nm.alpha.split(".")[0];
  const b = nm.beta.split(".")[0];
  const head = flow.betaCrown ? `${b} took the crown from ${a}` : flow.alphaCrown ? `${a} holds the crown` : "No crown was claimed";
  const t = flow.timeline;
  const t0 = t[0]?.ts ?? 0;
  const total = t.length ? t[t.length - 1].ts - t0 : 0;
  const [, why] = copy("result", flow.name);

  return (
    <>
      <section className="panel wizard__stage">
        <p className="wizard__kicker">Result</p>
        <h2 className="wizard__title">{head}</h2>
        <p className="wizard__why">{why}</p>
        <p className="wizard__total">
          {t.length} on-chain steps in <strong>{Math.floor(total / 60)}m {total % 60}s</strong>
        </p>
        <div className="wizard__links">
          {[x.arena, nm.alpha, nm.beta, x.crown].map((n) => (
            <a key={n} className="rp-btn rp-btn--outline rp-btn--sm" href={ensUrl(n)} target="_blank" rel="noreferrer">
              {n.split(".")[0] === flow.name ? "Arena" : n.split(".")[0]} on ENS
            </a>
          ))}
          {flow.arena && addrUrl(flow.arena.arena) && (
            <a className="rp-btn rp-btn--outline rp-btn--sm" href={addrUrl(flow.arena.arena)!} target="_blank" rel="noreferrer">
              Arena on Etherscan
            </a>
          )}
        </div>
      </section>
      <section className="panel">
        <h3 className="wizard__h3">Timeline</h3>
        <div className="wizard__tablewrap">
          <table className="wizard__table">
            <thead>
              <tr>
                <th>Step</th>
                <th>What</th>
                <th>Block</th>
                <th>+s</th>
                <th>Tx</th>
              </tr>
            </thead>
            <tbody>
              {t.map((r, i) => (
                <tr key={i}>
                  <td>{LABELS[r.step]}</td>
                  <td>{r.label}</td>
                  <td>{r.block?.toString() ?? "–"}</td>
                  <td>{r.ts - t0}</td>
                  <td>{r.tx ? <TxLink hash={r.tx} /> : "–"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
      <Minds flow={flow} />
      {flow.arena && <Board flow={flow} />}
      {flow.arena && <Records flow={flow} />}
    </>
  );
}

type Chunk = { item: ThreadItem } | { reads: string[] };

const chunks = (items: ThreadItem[]) =>
  items.reduce<Chunk[]>((out, it) => {
    const last = out[out.length - 1];
    if (it.kind !== "tool") return [...out, { item: it }];
    if (last && "reads" in last) return [...out.slice(0, -1), { reads: [...last.reads, it.text] }];
    return [...out, { reads: [it.text] }];
  }, []);

function AgentLane({ t, name }: { t: AgentThread; name: string }) {
  return (
    <div className="thread wizard__thread">
      <div className="thread__head">
        <span className={`lane__dot rp-era--${t.role === "alpha" ? "blush" : "mint"}`} />
        <span className="thread__name">{name}</span>
        <span className="tag tag--lavender">Claude agent</span>
        {t.fallback && <span className="tag tag--blush">fallback</span>}
        {!t.done && <span className="chat__thinking">thinking…</span>}
      </div>
      <div className="thread__body">
        {chunks(t.items).map((c, i) =>
          "reads" in c ? (
            <details key={i} className="wizard__reads">
              <summary>
                read {c.reads.length} {c.reads.length === 1 ? "thing" : "things"}
              </summary>
              {c.reads.map((r, j) => (
                <code key={j} className="thread__line">
                  → {r}
                </code>
              ))}
            </details>
          ) : c.item.kind === "text" ? (
            <p key={i} className="thread__text">
              {c.item.text}
            </p>
          ) : c.item.kind === "tx" ? (
            <p key={i} className="thread__tx">
              ✓ {c.item.text} {c.item.tx && <TxLink hash={c.item.tx} />}
            </p>
          ) : (
            <code key={i} className="thread__line is-bad">
              ✕ {c.item.text}
            </code>
          ),
        )}
        {t.fallback && <p className="small muted">The agent did not finish this step, so the engine did the scripted action for it.</p>}
      </div>
    </div>
  );
}

function Minds({ flow }: { flow: WizardFlow }) {
  const [open, setOpen] = useState<Partial<Record<Step, boolean>>>({});
  const steps = STEPS.filter((s) => flow.threads?.[s]?.length);
  if (!steps.length) return null;
  const nm = agentNames(flow);
  const last = steps[steps.length - 1];
  return (
    <section className="panel wizard__minds">
      <h3 className="wizard__h3">What the agents decided</h3>
      {steps.map((s) => {
        const shown = open[s] ?? s === last;
        const list = flow.threads![s]!;
        return (
          <div key={s} className={`wizard__proof${shown ? " is-open" : ""}`}>
            <button className="wizard__proofhead" aria-expanded={shown} onClick={() => setOpen({ ...open, [s]: !shown })}>
              <span className="wizard__num">{list.every((t) => t.done) ? "✓" : "…"}</span>
              {LABELS[s]}
              <span className="muted small">{list.map((t) => nm[t.role].split(".")[0]).join(" · ")}</span>
            </button>
            {shown && (
              <div className="wizard__threads">
                {list.map((t) => (
                  <AgentLane key={t.role} t={t} name={nm[t.role].split(".")[0]} />
                ))}
              </div>
            )}
          </div>
        );
      })}
    </section>
  );
}
