import { useEffect, useRef, useState, type ButtonHTMLAttributes, type ReactNode } from "react";
import type { Hash } from "viem";
import { addressUrl, txUrl, userOpUrl } from "../lib/env";
import { errText, short } from "../lib/format";
import { dismiss, useToasts } from "../lib/toasts";
import { useTxs } from "../lib/txs";

export const ERAS = ["mint", "lavender", "butter", "blush"] as const;
export type Era = (typeof ERAS)[number];

export function Field({ label, value, onChange, placeholder, action, type }: { label: string; value: string; onChange: (v: string) => void; placeholder?: string; action?: ReactNode; type?: string }) {
  return (
    <label className="field">
      <span className="field__label">{label}</span>
      <span className="field__row">
        <input type={type} value={value} placeholder={placeholder} onChange={(e) => onChange(e.target.value)} spellCheck={false} />
        {action}
      </span>
    </label>
  );
}

export function Stat({ label, value, sub }: { label: string; value: ReactNode; sub?: ReactNode }) {
  return (
    <div className="stat">
      <div className="stat__label">{label}</div>
      <div className="stat__value">{value}</div>
      {sub && <div className="stat__sub">{sub}</div>}
    </div>
  );
}

export function Tag({ era, children }: { era: Era; children: ReactNode }) {
  return <span className={`tag tag--${era}`}>{children}</span>;
}

export function Heading({ kicker, children, right }: { kicker?: string; children: ReactNode; right?: ReactNode }) {
  return (
    <div className="heading">
      <div>
        {kicker && <p className="lead">{kicker}</p>}
        <h2>{children}</h2>
      </div>
      {right}
    </div>
  );
}

export type StepState = "done" | "current" | "locked";

export function Step({
  num,
  title,
  state,
  summary,
  open,
  onToggle,
  children,
}: {
  num: number;
  title: string;
  state: StepState;
  summary?: ReactNode;
  open: boolean;
  onToggle?: () => void;
  children?: ReactNode;
}) {
  return (
    <section className={`panel step is-${state}${open ? " is-open" : ""}`}>
      <button className="step__head" disabled={state !== "done"} aria-expanded={open} onClick={onToggle}>
        <span className="step__num">{state === "done" ? "✓" : num}</span>
        <h3>{title}</h3>
        {!open && summary && <span className="step__summary">{summary}</span>}
      </button>
      {open && children}
    </section>
  );
}

export function Empty({ title, children }: { title: string; children?: ReactNode }) {
  return (
    <div className="empty">
      <div className="empty__title">{title}</div>
      {children && <div className="empty__body">{children}</div>}
    </div>
  );
}

type ActionOpts = { tx?: boolean; done?: string };
export type Action = ReturnType<typeof useAction>;

export function useAction(fn: () => Promise<unknown>, { tx, done }: ActionOpts = {}) {
  const { busy, locked, lock } = useTxs();
  const active = useRef(false);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const [running, setRunning] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const [ok, setOk] = useState<{ hash?: Hash } | null>(null);
  useEffect(() => () => clearTimeout(timer.current), []);

  const run = async () => {
    if (active.current || (tx && locked())) return;
    active.current = true;
    clearTimeout(timer.current);
    setRunning(true);
    setErr(null);
    setOk(null);
    try {
      const r = (await (tx ? lock(fn) : fn())) as { transactionHash?: Hash; hash?: Hash } | undefined;
      const hash = r?.transactionHash ?? r?.hash;
      if (done || hash) {
        setOk({ hash });
        timer.current = setTimeout(() => setOk(null), 4000);
      }
    } catch (e) {
      setErr(errText(e));
    } finally {
      active.current = false;
      setRunning(false);
    }
  };

  const feedback = err ? (
    <p className="error small action-msg">{err}</p>
  ) : ok ? (
    <p className="muted small action-msg">
      ✓ {done ?? "Sent"} {ok.hash && <TxLink hash={ok.hash} />}
    </p>
  ) : null;

  return { run, running, blocked: running || (!!tx && busy), feedback };
}

type ActionButtonProps = ActionOpts & Omit<ButtonHTMLAttributes<HTMLButtonElement>, "onClick"> & { action?: Action; onRun?: () => Promise<unknown>; busyLabel?: ReactNode };

export function ActionButton({ action, onRun, tx, done, busyLabel, disabled, children, ...rest }: ActionButtonProps) {
  const own = useAction(onRun ?? (async () => {}), { tx, done });
  const a = action ?? own;
  return (
    <>
      <button {...rest} disabled={disabled || a.blocked} onClick={a.run}>
        {a.running ? (busyLabel ?? children) : children}
      </button>
      {!action && a.feedback}
    </>
  );
}

export function CopyLink({ url }: { url: string }) {
  const [copied, setCopied] = useState(false);
  const copy = () =>
    navigator.clipboard.writeText(url).then(() => {
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    });
  return (
    <button type="button" className="copy-btn" onClick={copy} title={copied ? "Copied" : `Copy ${url}`} aria-label="Copy link">
      {copied ? (
        <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <path d="M20 6 9 17l-5-5" />
        </svg>
      ) : (
        <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <rect x="9" y="9" width="13" height="13" rx="2" />
          <path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1" />
        </svg>
      )}
    </button>
  );
}

export function TxLink({ hash }: { hash: Hash }) {
  const url = txUrl(hash);
  return url ? (
    <>
      <a href={url} target="_blank" rel="noreferrer">
        {short(hash)}
      </a>
      <CopyLink url={url} />
    </>
  ) : (
    <code>{short(hash)}</code>
  );
}

export function RecordName({ name, at }: { name: string; at?: string }) {
  const url = at ? addressUrl(at) : null;
  return url ? (
    <a href={url} target="_blank" rel="noreferrer" title={`Records at ${at}`}>
      {name}
    </a>
  ) : (
    <>{name}</>
  );
}

export function UserOpLink({ hash, prefix }: { hash: Hash; prefix?: string }) {
  const url = userOpUrl(hash);
  return (
    <>
      <a href={url} target="_blank" rel="noreferrer" title={hash}>
        {prefix}
        {short(hash)}
      </a>
      <CopyLink url={url} />
    </>
  );
}

const clock = (at: number) => new Date(at).toLocaleTimeString("en-GB", { hour12: false });

export function Toasts() {
  const list = useToasts();
  if (!list.length) return null;
  return (
    <div className="toasts">
      {list.map((t) => (
        <div key={t.id} className="toast" role="status">
          <button type="button" className="toast__x" aria-label="Dismiss" onClick={() => dismiss(t.id)}>
            ✕
          </button>
          <strong className="toast__title">{t.title}</strong>
          {t.body && <p className="toast__body">{t.body}</p>}
          <p className="toast__meta">
            {clock(t.at)}
            {t.arena && ` · ${t.arena}`}
            {t.tx && (
              <>
                {" · "}
                <TxLink hash={t.tx} />
              </>
            )}
            {t.name && ` · ${t.name}`}
          </p>
        </div>
      ))}
    </div>
  );
}
