import {
  agent,
  arenaNamerAbi,
  arenaStatus,
  batch,
  confirm,
  createAdmin,
  dnsDecode,
  enterBatched,
  isDelegated,
  leaderboard,
  mockErc20Abi,
  poke,
  type Wallet,
} from "@colosseo/sdk";
import { useQueryClient } from "@tanstack/react-query";
import { useEffect, useMemo, useRef, useState } from "react";
import { createWalletClient, encodeFunctionData, http, keccak256, parseEther, toBytes, zeroAddress, type Address, type Hash, type Hex } from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { PERSONAS, type Persona } from "../agents/personas";
import { createAgent, type AgentEvent } from "../agents/runtime";
import { makeCallTool, plain, reason, rivalTools } from "../agents/tools";
import { adminUrl, chain, deployment, publicClient as client, rpcUrl, txUrl } from "../lib/env";
import { errText, price, scorePct, short } from "../lib/format";
import { useBoard, useStatus } from "../lib/queries";
import { Empty, Heading, Tag } from "./ui";

const MODELS = [
  ["claude-haiku-5-5", "Haiku 5.5"],
  ["claude-sonnet-5-5", "Sonnet 5.5"],
] as const;

const NOISE = parseEther("60");
const SEAT = parseEther("10");
const MINT = parseEther("1000000");
const d = deployment!;

type Entered = { agentId: string; seat: Address; label: string; name: string; hashes: { label: string; hash: Hash }[] };
type State = { entered: Entered | null; delegated: boolean; busy?: string; error?: string };
type Item = { kind: "text" | "call" | "result" | "error"; id?: string; text: string; bad?: boolean };
type Feed = { round: number; items: Item[]; running: boolean };
type Live = { agent: Awaited<ReturnType<typeof createAgent>>; model: string };

const KEY = (label: string) => `colosseo.rival.${label}`;
const SAVED = (label: string) => `colosseo.rival.${label}.entered`;

function rivalKey(label: string): Hex {
  let k = localStorage.getItem(KEY(label)) as Hex | null;
  if (!k) {
    k = generatePrivateKey();
    localStorage.setItem(KEY(label), k);
  }
  return k;
}

const saved = (label: string) => JSON.parse(localStorage.getItem(SAVED(label)) ?? "null") as Entered | null;
const compact = (x: unknown) => {
  const s = typeof x === "string" ? x : JSON.stringify(x);
  return s.length > 160 ? `${s.slice(0, 160)}…` : s;
};

