import { txUrl } from "../lib/env";
import { useTxs } from "../lib/txs";
import { short } from "../lib/format";

export function TxLog() {
  const { txs, clear } = useTxs();
  return (
    <section className="panel">
      <div className="panel__head">
        <h3>Your moves</h3>
        {txs.length > 0 && (
          <button className="link-btn" onClick={clear}>
            Clear
          </button>
        )}
      </div>
      {txs.length === 0 ? (
        <p className="muted small">Every transaction you send lands here.</p>
      ) : (
        <ul className="txs">
          {txs.map((t) => {
            const url = t.hash ? txUrl(t.hash) : null;
            return (
              <li key={t.id} className={`tx tx--${t.status}`}>
                <span className="tx__dot" />
                <span className="tx__body">
                  <span className="tx__label">{t.label}</span>
                  <span className="tx__meta">
                    {t.status === "pending" ? "Pending" : t.status === "ok" ? "Done" : "Failed"}
                    {t.userOp && <code title={t.userOp}>userOp {short(t.userOp)}</code>}
                    {t.userOp && t.hash && "→"}
                    {t.hash && (url ? <a href={url} target="_blank" rel="noreferrer">{short(t.hash)}</a> : <code>{short(t.hash)}</code>)}
                  </span>
                  {t.userOp && t.calls !== undefined && (
                    <span className="tx__detail">
                      1 userOp · {t.calls} calls{t.status === "ok" && (t.sponsored ? " · sponsored" : " · paid from burner ETH")}
                    </span>
                  )}
                  {t.detail && <span className="tx__detail">{t.detail}</span>}
                </span>
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}
