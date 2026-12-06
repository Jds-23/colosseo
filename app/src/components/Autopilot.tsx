import { appetiteCalls, claimCalls, depositCalls, lpName, lpRecord, mintCalls, type Appetite } from "@colosseo/sdk";
import { useQuery } from "@tanstack/react-query";
import { useEffect, useState } from "react";
import { parseUnits, type Address, type Hex } from "viem";
import { APPETITE_FIELDS, autopilot, clampAppetite, draftAppetite, saveLocalAppetite, useAutopilot, type Entry } from "../agents/autopilot";
import { approvalCalls } from "../lib/approvals";
import { chain, deployment as d, publicClient as client } from "../lib/env";
import { amount, short, tokens } from "../lib/format";
import { useBalances } from "../lib/queries";
import { toast } from "../lib/toasts";
import { useTxs } from "../lib/txs";
import { BURNER, useWallet } from "../lib/wallet";
import { ActionButton, EnsName, Field, Step, TxLink, useAction, type StepState } from "./ui";
import "../styles/chat.css";
import "../styles/autopilot.css";

const MINT = parseUnits("100000", 18);
let bound: Address | null = null;

const LOCKED = ["Connect a wallet first", "Claim your name first", "Save your appetite first", "Deposit first"];

export function Autopilot() {
  const { address, mode } = useWallet();
  const st = useAutopilot();
  const rec = useRecord(address);
  const [shown, setShown] = useState<number | null>(null);

  useEffect(() => {
    if (bound && bound !== address) autopilot.stop();
    bound = address;
    if (address) void autopilot.refresh(address);
  }, [address]);

  const v = st.view;
  const done = [!!address, !d?.lpNamer || !!rec.data, d?.lpNamer ? v?.source === "ens" : v?.source === "local", !!v?.holding];
  const sums = [
    address && `${mode === "burner" ? "Burner" : "Browser"} · ${short(address)}`,
    rec.data?.ens ?? "No LP names on this deployment",
    v && `min width ${v.appetite.minWidth} · max ${v.appetite.maxMovesPerDay} moves/day`,
    v?.holding && `${tokens(v.holding.value, 2)} in ${v.holding.agent ?? v.holding.label}@${v.holding.arena}`,
  ];
  const cur = done.indexOf(false);
  const state = (i: number): StepState => (cur === -1 || i < cur ? "done" : i === cur ? "current" : "locked");
  const step = (i: number) => ({
    num: i + 1,
    state: state(i),
    summary: state(i) === "done" ? sums[i] : state(i) === "locked" ? LOCKED[cur] : undefined,
    open: state(i) === "current" || (state(i) === "done" && shown === i),
    onToggle: () => setShown(shown === i ? null : i),
  });

  if (st.running && address)
    return (
      <div className="autopilot">
        <div className="autopilot__steps">
          <ul className="autopilot__strip">
            {sums.map((s, i) => (
              <li key={i}>
                <span className="step__num">✓</span>
                {s}
              </li>
            ))}
          </ul>
          <section className="panel">
            <Pilot user={address} />
          </section>
          <Log />
        </div>
      </div>
    );

  return (
    <div className="autopilot">
      <div className="autopilot__steps">
        <h2 className="autopilot__title">Your LP autopilot</h2>
        <Step title="Wallet" {...step(0)}>
          <Connect />
        </Step>
        <Step title="Name" {...step(1)}>
          {address && <Name user={address} />}
        </Step>
        <Step title="Appetite" {...step(2)}>
          {address && <Prefs user={address} />}
        </Step>
        <Step title="Deposit" {...step(3)}>
          {address && <Funding user={address} />}
        </Step>
        <Step num={5} title="Autopilot" state={cur === -1 ? "current" : "locked"} summary={cur === -1 ? undefined : LOCKED[cur]} open={cur === -1}>
          {address && <Pilot user={address} />}
        </Step>
        {address && st.log.length > 0 && <Log />}
      </div>
    </div>
  );
}

