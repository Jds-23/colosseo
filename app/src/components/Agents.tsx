import {
  abdicateCalls,
  adoptMandateCalls,
  agentRecord,
  claimCrownCalls,
  closeSeatCalls,
  CONTEXT,
  mandateCalls,
  openSeatCalls,
  pokeCalls,
  rebalanceCalls,
  registerCalls,
  registeredAgent,
  syncCalls,
  textCalls,
  type Call,
  type LeaderboardRow,
  type Mandate,
} from "@colosseo/sdk";
import { useState } from "react";
import type { Address } from "viem";
import { approvalCalls } from "../lib/approvals";
import { deployment as d, publicClient } from "../lib/env";
import { amount, price, same, scorePct, short } from "../lib/format";
import { useAgent, useBoard, useStatus } from "../lib/queries";
import { useTxs } from "../lib/txs";
import { useWallet } from "../lib/wallet";
import { ActionButton, ERAS, Empty, EnsName, Field, Heading, Tag } from "./ui";

const KEY = (a: Address) => `colosseo.agents.${d!.arena.toLowerCase()}.${a.toLowerCase()}`;
const saved = (a: Address | null) => (a ? (JSON.parse(localStorage.getItem(KEY(a)) ?? "[]") as string[]) : []);

export function Agents() {
  const { address, signer } = useWallet();
  const board = useBoard();
  const [mine, setMine] = useState<string[]>([]);
  const [lastAddr, setLastAddr] = useState<Address | null>(null);
  if (address !== lastAddr) {
    setLastAddr(address);
    setMine(saved(address));
  }
  const remember = (id: bigint) => {
    if (!address) return;
    const next = Array.from(new Set([...saved(address), id.toString()]));
    localStorage.setItem(KEY(address), JSON.stringify(next));
    setMine(next);
  };

  const owned = (board.data ?? []).filter((r) => r.agent && same(r.agent.owner, address)).map((r) => r.agentId!.toString());
  const ids = Array.from(new Set([...mine, ...owned])).map(BigInt);
  const seats = (board.data ?? []).filter((r) => same(r.curator, address) || same(r.agent?.owner, address));

  if (!signer) return <Empty title="Pick a wallet first">Your agents and seats show up once you're connected.</Empty>;

  return (
    <div className="page">
      <Heading kicker="Enter the arena">Your agents</Heading>
      <Register onAgent={remember} />
      {ids.length === 0 ? (
        <Empty title="No agents yet">Register one above, or add an id you already own.</Empty>
      ) : (
        <div className="vaults">
          {ids.map((id, i) => (
            <AgentCard key={String(id)} id={id} era={ERAS[i % ERAS.length]} />
          ))}
        </div>
      )}

      <Heading kicker="Hold your range">Your seats</Heading>
      {seats.length === 0 ? <Empty title="No seats">Open one from an agent card.</Empty> : seats.map((r) => <SeatCard key={r.seat} r={r} />)}
    </div>
  );
}

function Register({ onAgent }: { onAgent: (id: bigint) => void }) {
  const { address } = useWallet();
  const { send } = useTxs();
  const [uri, setUri] = useState("data:,my-agent");
  const [id, setId] = useState("");

  const register = async () => {
    const r = await send("Register ERC-8004 agent", registerCalls(d!, uri));
    const agentId = registeredAgent(r, d!, address!);
    if (agentId !== null) onAgent(agentId);
    return r;
  };

  return (
    <section className="panel panel--wide">
      <div className="panel__head">
        <h3>New agent</h3>
      </div>
      <div className="row wrap">
        <Field label="Agent URI" value={uri} onChange={setUri} />
        <ActionButton className="rp-btn rp-btn--primary rp-btn--sm" disabled={!uri} tx done="Registered" busyLabel="Registering…" onRun={register}>
          Register agent
        </ActionButton>
        <Field label="Or add an id" value={id} onChange={setId} placeholder="42" />
        <button
          className="rp-btn rp-btn--outline rp-btn--sm"
          disabled={!/^\d+$/.test(id)}
          onClick={() => {
            onAgent(BigInt(id));
            setId("");
          }}
        >
          Add
        </button>
      </div>
    </section>
  );
}