export function Rivals() {
  const qc = useQueryClient();
  const status = useStatus();
  const board = useBoard();
  const admin = useMemo(() => (adminUrl ? createAdmin(adminUrl, d) : null), []);
  const wallets = useMemo(
    () => Object.fromEntries(PERSONAS.map((p) => [p.label, createWalletClient({ account: privateKeyToAccount(rivalKey(p.label)), chain, transport: http(rpcUrl) }) as Wallet])),
    [],
  );
  const [model, setModel] = useState<string>(MODELS[0][0]);
  const [rivals, setRivals] = useState<Record<string, State>>(() => Object.fromEntries(PERSONAS.map((p) => [p.label, { entered: saved(p.label), delegated: false }])));
  const [feeds, setFeeds] = useState<Record<string, Feed>>({});
  const [round, setRound] = useState(0);
  const [stepping, setStepping] = useState(false);
  const [auto, setAuto] = useState(false);
  const [roundError, setRoundError] = useState<string | null>(null);
  const [entering, setEntering] = useState(false);
  const agents = useRef<Record<string, Live>>({});
  const autoRef = useRef(false);
  const roundRef = useRef(0);
  const rivalsRef = useRef(rivals);
  const modelRef = useRef(model);
  rivalsRef.current = rivals;
  modelRef.current = model;

  const patch = (label: string, p: Partial<State>) => setRivals((all) => ({ ...all, [label]: { ...all[label], ...p } }));
  const feed = (label: string, fn: (f: Feed) => Feed) => setFeeds((all) => ({ ...all, [label]: fn(all[label] ?? { round: 0, items: [], running: false }) }));

  useEffect(() => {
    for (const p of PERSONAS) {
      const w = wallets[p.label];
      void isDelegated(client, d, w.account.address).then((delegated) => patch(p.label, { delegated }));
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
  }, [wallets]);

  if (!admin) return <Empty title="Rivals need the fork">Run the app in dev against the local fork so the admin cheats are available.</Empty>;

  const enterOne = async (p: Persona) => {
    const w = wallets[p.label];
    const me = w.account.address;
    patch(p.label, { busy: "Funding", error: undefined });
    try {
      await admin.setBalance(me, parseEther("100"));
      const hashes: Entered["hashes"] = [];
      const bal = await client.readContract({ address: d.tokens.currency0, abi: mockErc20Abi, functionName: "balanceOf", args: [me] });
      if (bal < SEAT * 2n) {
        patch(p.label, { busy: "7702 delegation + mint" });
        const mint = (to: Address) => ({ to, data: encodeFunctionData({ abi: mockErc20Abi, functionName: "mint", args: [me, MINT] }) });
        const h = await batch(w, d, [mint(d.tokens.currency0), mint(d.tokens.currency1)]);
        await confirm(w, h);
        hashes.push({ label: "7702 delegate + mint ×2", hash: h });
      }
      patch(p.label, { delegated: await isDelegated(client, d, me), busy: "Entering the arena" });
      const taken = await client.readContract({ address: d.namer, abi: arenaNamerAbi, functionName: "labelTaken", args: [keccak256(toBytes(p.label))] });
      const label = taken ? `${p.label}-${Date.now().toString(36).slice(-4)}` : p.label;
      const s = d.poolKey.tickSpacing;
      const tick = (await arenaStatus(client, d)).pool.tick;
      const mid = Math.round(tick / s) * s;
      const r = await enterBatched(w, d, { label, tickLower: mid - p.half, tickUpper: mid + p.half, amount0Max: SEAT, amount1Max: SEAT, context: p.context });
      const names = ["Register ERC-8004 agent", "Approve ×2 + openAgentSeat (3 calls)", "Set agent-context"];
      r.hashes.forEach((hash, i) => hashes.push({ label: names[i] ?? "Batch", hash }));
      const e: Entered = { agentId: r.agentId.toString(), seat: r.seat, label, name: dnsDecode(r.name as Hex), hashes };
      localStorage.setItem(SAVED(p.label), JSON.stringify(e));
      patch(p.label, { entered: e, busy: undefined });
    } catch (err) {
      const t = reason(err);
      patch(p.label, { busy: undefined, error: /SeatsFull/.test(t) ? `Arena full (${d.params.maxSeats} seats) and no seat is old enough to evict. Step a few rounds, then enter again. ${t}` : t });
    } finally {
      qc.invalidateQueries();
    }
  };

  const enterAll = async () => {
    setEntering(true);
    for (const p of PERSONAS) if (!rivals[p.label].entered) await enterOne(p);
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
      } else if (e.type === "tool.call") items.push({ kind: "call", text: `${e.payload.tool} ${compact(e.payload.arguments ?? {})}` });
      else if (e.type === "tool.result") {
        const res = e.payload.result;
        items.push({ kind: "result", text: compact(res), bad: e.payload.status === "error" || e.payload.status === "failed" || /"ok":false/.test(compact(res)) });
      } else if (e.type === "run.failed") items.push({ kind: "error", text: compact(e.payload.error ?? e.payload) });
      else return f;
      return { ...f, items };
    });
  };

  const live = async (p: Persona, e: Entered) => {
    const model = modelRef.current;
    const cur = agents.current[p.label];
    if (cur?.model === model) return cur.agent;
    cur?.agent.dispose();
    const a = await createAgent({
      model,
      instructions: p.instructions,
      tools: rivalTools(),
      callTool: makeCallTool({
        wallet: wallets[p.label],
        client,
        d,
        seat: e.seat,
        agentId: BigInt(e.agentId),
        label: e.label,
        onTx: () => qc.invalidateQueries(),
      }),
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
    const seated = PERSONAS.flatMap((p) => (all[p.label].entered ? [[p, all[p.label].entered!] as const] : []));
    await (n % 3 === 0 ? admin.windows(1, NOISE) : admin.noise(5, NOISE));
    const rows = await leaderboard(client, d);
    const aw = admin.wallet as unknown as Wallet;
    for (const r of rows) await confirm(aw, await poke(aw, d, r.seat));
    qc.invalidateQueries();
    const leader = rows.find((r) => r.isLeader);
    const summary = JSON.stringify(
      plain({
        tick: (await arenaStatus(client, d)).pool.tick,
        leader: leader ? (leader.name ?? leader.seat) : null,
        seats: rows.map((r) => ({ name: r.name?.split(".")[0] ?? short(r.seat), range: [r.tickLower, r.tickUpper], score: r.scoreOk ? scorePct(r.score) : "warming", leader: r.isLeader })),
      }),
    );
    await Promise.all(
      seated.map(async ([p, e]) => {
        feed(p.label, () => ({ round: n, items: [], running: true }));
        try {
          const a = await live(p, e);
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
    while (autoRef.current) await guarded();
  };

  const anySeated = PERSONAS.some((p) => rivals[p.label].entered);
  const allSeated = PERSONAS.every((p) => rivals[p.label].entered);
  const leader = board.data?.find((r) => r.isLeader) ?? null;
  const vacant = !status.data || status.data.leaderSeat === zeroAddress;

  return (
    <div className="page">
      <Heading
        kicker="Three Claude agents, three burner wallets"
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
          <span className="chip">Crown {vacant ? "vacant" : (leader?.name?.split(".")[0] ?? short(status.data?.leaderSeat))}</span>
          {status.data && <span className="chip">Tick {status.data.pool.tick} · {price(status.data.pool.tick)}</span>}
          {(board.data ?? []).map((r) => (
            <span key={r.seat} className="chip">
              #{r.rank} {r.name?.split(".")[0] ?? short(r.seat)} {r.scoreOk ? scorePct(r.score) : "warming"}
            </span>
          ))}
        </div>
        <p className="muted small">Each round: swap noise (+600s; every third round a full window and price align), poke every seat, then all seated rivals think and act in parallel.</p>
        {roundError && <p className="error small">{roundError}</p>}
      </section>

      <div className="vaults">
        {PERSONAS.map((p) => (
          <RivalCard key={p.label} p={p} address={wallets[p.label].account.address} s={rivals[p.label]} f={feeds[p.label]} />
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

function RivalCard({ p, address, s, f }: { p: Persona; address: Address; s: State; f?: Feed }) {
  const e = s.entered;
  return (
    <article className={`rp-era rp-era--${p.era} vault`}>
      <div className="vault__top">
        <div className="rp-era__month">{e ? `Agent #${e.agentId}` : "Not seated"}</div>
        <div className="rp-era__title">{e?.label ?? p.label}</div>
        <div className="vault__note">{p.context}</div>
      </div>
      <div className="row">
        {s.delegated && <Tag era="mint">7702 ✓</Tag>}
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
        {e?.hashes.map((h) => (
          <TxRow key={h.hash} label={h.label} hash={h.hash} />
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

function TxRow({ label, hash }: { label: string; hash: Hash }) {
  return (
    <>
      <dt>Tx</dt>
      <dd>
        <TxLink hash={hash} /> <span className="muted">{label}</span>
      </dd>
    </>
  );
}