function Connect() {
  const { address, mode, pickBurner, pickInjected, hasInjected, connecting } = useWallet();
  const [copied, setCopied] = useState(false);
  const copy = () =>
    navigator.clipboard.writeText(address ?? "").then(() => {
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    });

  if (!address)
    return (
      <>
        <p className="muted small">The burner is a gas-free smart account kept in this browser, and the only wallet the autopilot can drive.</p>
        <div className="row">
          <button className="rp-btn rp-btn--primary rp-btn--sm" onClick={pickBurner}>
            Use burner wallet
          </button>
          {hasInjected && (
            <button className="rp-btn rp-btn--outline rp-btn--sm" disabled={connecting} onClick={pickInjected}>
              {connecting ? "Connecting…" : "Browser wallet"}
            </button>
          )}
        </div>
      </>
    );

  return mode === "burner" ? (
    <>
      <p className="muted small">To fund it, send about 0.05 {chain.name} ETH to:</p>
      <div className="addr">
        <code>{address}</code>
        <button className="rp-btn rp-btn--primary rp-btn--sm" onClick={copy}>
          {copied ? "Copied" : "Copy"}
        </button>
      </div>
    </>
  ) : (
    <code>{address}</code>
  );
}

const useRecord = (user: Address | null) => useQuery({ queryKey: ["lp-record", user], queryFn: () => lpRecord(client, d!, user!), enabled: !!user && !!d?.lpNamer });

function Name({ user }: { user: Address }) {
  const { send } = useTxs();
  const rec = useRecord(user);
  const [label, setLabel] = useState(`autopilot-${user.slice(2, 6).toLowerCase()}`);
  const ok = /^[a-z0-9-]{3,32}$/.test(label);
  const claim = useAction(
    async () => {
      const r = await send(`Claim ${lpName(label)}`, claimCalls(d!, label));
      toast({ title: `Name claimed: ${lpName(label)}`, tx: r.transactionHash, ens: lpName(label) });
      await rec.refetch();
      void autopilot.refresh(user);
      return r;
    },
    { tx: true, done: "Claimed" },
  );

  return (
    <>
      {!d?.lpNamer ? (
        <p className="muted small">This deployment has no LP names. Your preferences stay in this browser.</p>
      ) : rec.data ? (
        <>
          <code className="autopilot__name">
            <EnsName name={rec.data.ens} />
          </code>
          <p className="muted small">Your preferences live on this name as the colosseo.appetite record.</p>
        </>
      ) : (
        <>
          <p className="muted small">Claim a name so your preferences live on-chain, next to the scores the arena writes into each agent's name.</p>
          <Field
            label="Label"
            value={label}
            onChange={(v) => setLabel(v.toLowerCase())}
            placeholder="my-label"
            action={
              <ActionButton action={claim} className="rp-btn rp-btn--primary rp-btn--sm" disabled={!ok} busyLabel="Claiming…">
                Claim
              </ActionButton>
            }
          />
          <p className="muted small">{ok ? lpName(label) : "3-32 characters: a-z, 0-9 and -"}</p>
        </>
      )}
      {claim.feedback}
    </>
  );
}