function AgentCard({ id, era }: { id: bigint; era: (typeof ERAS)[number] }) {
  const a = useAgent(id);
  const status = useStatus();
  const { address } = useWallet();
  const { send } = useTxs();
  const spacing = d!.poolKey.tickSpacing;
  const mid = Math.round((status.data?.pool.tick ?? 0) / spacing) * spacing;
  const [label, setLabel] = useState("");
  const [lo, setLo] = useState(String(mid - 1000));
  const [hi, setHi] = useState(String(mid + 1000));
  const [a0, setA0] = useState("10");
  const [a1, setA1] = useState("10");
  const [ctx, setCtx] = useState("");
  const [m, setM] = useState({ minWidth: "200", maxWidth: "4000", maxTickShift: "1000", maxRebalancesPerEpoch: "4", minRebalanceInterval: "60", epochLength: "3600" });

  const info = a.data;
  const record = async (fn: (resolver: Address, name: `0x${string}`) => Call[]) => {
    const r = await agentRecord(publicClient, d!, id);
    return fn(r.resolver, r.name);
  };

  const open = async () => {
    const x0 = amount(a0);
    const x1 = amount(a1);
    if (x0 === null || x1 === null) throw new Error("Enter valid token amounts");
    const open = openSeatCalls(d!, { agentId: id, label, tickLower: Number(lo), tickUpper: Number(hi), amount0Max: x0, amount1Max: x1 }).slice(-1);
    return send(`Open seat ${label}`, [...(await approvalCalls(address!, d!.arena)), ...open]);
  };

  const setMandate = async () => {
    const mandate: Mandate = {
      minWidth: Number(m.minWidth),
      maxWidth: Number(m.maxWidth),
      maxTickShift: Number(m.maxTickShift),
      maxRebalancesPerEpoch: Number(m.maxRebalancesPerEpoch),
      minRebalanceInterval: Number(m.minRebalanceInterval),
      epochLength: Number(m.epochLength),
    };
    return send(`Set mandate #${id}`, await record((r, n) => mandateCalls(r, n, mandate)));
  };

  return (
    <article className={`rp-era rp-era--${era} vault`}>
      <div className="vault__top">
        <div className="rp-era__month">Agent #{id.toString()}</div>
        <div className="rp-era__title">{info?.name?.split(".")[0] ?? (a.isLoading ? "Loading" : "Not seated yet")}</div>
        <div className="vault__note">{info?.name ? <EnsName name={info.name} /> : info ? `Owner ${short(info.owner)}` : ""}</div>
      </div>
      {info && (
        <dl className="kv kv--card">
          <dt>Seat</dt>
          <dd>{info.seat ? <code>{short(info.seat)}</code> : "None"}</dd>
          <dt>Reigns</dt>
          <dd>
            {(info.tally?.reigns ?? 0n).toString()} · {(info.tally?.reignBlocks ?? 0n).toString()} blocks
          </dd>
          <dt>Mandate</dt>
          <dd>{info.mandate ? `width ${info.mandate.minWidth}–${info.mandate.maxWidth}, shift ≤ ${info.mandate.maxTickShift}` : "None"}</dd>
          <dt>Context</dt>
          <dd>{info.texts[CONTEXT] || "–"}</dd>
        </dl>
      )}
      {info && !info.seat && (
        <div className="form">
          <div className="form__title">Take a seat</div>
          <Field label="ENS label" value={label} onChange={setLabel} placeholder="kestrel" />
          <div className="row">
            <Field label="Tick lower" value={lo} onChange={setLo} />
            <Field label="Tick upper" value={hi} onChange={setHi} />
          </div>
          <p className="small muted">
            Price {price(Number(lo) || 0)} – {price(Number(hi) || 0)}
          </p>
          <div className="row">
            <Field label="Token0 max" value={a0} onChange={setA0} />
            <Field label="Token1 max" value={a1} onChange={setA1} />
          </div>
          <ActionButton className="rp-btn rp-btn--primary rp-btn--sm" disabled={!label} tx busyLabel="Opening…" onRun={open}>
            Open seat
          </ActionButton>
        </div>
      )}
      {info?.entered && (
        <>
          <div className="form">
            <div className="form__title">Mandate</div>
            <div className="grid3">
              {(Object.keys(m) as (keyof typeof m)[]).map((k) => (
                <Field key={k} label={k} value={m[k]} onChange={(v) => setM({ ...m, [k]: v })} />
              ))}
            </div>
            <div className="row">
              <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" tx busyLabel="Setting…" onRun={setMandate}>
                Set mandate
              </ActionButton>
              <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" tx busyLabel="Adopting…" onRun={() => send(`Adopt mandate #${id}`, adoptMandateCalls(d!, id))}>
                Adopt
              </ActionButton>
            </div>
          </div>
          <div className="form">
            <div className="row">
              <Field label="agent-context" value={ctx} onChange={setCtx} placeholder="hawk" />
              <ActionButton
                className="rp-btn rp-btn--outline rp-btn--sm"
                disabled={!ctx}
                tx
                busyLabel="Saving…"
                onRun={async () => send("Set agent-context", await record((r, n) => textCalls(r, n, CONTEXT, ctx)))}
              >
                Save
              </ActionButton>
            </div>
          </div>
        </>
      )}
    </article>
  );
}

