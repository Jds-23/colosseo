import { useState } from "react";
import { formatEther, isAddress, parseEther } from "viem";
import { chain } from "../lib/env";
import { errText, short, tokens } from "../lib/format";
import { useBalances } from "../lib/queries";
import { useTxs } from "../lib/txs";
import { useWallet } from "../lib/wallet";
import { Field } from "./ui";

export function WalletCard() {
  const w = useWallet();
  const bal = useBalances(w.address);
  const [err, setErr] = useState<string | null>(null);
  const { task } = useTxs();
  const [amount, setAmount] = useState("0.05");
  const [to, setTo] = useState("");
  const sweepTo = to || w.funder || "";
  const add = () => w.addChain().then(() => setErr(null), (e) => setErr(errText(e)));
  const fund = () => task(`Fund burner with ${amount} ETH`, async () => short(await w.fund(parseEther(amount))));
  const sweep = () =>
    task(`Sweep ETH to ${short(sweepTo)}`, async () => {
      const r = await w.sweep(sweepTo as `0x${string}`);
      return `${formatEther(r.value)} ETH · ${short(r.hash)}`;
    });

  return (
    <section className="panel">
      <div className="panel__head">
        <h3>Your wallet</h3>
        {w.mode && (
          <button className="link-btn" onClick={w.disconnect}>
            Disconnect
          </button>
        )}
      </div>
      {!w.mode || (w.mode === "injected" && !w.address) ? (
        <div className="stack">
          <p className="muted small">Pick a wallet to play.</p>
          <button className="rp-btn rp-btn--primary rp-btn--sm" onClick={w.pickBurner}>
            Use a burner
          </button>
          <button className="rp-btn rp-btn--outline rp-btn--sm" onClick={w.pickInjected} disabled={!w.hasInjected || w.connecting}>
            {w.connecting ? "Connecting…" : "Browser wallet"}
          </button>
          {w.hasInjected && (
            <button className="link-btn" onClick={add}>
              Add {chain.name} to wallet
            </button>
          )}
        </div>
      ) : (
        <div className="stack">
          <div className="addr">
            <span className={`tag tag--${w.mode === "burner" ? "butter" : "lavender"}`}>{w.mode === "burner" ? "Burner" : "Browser"}</span>
            <code title={w.address ?? ""}>{short(w.address)}</code>
          </div>
          {w.wrongChain && (
            <button className="rp-btn rp-btn--primary rp-btn--sm" onClick={add}>
              Switch to {chain.name}
            </button>
          )}
          <dl className="kv">
            <dt>ETH</dt>
            <dd>{tokens(bal.data?.eth)}</dd>
            <dt>Token0</dt>
            <dd>{tokens(bal.data?.token0)}</dd>
            <dt>Token1</dt>
            <dd>{tokens(bal.data?.token1)}</dd>
          </dl>
          {w.mode === "burner" && (
            <>
              <p className="muted small">
                {w.signer ? "7702 Kernel account. Swaps, liquidity and mints are sponsored; deploys and agent entry spend its ETH. " : "Setting up the Kernel account… "}Key lives in
                this browser only. Fine for a demo, nothing more.
              </p>
              <Field
                label="Fund burner (ETH)"
                value={amount}
                onChange={setAmount}
                action={
                  <button className="rp-btn rp-btn--primary rp-btn--sm" onClick={fund} disabled={!w.hasInjected || !/^\d*\.?\d+$/.test(amount)}>
                    Fund from wallet
                  </button>
                }
              />
              <Field
                label="Sweep leftover ETH to"
                value={sweepTo}
                onChange={setTo}
                placeholder="0x…"
                action={
                  <button className="rp-btn rp-btn--outline rp-btn--sm" onClick={sweep} disabled={!isAddress(sweepTo) || !bal.data?.eth}>
                    Sweep
                  </button>
                }
              />
            </>
          )}
          {w.burnerError && <p className="error small">{w.burnerError}</p>}
          {w.mode === "injected" && w.hasInjected && !w.wrongChain && (
            <button className="link-btn" onClick={add}>
              Add {chain.name} to wallet
            </button>
          )}
        </div>
      )}
      {err && <p className="error small">{err}</p>}
    </section>
  );
}