function Prefs({ user }: { user: Address }) {
  const { send } = useTxs();
  const rec = useRecord(user);
  const { view } = useAutopilot();
  const [form, setForm] = useState<Record<keyof Appetite, string> | null>(null);
  const [taste, setTaste] = useState("");

  const fill = (a: Appetite) => setForm(Object.fromEntries(APPETITE_FIELDS.map((f) => [f.key, String(a[f.key])])) as Record<keyof Appetite, string>);

  useEffect(() => {
    if (view && !form) fill(view.appetite);
  }, [view, form]);

  const current = () => clampAppetite(form ?? {}, view?.appetite);

  const draft = useAction(async () => fill(await draftAppetite(taste, current())), { done: "Draft filled in from your description. Review it, then save." });

  const save = useAction(
    async () => {
      const a = current();
      fill(a);
      const r = rec.data ? await send("Save preferences", appetiteCalls(rec.data.resolver, rec.data.name, a)) : saveLocalAppetite(a);
      if (rec.data && r)
        toast({
          title: "Preferences saved to ENS",
          body: `min width ${a.minWidth} ticks, max width ${a.maxWidth} ticks, min edge ${a.minMarginBps} bps, max ${a.maxMovesPerDay} moves/day`,
          tx: r.transactionHash,
          ens: rec.data.ens,
        });
      await autopilot.refresh(user);
      return r;
    },
    { tx: true, done: rec.data ? `Saved to ${rec.data.ens}.` : "Saved in this browser." },
  );

  const needsName = !!d?.lpNamer && !rec.data;

  return (
    <>
      <div className="autopilot__taste">
        <textarea
          className="autopilot__textarea"
          rows={2}
          value={taste}
          placeholder="Describe your taste, e.g. only proven agents, wide ranges, move rarely"
          onChange={(e) => setTaste(e.target.value)}
        />
        <ActionButton action={draft} className="rp-btn rp-btn--outline rp-btn--sm" disabled={!taste.trim() || save.running} busyLabel="Drafting…">
          Draft with Claude
        </ActionButton>
      </div>
      {form && (
        <div className="grid2">
          {APPETITE_FIELDS.map((f) => (
            <Field key={f.key} label={f.label} value={form[f.key]} type="number" onChange={(v) => setForm({ ...form, [f.key]: v })} />
          ))}
        </div>
      )}
      <ActionButton action={save} className="rp-btn rp-btn--primary rp-btn--sm" disabled={!form || draft.running || needsName} busyLabel="Saving…">
        Save preferences
      </ActionButton>
      {needsName && <p className="muted small">Claim your name first; preferences are written to it.</p>}
      {draft.feedback}
      {save.feedback}
    </>
  );
}

function Funding({ user }: { user: Address }) {
  const { send } = useTxs();
  const { view } = useAutopilot();
  const bal = useBalances(user);
  const [vault, setVault] = useState("");
  const [x, setX] = useState("1000");
  const target = (vault || view?.options[0]?.vault || "") as Address | "";
  const n = amount(x);

  const run = async (fn: () => Promise<unknown>) => {
    const r = await fn();
    await autopilot.refresh(user);
    return r;
  };

  const mint = () => run(() => send("Mint test funds", mintCalls(d!, user, MINT)));
  const deposit = useAction(
    () =>
      run(async () => {
        if (!target || !n) throw new Error("Pick a vault and an amount");
        return send(`Deposit ${tokens(n, 2)} each`, [...(await approvalCalls(user, target)), ...depositCalls(d!, target, n, n).slice(-1)]);
      }),
    { tx: true, done: "Deposited" },
  );

  return (
    <>
      <dl className="kv">
        <dt>Token0</dt>
        <dd>{tokens(bal.data?.token0, 2)}</dd>
        <dt>Token1</dt>
        <dd>{tokens(bal.data?.token1, 2)}</dd>
      </dl>
      <ActionButton onRun={mint} tx done="Minted" className="rp-btn rp-btn--outline rp-btn--sm" busyLabel="Minting…">
        {`Mint ${tokens(MINT, 0)} test tokens`}
      </ActionButton>
      <label className="field">
        <span className="field__label">Vault</span>
        <span className="field__row">
          <select value={target} onChange={(e) => setVault(e.target.value)}>
            {(view?.options ?? []).map((o) => (
              <option key={o.vault} value={o.vault}>
                {o.label}
              </option>
            ))}
          </select>
        </span>
      </label>
      <Field
        label="Amount of each token"
        value={x}
        onChange={setX}
        action={
          <ActionButton action={deposit} className="rp-btn rp-btn--primary rp-btn--sm" disabled={!n || !target} busyLabel="Depositing…">
            Deposit
          </ActionButton>
        }
      />
      <p className="muted small">Unused tokens stay in your wallet.</p>
      {deposit.feedback}
    </>
  );
}

