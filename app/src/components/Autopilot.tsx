import { appetiteCalls, claimCalls, depositCalls, lpName, lpRecord, mintCalls, type Appetite } from "@colosseo/sdk";
import { useQuery } from "@tanstack/react-query";
import { useEffect, useState } from "react";
import { parseUnits, type Address, type Hex } from "viem";
import { APPETITE_FIELDS, autopilot, clampAppetite, draftAppetite, saveLocalAppetite, useAutopilot, type Entry } from "../agents/autopilot";
import { approvalCalls } from "../lib/approvals";
import { deployment as d, publicClient as client, txUrl } from "../lib/env";
import { amount, errText, short, tokens } from "../lib/format";
import { useBalances } from "../lib/queries";
import { useTxs } from "../lib/txs";
import { BURNER, useWallet } from "../lib/wallet";
import { Field } from "./ui";
import "../styles/chat.css";
import "../styles/autopilot.css";

const MINT = parseUnits("100000", 18);
let bound: Address | null = null;

export function Autopilot() {
  const { address, pickBurner, pickInjected, hasInjected, connecting } = useWallet();

  useEffect(() => {
    if (bound && bound !== address) autopilot.stop();
    bound = address;
    if (address) void autopilot.refresh(address);
  }, [address]);

  if (!address)
    return (
      <div className="chat chat--center">
        <div className="chat__connect">
          <p className="chat__kicker">colosseo</p>
          <h2>Your LP autopilot</h2>
          <p className="chat__hint">Pick a wallet to start. The burner is a gas-free smart account kept in this browser, and the only wallet the autopilot can drive.</p>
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

  return (
    <div className="autopilot">
      <div className="autopilot__cols">
        <div className="autopilot__col">
          <Pilot user={address} />
          <Log />
        </div>
        <div className="autopilot__col">
          <Name user={address} />
          <Prefs user={address} />
          <Funding user={address} />
        </div>
      </div>
    </div>
  );
}

const useRecord = (user: Address) => useQuery({ queryKey: ["lp-record", user], queryFn: () => lpRecord(client, d!, user), enabled: !!d?.lpNamer });

function Name({ user }: { user: Address }) {
  const { send, pending } = useTxs();
  const rec = useRecord(user);
  const [label, setLabel] = useState(`autopilot-${user.slice(2, 6).toLowerCase()}`);
  const [err, setErr] = useState<string | null>(null);
  const ok = /^[a-z0-9-]{3,32}$/.test(label);
  const go = async () => {
    setErr(null);
    try {
      await send(`Claim ${lpName(label)}`, claimCalls(d!, label));
      await rec.refetch();
      void autopilot.refresh(user);
    } catch (e) {
      setErr(errText(e));
    }
  };

  return (
    <section className="panel">
      <div className="panel__head">
        <h3>Your name</h3>
        {rec.data && <span className="tag tag--mint">claimed</span>}
      </div>
      {!d?.lpNamer ? (
        <p className="muted small">This deployment has no LP names. Your preferences stay in this browser.</p>
      ) : rec.data ? (
        <>
          <code className="autopilot__name">{rec.data.ens}</code>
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
              <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={!ok || pending(`Claim ${lpName(label)}`)} onClick={go}>
                Claim
              </button>
            }
          />
          <p className="muted small">{ok ? lpName(label) : "3-32 characters: a-z, 0-9 and -"}</p>
        </>
      )}
      {err && <p className="error small">{err}</p>}
    </section>
  );
}

function Prefs({ user }: { user: Address }) {
  const { send } = useTxs();
  const rec = useRecord(user);
  const { view } = useAutopilot();
  const [form, setForm] = useState<Record<keyof Appetite, string> | null>(null);
  const [taste, setTaste] = useState("");
  const [busy, setBusy] = useState<string | null>(null);
  const [note, setNote] = useState<string | null>(null);

  const fill = (a: Appetite) => setForm(Object.fromEntries(APPETITE_FIELDS.map((f) => [f.key, String(a[f.key])])) as Record<keyof Appetite, string>);

  useEffect(() => {
    if (view && !form) fill(view.appetite);
  }, [view, form]);

  const current = () => clampAppetite(form ?? {}, view?.appetite);

  const draft = async () => {
    setBusy("draft");
    setNote(null);
    try {
      fill(await draftAppetite(taste, current()));
      setNote("Draft filled in from your description. Review it, then save.");
    } catch (e) {
      setNote(`Draft failed: ${errText(e)}`);
    } finally {
      setBusy(null);
    }
  };

  const save = async () => {
    const a = current();
    fill(a);
    setBusy("save");
    setNote(null);
    try {
      if (rec.data) await send("Save preferences", appetiteCalls(rec.data.resolver, rec.data.name, a));
      else saveLocalAppetite(a);
      setNote(rec.data ? `Saved to ${rec.data.ens}.` : "Saved in this browser.");
      await autopilot.refresh(user);
    } catch (e) {
      setNote(`Save failed: ${errText(e)}`);
    } finally {
      setBusy(null);
    }
  };

  const needsName = !!d?.lpNamer && !rec.data;

  return (
    <section className="panel">
      <div className="panel__head">
        <h3>Preferences</h3>
        {view && <span className="tag tag--lavender">{view.source === "ens" ? "on your name" : view.source === "local" ? "in this browser" : "defaults"}</span>}
      </div>
      <div className="autopilot__taste">
        <textarea
          className="autopilot__textarea"
          rows={2}
          value={taste}
          placeholder="Describe your taste, e.g. only proven agents, wide ranges, move rarely"
          onChange={(e) => setTaste(e.target.value)}
        />
        <button className="rp-btn rp-btn--outline rp-btn--sm" disabled={!taste.trim() || !!busy} onClick={draft}>
          {busy === "draft" ? "Drafting…" : "Draft with Claude"}
        </button>
      </div>
      {form && (
        <div className="grid2">
          {APPETITE_FIELDS.map((f) => (
            <Field key={f.key} label={f.label} value={form[f.key]} type="number" onChange={(v) => setForm({ ...form, [f.key]: v })} />
          ))}
        </div>
      )}
      <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={!form || !!busy || needsName} onClick={save}>
        {busy === "save" ? "Saving…" : "Save preferences"}
      </button>
      {needsName && <p className="muted small">Claim your name first; preferences are written to it.</p>}
      {note && <p className="muted small">{note}</p>}
    </section>
  );
}