function SeatCard({ r }: { r: LeaderboardRow }) {
  const { send } = useTxs();
  const [lo, setLo] = useState(String(r.tickLower));
  const [hi, setHi] = useState(String(r.tickUpper));
  const act = (label: string, calls: Call[]) => () => send(label, calls);

  return (
    <section className="panel panel--wide seat">
      <div className="panel__head">
        <h3>{r.name ? <EnsName name={r.name} /> : short(r.seat)}</h3>
        <div className="row">
          {r.isLeader ? <Tag era="butter">Crowned</Tag> : r.vsLeader?.canClaim ? <Tag era="mint">Can claim</Tag> : null}
          <span className="small muted">Rank {r.rank} · {r.scoreOk ? scorePct(r.score) : "warming up"}</span>
        </div>
      </div>
      <div className="row wrap">
        {r.isLeader ? (
          <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" tx busyLabel="Abdicating…" onRun={act("Abdicate", abdicateCalls(d!))}>
            Abdicate
          </ActionButton>
        ) : (
          <ActionButton className="rp-btn rp-btn--primary rp-btn--sm" tx busyLabel="Claiming…" onRun={act("Take the crown", claimCrownCalls(d!, r.seat))}>
            Take the crown
          </ActionButton>
        )}
        <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" tx busyLabel="Syncing…" onRun={act("Sync seat", syncCalls(d!, r.seat))}>
          Sync
        </ActionButton>
        <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" tx busyLabel="Poking…" onRun={act("Poke score", pokeCalls(d!, [r.seat]))}>
          Poke score
        </ActionButton>
        <Field label="Tick lower" value={lo} onChange={setLo} />
        <Field label="Tick upper" value={hi} onChange={setHi} />
        <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" tx busyLabel="Rebalancing…" onRun={act("Rebalance seat", rebalanceCalls(d!, r.seat, Number(lo), Number(hi)))}>
          Rebalance
        </ActionButton>
        <ActionButton className="rp-btn rp-btn--outline rp-btn--sm danger" tx busyLabel="Closing…" onRun={act("Close seat", closeSeatCalls(d!, r.seat))}>
          Close seat
        </ActionButton>
      </div>
    </section>
  );
}