function Pilot({ user }: { user: Address }) {
  const { mode } = useWallet();
  const st = useAutopilot();
  const bal = useBalances(user);
  const h = st.view?.holding;
  const burner = mode === "burner";
  const pilot = useAction(async () => (st.running ? autopilot.stop() : autopilot.start(localStorage.getItem(BURNER) as Hex, user)));
  const idle = bal.data && (bal.data.token0 > 0n || bal.data.token1 > 0n);

  return (
    <>
      <div className="panel__head">
        <span className="muted small">{st.running ? "Running" : "Off"}</span>
        <ActionButton action={pilot} className={`rp-btn rp-btn--sm ${st.running ? "rp-btn--outline" : "rp-btn--primary"}`} disabled={!burner} aria-pressed={st.running} busyLabel="Turning on…">
          {st.running ? "Turn off" : "Turn on"}
        </ActionButton>
      </div>
      {!burner ? (
        <p className="muted small">Autopilot runs only with the burner wallet: it grants itself a session key limited to the curated vaults, and that needs the burner key.</p>
      ) : (
        <p className="muted small">
          Every 30 seconds it reads the arena scores, checks them against your preferences, and keeps your position or moves it to a better curated vault. It acts through a session key that can only touch
          the curated vaults{st.view ? `, at most ${st.view.appetite.maxMovesPerDay} moves a day` : ""}. Keep this tab open.
        </p>
      )}
      <dl className="kv">
        <dt>Holding</dt>
        <dd>{h ? `${h.label}${h.agent ? ` · ${h.agent}` : ""}` : "nothing yet"}</dd>
        {h && (
          <>
            <dt>Arena</dt>
            <dd>{h.arena}</dd>
            <dt>Value</dt>
            <dd>{tokens(h.value, 2)}</dd>
          </>
        )}
        <dt>Moves today</dt>
        <dd>{st.view?.movesToday ?? "–"}</dd>
        {idle && (
          <>
            <dt>Idle token0</dt>
            <dd>{tokens(bal.data?.token0, 2)}</dd>
            <dt>Idle token1</dt>
            <dd>{tokens(bal.data?.token1, 2)}</dd>
          </>
        )}
      </dl>
      {burner && (
        <ActionButton onRun={() => autopilot.guardrail(localStorage.getItem(BURNER) as Hex, user)} tx className="rp-btn rp-btn--outline rp-btn--sm" busyLabel="Testing…">
          Test guardrail
        </ActionButton>
      )}
      {burner && <p className="muted small">Sends one call outside the curated vaults through the session key. It should be blocked.</p>}
      {st.ticking && <p className="chat__thinking">Checking…</p>}
      {st.error && <p className="error small">{st.error}</p>}
      {pilot.feedback}
    </>
  );
}

function Log() {
  const st = useAutopilot();
  return (
    <section className="panel">
      <div className="panel__head">
        <h3>Decision log</h3>
        {st.log.length > 0 && (
          <button className="link-btn" onClick={autopilot.clear}>
            Clear
          </button>
        )}
      </div>
      {!st.log.length ? (
        <p className="muted small">No decisions yet. Turn the autopilot on.</p>
      ) : (
        <ul className="autopilot__log">
          {st.log.map((e) => (
            <Line key={e.id} e={e} />
          ))}
        </ul>
      )}
    </section>
  );
}

function Line({ e }: { e: Entry }) {
  return (
    <li className={`autopilot__entry is-${e.action}${e.error ? " is-bad" : ""}`}>
      <div className="autopilot__entry-head">
        <span className={`tag tag--${e.action === "hold" ? "lavender" : e.action === "move" ? "mint" : e.action === "guardrail" ? "blush" : "butter"}`}>{e.action}</span>
        <span className="muted small">
          {new Date(e.at).toLocaleTimeString()}
          {e.count > 1 ? ` · ×${e.count}` : ""}
        </span>
        {e.tx && <TxLink hash={e.tx} />}
      </div>
      <p className="autopilot__text">{e.text ?? e.reasons.join("; ")}</p>
      {e.text && <code className="autopilot__reasons">{e.reasons.join("; ")}</code>}
      {e.error && <p className="error small">{e.error}</p>}
    </li>
  );
}