function Funding({ user }: { user: Address }) {
  const { send, pending } = useTxs();
  const { view } = useAutopilot();
  const bal = useBalances(user);
  const [vault, setVault] = useState("");
  const [x, setX] = useState("1000");
  const [err, setErr] = useState<string | null>(null);
  const target = (vault || view?.options[0]?.vault || "") as Address | "";
  const n = amount(x);

  const run = async (fn: () => Promise<unknown>) => {
    setErr(null);
    try {
      await fn();
      await autopilot.refresh(user);
    } catch (e) {
      setErr(errText(e));
    }
  };

  const mint = () => run(() => send("Mint test funds", mintCalls(d!, user, MINT)));
  const deposit = () =>
    run(async () => {
      if (!target || !n) throw new Error("Pick a vault and an amount");
      await send(`Deposit ${tokens(n, 2)} each`, [...(await approvalCalls(user, target)), ...depositCalls(d!, target, n, n).slice(-1)]);
    });

  return (
    <section className="panel">
      <div className="panel__head">
        <h3>Funding</h3>
      </div>
      <dl className="kv">
        <dt>Token0</dt>
        <dd>{tokens(bal.data?.token0, 2)}</dd>
        <dt>Token1</dt>
        <dd>{tokens(bal.data?.token1, 2)}</dd>
      </dl>
      <button className="rp-btn rp-btn--outline rp-btn--sm" disabled={pending("Mint test funds")} onClick={mint}>
        {pending("Mint test funds") ? "Minting…" : `Mint ${tokens(MINT, 0)} test tokens`}
      </button>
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
          <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={!n || !target} onClick={deposit}>
            Deposit
          </button>
        }
      />
      <p className="muted small">Unused tokens stay in your wallet.</p>
      {err && <p className="error small">{err}</p>}
    </section>
  );
}

function Pilot({ user }: { user: Address }) {
  const { mode } = useWallet();
  const st = useAutopilot();
  const bal = useBalances(user);
  const h = st.view?.holding;
  const burner = mode === "burner";
  const toggle = () => (st.running ? autopilot.stop() : autopilot.start(localStorage.getItem(BURNER) as Hex, user));
  const idle = bal.data && (bal.data.token0 > 0n || bal.data.token1 > 0n);

  return (
    <section className="panel">
      <div className="panel__head">
        <h3>Autopilot</h3>
        <button className={`rp-btn rp-btn--sm ${st.running ? "rp-btn--primary" : "rp-btn--outline"}`} disabled={!burner} aria-pressed={st.running} onClick={toggle}>
          {st.running ? "On" : "Off"}
        </button>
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
        <button className="rp-btn rp-btn--outline rp-btn--sm" onClick={() => void autopilot.guardrail(localStorage.getItem(BURNER) as Hex, user)}>
          Test guardrail
        </button>
      )}
      {burner && <p className="muted small">Sends one call outside the curated vaults through the session key. It should be blocked.</p>}
      {st.ticking && <p className="chat__thinking">Checking…</p>}
      {st.error && <p className="error small">{st.error}</p>}
    </section>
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
  const url = e.tx && txUrl(e.tx);
  return (
    <li className={`autopilot__entry is-${e.action}${e.error ? " is-bad" : ""}`}>
      <div className="autopilot__entry-head">
        <span className={`tag tag--${e.action === "hold" ? "lavender" : e.action === "move" ? "mint" : e.action === "guardrail" ? "blush" : "butter"}`}>{e.action}</span>
        <span className="muted small">
          {new Date(e.at).toLocaleTimeString()}
          {e.count > 1 ? ` · ×${e.count}` : ""}
        </span>
        {e.tx && (url ? <a href={url} target="_blank" rel="noreferrer">{short(e.tx)}</a> : <code>{short(e.tx)}</code>)}
      </div>
      <p className="autopilot__text">{e.text ?? e.reasons.join("; ")}</p>
      {e.text && <code className="autopilot__reasons">{e.reasons.join("; ")}</code>}
      {e.error && <p className="error small">{e.error}</p>}
    </li>
  );
}
