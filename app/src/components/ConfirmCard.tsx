import type { ProposalBus, ProposalState } from "../agents/proposal";
import { txUrl } from "../lib/env";
import { short } from "../lib/format";
import { useTxs } from "../lib/txs";

const LABEL: Record<ProposalState["status"], string> = {
  pending: "awaiting approval",
  running: "sending…",
  done: "confirmed",
  rejected: "rejected",
  failed: "failed",
};

export function ConfirmCard({ p, bus }: { p: ProposalState; bus: ProposalBus }) {
  const { send } = useTxs();
  const url = p.tx ? txUrl(p.tx) : null;
  return (
    <div className={`confirm confirm--${p.status}`}>
      <div className="confirm__head">
        <span className="confirm__title">{p.title}</span>
        <span className="confirm__status">{LABEL[p.status]}</span>
      </div>
      {p.lines.length > 0 && (
        <ul className="confirm__lines">
          {p.lines.map((l, i) => (
            <li key={i}>{l}</li>
          ))}
        </ul>
      )}
      <div className="confirm__foot">
        <span className="confirm__meta">
          {p.calls.length} call{p.calls.length === 1 ? "" : "s"} · one transaction
        </span>
        {p.status === "pending" && (
          <span className="confirm__actions">
            <button className="rp-btn rp-btn--outline rp-btn--sm" onClick={() => bus.decide(p.id, false, send)}>
              Reject
            </button>
            <button className="rp-btn rp-btn--primary rp-btn--sm" onClick={() => bus.decide(p.id, true, send)}>
              Approve
            </button>
          </span>
        )}
        {p.status === "running" && <span className="confirm__spin">waiting for the bundler…</span>}
        {p.status === "done" && p.tx && (
          <span className="confirm__ok">
            ✓{" "}
            {url ? (
              <a href={url} target="_blank" rel="noreferrer">
                {short(p.tx)}
              </a>
            ) : (
              short(p.tx)
            )}
          </span>
        )}
      </div>
      {p.status === "failed" && p.error && <p className="confirm__error">{p.error}</p>}
    </div>
  );
}
