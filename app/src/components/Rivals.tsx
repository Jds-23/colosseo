import { THESIS, agent, agentRecord, arenaNamerAbi, arenaStatus, dnsDecode, enterBatched, leaderboard, mintCalls, mockErc20Abi, type Call, type LeaderboardRow, type Mandate } from "@colosseo/sdk";
import { useQueryClient } from "@tanstack/react-query";
import { useEffect, useMemo, useRef, useState } from "react";
import { keccak256, parseEther, toBytes, zeroAddress, type Address, type Hash, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { PERSONAS, instructions, type Persona } from "../agents/personas";
import { createAgent, type AgentEvent } from "../agents/runtime";
import { makeCallTool, plain, reason, rivalTools, strategyCalls, type Entry, type Me, type ToolCtx } from "../agents/tools";
import { cheats, createSmartAccountClient, storedKey, type SmartAccountClient } from "../lib/aa";
import { deployment, publicClient as client, txUrl } from "../lib/env";
import { errText, price, scorePct, short } from "../lib/format";
import { history, marketRound, regimeFor, type MarketOp } from "../lib/market";
import { useBoard, useStatus } from "../lib/queries";
import { executeUserOp } from "../lib/userOp";
import { Heading, Tag } from "./ui";

const MODELS = [
  ["claude-haiku-5-5", "Haiku 5.5"],
  ["claude-sonnet-5-5", "Sonnet 5.5"],
] as const;

const SEAT = parseEther("10");
const MINT = parseEther("1000000");
const d = deployment!;

type Op = { label: string; calls: number; userOp: Hash; tx: Hash };
type Entered = { agentId: string; seat: Address; label: string; name: string; ops: Op[] };
type State = { entered: Entered | null; delegated: boolean; eth: bigint | null; busy?: string; error?: string };
type Item = { kind: "text" | "call" | "result" | "error" | "exec"; id?: string; text: string; bad?: boolean };
type Feed = { round: number; items: Item[]; running: boolean };
type Live = { agent: Awaited<ReturnType<typeof createAgent>>; model: string };

const ENTRY = `You have no seat yet. Read the arena first (arena_status, market_history, scout_rivals). Then choose your range, write a one or two sentence public thesis, pick a mandate you are willing to be bound to, and call enter_arena once. Finish with one sentence on why.`;

const KEY = (label: string) => `colosseo.rival.${label}`;
const SAVED = (label: string) => `colosseo.rival.${label}.entered`;

const saved = (label: string) => {
  const e = JSON.parse(localStorage.getItem(SAVED(label)) ?? "null") as Entered | null;
  return e?.ops ? e : null;
};
const compact = (x: unknown, n = 160) => {
  const s = typeof x === "string" ? x : JSON.stringify(x);
  return s.length > n ? `${s.slice(0, n)}…` : s;
};
const callText = (name: string, input: unknown) => `${name}(${Object.values((input ?? {}) as object).map(String).join(", ")})`;
const failed = (r: any) => r?.ok === false && "error" in r;
const resultText = (r: any) => (failed(r) ? `error: ${r.error}` : r?.ok === true && r.tx ? `ok tx ${short(r.tx)}` : `ok ${compact(r, 80)}`);

export function Rivals() {
  const qc = useQueryClient();
  const status = useStatus();
  const board = useBoard();
  const addresses = useMemo(() => Object.fromEntries(PERSONAS.map((p) => [p.label, privateKeyToAccount(storedKey(KEY(p.label))).address])), []);
  const accounts = useRef<Record<string, Promise<SmartAccountClient>>>({});
  const accountOf = (label: string) => (accounts.current[label] ??= createSmartAccountClient(storedKey(KEY(label))));
  const [model, setModel] = useState<string>(MODELS[0][0]);
  const [rivals, setRivals] = useState<Record<string, State>>(() => Object.fromEntries(PERSONAS.map((p) => [p.label, { entered: saved(p.label), delegated: false, eth: null }])));
  const [market, setMarket] = useState<MarketOp[]>([]);
  const [feeds, setFeeds] = useState<Record<string, Feed>>({});
  const [round, setRound] = useState(0);
  const [stepping, setStepping] = useState(false);
  const [auto, setAuto] = useState(false);
  const [roundError, setRoundError] = useState<string | null>(null);
  const [entering, setEntering] = useState(false);
  const agents = useRef<Record<string, Live>>({});
  const ctxs = useRef<Record<string, ToolCtx>>({});
  const pending = useRef<Record<string, Promise<Me> | undefined>>({});
  const [regime, setRegime] = useState<string | null>(null);
  const autoRef = useRef(false);
  const roundRef = useRef(0);
  const rivalsRef = useRef(rivals);
  const modelRef = useRef(model);
  rivalsRef.current = rivals;
  modelRef.current = model;

  const patch = (label: string, p: Partial<State>) => setRivals((all) => ({ ...all, [label]: { ...all[label], ...p } }));
  const feed = (label: string, fn: (f: Feed) => Feed) => setFeeds((all) => ({ ...all, [label]: fn(all[label] ?? { round: 0, items: [], running: false }) }));

  const badges = async (label: string) => {
    const a = addresses[label];
    const [code, eth] = await Promise.all([client.getCode({ address: a }), client.getBalance({ address: a })]);
    patch(label, { delegated: !!code?.toLowerCase().startsWith("0xef0100"), eth });
  };

  useEffect(() => {
    for (const p of PERSONAS) {
      void badges(p.label);
      const e = saved(p.label);
      if (e)
        void agent(client, d, BigInt(e.agentId)).then((a) => {
          if (a.seat?.toLowerCase() === e.seat.toLowerCase()) return;
          localStorage.removeItem(SAVED(p.label));
          patch(p.label, { entered: null, error: "Seat no longer in the arena (evicted or closed). Enter again." });
        });
    }
    return () => {
      autoRef.current = false;
      for (const l of Object.values(agents.current)) l.agent.dispose();
      agents.current = {};
    };
  }, []);

  const enter = async (p: Persona, x: Entry): Promise<Me> => {
    const me = addresses[p.label];
    patch(p.label, { busy: "Creating Kernel account", error: undefined });
    try {
      const account = await accountOf(p.label);
      const ops: Op[] = [];
      const op = async (label: string, calls: Call[]) => {
        patch(p.label, { busy: `${label} (1 userOp · ${calls.length} calls)` });
        const { receipt, userOpHash } = await executeUserOp(account, calls);
        ops.push({ label, calls: calls.length, userOp: userOpHash, tx: receipt.transactionHash });
        return receipt;
      };
      const bal = await client.readContract({ address: d.tokens.currency0, abi: mockErc20Abi, functionName: "balanceOf", args: [me] });
      if (bal < SEAT * 2n) await op("7702 delegate + mint ×2", mintCalls(d, me, MINT));
      await badges(p.label);
      patch(p.label, { busy: "Entering the arena" });
      const taken = await client.readContract({ address: d.namer, abi: arenaNamerAbi, functionName: "labelTaken", args: [keccak256(toBytes(p.label))] });
      const label = taken ? `${p.label}-${Date.now().toString(36).slice(-4)}` : p.label;
      const names = ["Register ERC-8004 agent", "Approve ×2 + openAgentSeat"];
      const before = ops.length;
      const r = await enterBatched((calls) => op(names[ops.length - before] ?? "Batch", calls), client, d, me, {
        label,
        tickLower: x.tickLower,
        tickUpper: x.tickUpper,
        amount0Max: SEAT,
        amount1Max: SEAT,
      });
      const e: Entered = { agentId: r.agentId.toString(), seat: r.seat, label, name: dnsDecode(r.name as Hex), ops };
      const seated = { seat: r.seat, agentId: r.agentId, label };
      ctxs.current[p.label].me = seated;
      localStorage.setItem(SAVED(p.label), JSON.stringify(e));
      patch(p.label, { entered: e });
      const { resolver } = await agentRecord(client, d, r.agentId);
      await op("Context + thesis + mandate", strategyCalls(d, resolver, r.name as Hex, r.agentId, { context: p.context, thesis: x.thesis, mandate: x.mandate }));
      localStorage.setItem(SAVED(p.label), JSON.stringify(e));
      patch(p.label, { entered: { ...e }, busy: undefined });
      await badges(p.label);
      return seated;
    } catch (err) {
      const t = reason(err);
      const msg = /SeatsFull/.test(t) ? `Arena full (${d.params.maxSeats} seats) and no seat is old enough to evict. Step a few rounds, then enter again. ${t}` : t;
      patch(p.label, { busy: undefined, error: msg });
      throw new Error(msg);
    } finally {
      qc.invalidateQueries();
    }
  };

  const enterAll = async () => {
    setEntering(true);
    for (const p of PERSONAS) {
      if (rivalsRef.current[p.label].entered) continue;
      feed(p.label, () => ({ round: 0, items: [], running: true }));
      try {
        await (await live(p)).ask(ENTRY);
        await pending.current[p.label];
      } catch (err) {
        feed(p.label, (f) => ({ ...f, items: [...f.items, { kind: "error", text: errText(err) }] }));
      } finally {
        feed(p.label, (f) => ({ ...f, running: false }));
      }
    }
    setEntering(false);
  };

  const onEvent = (label: string) => (e: AgentEvent) => {
    const id = e.payload.item_id as string | undefined;
    feed(label, (f) => {
      const items = [...f.items];
      const at = id ? items.findIndex((x) => x.kind === "text" && x.id === id) : -1;
      if (e.type === "assistant.delta") {
        if (at >= 0) items[at] = { ...items[at], text: items[at].text + String(e.payload.text ?? "") };
        else items.push({ kind: "text", id, text: String(e.payload.text ?? "") });
      } else if (e.type === "assistant.message") {
        const text = String(e.payload.text ?? "");
        if (at >= 0) items[at] = { ...items[at], text: text || items[at].text };
        else if (text) items.push({ kind: "text", id, text });
      } else if (e.type === "tool.call") {
        if (e.payload.tool !== "exec") return f;
        items.push({ kind: "exec", text: String((e.payload.arguments as { code?: string } | undefined)?.code ?? "") });
      } else if (e.type === "tool.result") {
        if (e.payload.status !== "error" && e.payload.status !== "failed") return f;
        items.push({ kind: "error", text: compact(e.payload.result) });
      } else if (e.type === "run.failed") items.push({ kind: "error", text: compact(e.payload.error ?? e.payload) });
      else return f;
      return { ...f, items };
    });
  };

  const logged = (label: string, call: (name: string, input: any) => Promise<unknown>) => async (name: string, input: any) => {
    feed(label, (f) => ({ ...f, items: [...f.items, { kind: "call", text: callText(name, input) }] }));
    const r: any = await call(name, input);
    feed(label, (f) => ({ ...f, items: [...f.items, { kind: "result", text: resultText(r), bad: failed(r) }] }));
    return r;
  };

  const ctxOf = async (p: Persona) => {
    if (ctxs.current[p.label]) return ctxs.current[p.label];
    const e = rivalsRef.current[p.label].entered;
    return (ctxs.current[p.label] = {
      account: await accountOf(p.label),
      client,
      d,
      me: e ? { seat: e.seat, agentId: BigInt(e.agentId), label: e.label } : null,
      enter: (x) => (pending.current[p.label] = enter(p, x)),
      onTx: () => qc.invalidateQueries(),
    });
  };

  const live = async (p: Persona) => {
    const model = modelRef.current;
    const cur = agents.current[p.label];
    if (cur?.model === model) return cur.agent;
    cur?.agent.dispose();
    const a = await createAgent({
      model,
      instructions: instructions(p, d),
      tools: rivalTools(),
      callTool: logged(p.label, makeCallTool(await ctxOf(p))),
      onEvent: onEvent(p.label),
    });
    agents.current[p.label] = { agent: a, model };
    return a;
  };

  const step = async () => {
    const n = roundRef.current + 1;
    roundRef.current = n;
    setRound(n);
    setRoundError(null);
    const all = rivalsRef.current;
    const seated = PERSONAS.filter((p) => all[p.label].entered);
    setMarket([]);
    const regime = regimeFor(n);
    setRegime(regime.name);
    const m = await marketRound({ rounds: cheats ? 3 : 1, align: n % 3 === 0, seats: (await leaderboard(client, d)).map((r) => r.seat), regime, round: n });
    setMarket(m.ops);
    const rows = await leaderboard(client, d);
    qc.invalidateQueries();
    const leader = rows.find((r) => r.isLeader);
    const nameOf = (seat: Address) => rows.find((r) => r.seat === seat)?.name?.split(".")[0] ?? short(seat);
    const last = history.at(-1);
    const summary = JSON.stringify(
      plain({
        tick: (await arenaStatus(client, d)).pool.tick,
        leader: leader ? (leader.name ?? leader.seat) : null,
        lastMarketRound: last && {
          tickStart: last.tickStart,
          tickEnd: last.tickEnd,
          volume: last.volume,
          seats: last.seats.map((s) => ({ name: nameOf(s.seat), inRange: s.inRange, edgeBps: s.edgeBps, lvrBps: s.lvrBps })),
        },
        seats: rows.map((r) => ({ name: r.name?.split(".")[0] ?? short(r.seat), range: [r.tickLower, r.tickUpper], score: r.scoreOk ? scorePct(r.score) : "warming", leader: r.isLeader })),
      }),
    );
    await Promise.all(
      seated.map(async (p) => {
        feed(p.label, () => ({ round: n, items: [], running: true }));
        try {
          const a = await live(p);
          await a.ask(`Round ${n}. Arena summary: ${summary}. Decide and act.`);
        } catch (err) {
          feed(p.label, (f) => ({ ...f, items: [...f.items, { kind: "error", text: errText(err) }] }));
        } finally {
          feed(p.label, (f) => ({ ...f, running: false }));
        }
      }),
    );
    qc.invalidateQueries();
  };

  const guarded = async () => {
    setStepping(true);
    try {
      await step();
    } catch (e) {
      setRoundError(errText(e));
      autoRef.current = false;
      setAuto(false);
    } finally {
      setStepping(false);
    }
  };

  const toggleAuto = async () => {
    if (autoRef.current) {
      autoRef.current = false;
      setAuto(false);
      return;
    }
    autoRef.current = true;
    setAuto(true);
    while (autoRef.current) {
      await guarded();
      if (!cheats) for (let i = 0; i < 20 && autoRef.current; i++) await new Promise((r) => setTimeout(r, 1000));
    }
  };

  const anySeated = PERSONAS.some((p) => rivals[p.label].entered);
  const allSeated = PERSONAS.every((p) => rivals[p.label].entered);
  const leader = board.data?.find((r) => r.isLeader) ?? null;
  const vacant = !status.data || status.data.leaderSeat === zeroAddress;

  return (
    <div className="page">
      <Heading
        kicker="Three Claude agents, three sponsored 7702 Kernel accounts"
        right={
          <div className="row">
            <label className="field">
              <span className="field__label">Model</span>
              <span className="field__row">
                <select value={model} onChange={(e) => setModel(e.target.value)} disabled={stepping}>
                  {MODELS.map(([v, l]) => (
                    <option key={v} value={v}>
                      {l}
                    </option>
                  ))}
                </select>
              </span>
            </label>
            <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={entering || allSeated} onClick={enterAll}>
              {entering ? "Entering…" : allSeated ? "Rivals seated" : "Enter rivals"}
            </button>
          </div>
        }
      >
        Rivals
      </Heading>

      <section className="panel panel--wide">
        <div className="panel__head">
          <h3>Round {round}</h3>
          <div className="row">
            <button className="rp-btn rp-btn--outline rp-btn--sm" disabled={!anySeated || stepping || auto} onClick={guarded}>
              {stepping && !auto ? "Running…" : "Step round"}
            </button>
            <button className={`rp-btn rp-btn--sm ${auto ? "rp-btn--primary" : "rp-btn--outline"}`} disabled={!anySeated} onClick={toggleAuto}>
              {auto ? "Stop auto" : "Auto"}
            </button>
          </div>
        </div>
        <div className="chips">
          {regime && <span className="chip">Regime {regime} (hidden from agents)</span>}
          <span className="chip">Crown {vacant ? "vacant" : (leader?.name?.split(".")[0] ?? short(status.data?.leaderSeat))}</span>
          {status.data && <span className="chip">Tick {status.data.pool.tick} · {price(status.data.pool.tick)}</span>}
          {(board.data ?? []).map((r) => (
            <span key={r.seat} className="chip">
              #{r.rank} {r.name?.split(".")[0] ?? short(r.seat)} {r.scoreOk ? scorePct(r.score) : "warming"}
            </span>
          ))}
        </div>
        <p className="muted small">
          Each round the market account sends sponsored userOps shaped by a hidden regime that changes every few rounds{cheats ? " (fork clock skips one score slot)" : ""}, then
          pokes every seat. Then all seated rivals read the market, scout each other via ENS and act in parallel, each write a sponsored userOp from its own Kernel account.
        </p>
        {market.length > 0 && (
          <dl className="kv kv--card">
            {market.map((o) => (
              <OpRow key={o.userOpHash} op={{ label: `Market: ${o.label}`, calls: o.calls, userOp: o.userOpHash, tx: o.txHash }} />
            ))}
          </dl>
        )}
        {roundError && <p className="error small">{roundError}</p>}
      </section>

      <div className="vaults">
        {PERSONAS.map((p) => (
          <RivalCard
            key={p.label}
            p={p}
            address={addresses[p.label]}
            s={rivals[p.label]}
            f={feeds[p.label]}
            row={board.data?.find((r) => r.seat.toLowerCase() === rivals[p.label].entered?.seat.toLowerCase())}
          />
        ))}
      </div>
    </div>
  );
}

function TxLink({ hash }: { hash: Hash }) {
  const url = txUrl(hash);
  return url ? (
    <a href={url} target="_blank" rel="noreferrer">
      {short(hash)}
    </a>
  ) : (
    <code>{short(hash)}</code>
  );
}

const mandateText = (m: Mandate) =>
  Object.entries(m)
    .filter(([, v]) => Number(v) !== 0)
    .map(([k, v]) => `${k} ${v}`)
    .join(" · ") || "no limits";

function RivalCard({ p, address, s, f, row }: { p: Persona; address: Address; s: State; f?: Feed; row?: LeaderboardRow }) {
  const e = s.entered;
  const thesis = row?.agent?.texts[THESIS];
  const mandate = row?.agent?.mandate;
  const activeAt = Number(row?.agent?.mandatePin?.activeAt ?? 0);
  return (
    <article className={`rp-era rp-era--${p.era} vault`}>
      <div className="vault__top">
        <div className="rp-era__month">{e ? `Agent #${e.agentId}` : "Not seated"}</div>
        <div className="rp-era__title">{e?.label ?? p.label}</div>
        <div className="vault__note">{p.context}</div>
      </div>
      <div className="row">
        {s.delegated && <Tag era="mint">7702 Kernel ✓</Tag>}
        {s.delegated && s.eth === 0n && <Tag era="butter">sponsored ✓ (0 ETH)</Tag>}
        {s.busy && <span className="small">{s.busy}…</span>}
      </div>
      <dl className="kv kv--card">
        <dt>Wallet</dt>
        <dd>
          <code>{short(address)}</code>
        </dd>
        <dt>ENS</dt>
        <dd>{e?.name ?? "–"}</dd>
        <dt>Seat</dt>
        <dd>{e ? <code>{short(e.seat)}</code> : "–"}</dd>
        {row && (
          <>
            <dt>Range</dt>
            <dd>
              [{row.tickLower}, {row.tickUpper}]
            </dd>
          </>
        )}
        {thesis && (
          <>
            <dt>Thesis</dt>
            <dd>{thesis}</dd>
          </>
        )}
        {mandate && (
          <>
            <dt>Mandate</dt>
            <dd>
              {mandateText(mandate)}
              {activeAt > 0 && <span className="muted"> · active at {new Date(activeAt * 1000).toLocaleTimeString()}</span>}
            </dd>
          </>
        )}
        {e?.ops.map((o) => (
          <OpRow key={o.userOp} op={o} />
        ))}
      </dl>
      {s.error && <p className="error small">{s.error}</p>}
      {f && (
        <div className="feed">
          <div className="form__title">
            Round {f.round}
            {f.running ? " · thinking" : ""}
          </div>
          {f.items.map((it, i) =>
            it.kind === "text" ? (
              <p key={i} className="feed__text">
                {it.text}
              </p>
            ) : it.kind === "exec" ? (
              <details key={i}>
                <summary className="small muted">exec</summary>
                <code className="feed__tool">{it.text}</code>
              </details>
            ) : (
              <code key={i} className={`feed__tool feed__tool--${it.kind}${it.bad || it.kind === "error" ? " is-bad" : ""}`}>
                {it.kind === "call" ? "→ " : it.kind === "result" ? "← " : "✕ "}
                {it.text}
              </code>
            ),
          )}
        </div>
      )}
    </article>
  );
}

function OpRow({ op }: { op: Op }) {
  return (
    <>
      <dt>{op.label}</dt>
      <dd>
        <span className="muted">1 userOp · {op.calls} calls</span> <code title={op.userOp}>{short(op.userOp)}</code> → <TxLink hash={op.tx} />
      </dd>
    </>
  );
}
