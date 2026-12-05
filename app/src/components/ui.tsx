import type { ReactNode } from "react";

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

export function Empty({ title, children }: { title: string; children?: ReactNode }) {
  return (
    <div className="empty">
      <div className="empty__title">{title}</div>
      {children && <div className="empty__body">{children}</div>}
    </div>
  );
}
