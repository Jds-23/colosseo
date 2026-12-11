import { depositCalls, withdrawCalls } from "@colosseo/sdk";
import { useState } from "react";
import { formatUnits, type Address } from "viem";
import { approvalCalls } from "../lib/approvals";
import { deployment as d } from "../lib/env";
import { amount, errText, price, same, short, tokens } from "../lib/format";
import { useBalances, useBoard, useCrownVault, usePosition } from "../lib/queries";
import { useTxs } from "../lib/txs";
import { useWallet } from "../lib/wallet";
import { ActionButton, Empty, Field, Heading, Stat, type Era } from "./ui";

type VaultView = { vault: Address; totalValue: bigint; tickLower: number; tickUpper: number; curator: Address; liquidity: bigint; totalSupply: bigint };

export function Liquidity() {
  const { address } = useWallet();
  const bal = useBalances(address);
  const crown = useCrownVault();
  const board = useBoard();
  const curatorName = (c: Address) => board.data?.find((r) => same(r.curator, c) || same(r.agent?.owner, c))?.label ?? short(c);

  return (
    <div className="page">
      <Heading kicker="Ride the best range" right={null}>
        Your liquidity
      </Heading>
      <section className="stats">
        <Stat label="Your ETH" value={tokens(bal.data?.eth, 3)} />
        <Stat label="Your token0" value={tokens(bal.data?.token0, 2)} />
        <Stat label="Your token1" value={tokens(bal.data?.token1, 2)} />
      </section>

      {crown.isError && <Empty title="Crown vault unreadable">{errText(crown.error)}</Empty>}
      <div className="vaults">
        {crown.data && (
          <VaultCard era="butter" tag="Crown vault" title="Follows the crown" note={`Steered by ${curatorName(crown.data.curator)}`} v={crown.data} />
        )}
      </div>
      {!crown.data && !crown.isError && <Empty title="Loading vaults" />}
    </div>
  );
}

function VaultCard({ era, tag, title, note, v }: { era: Era; tag: string; title: string; note: string; v: VaultView }) {
  const { address, signer } = useWallet();
  const { send } = useTxs();
  const pos = usePosition(v.vault, address);
  const [a0, setA0] = useState("10");
  const [a1, setA1] = useState("10");
  const [shares, setShares] = useState("");

  const doDeposit = async () => {
    const x0 = amount(a0);
    const x1 = amount(a1);
    if (x0 === null || x1 === null || !address) throw new Error("Enter valid token amounts");
    return send(`Deposit into ${tag.toLowerCase()}`, [...(await approvalCalls(address, v.vault)), ...depositCalls(d!, v.vault, x0, x1).slice(-1)]);
  };

  const doWithdraw = async () => {
    const s = amount(shares);
    if (!s || !address) throw new Error("Enter a share amount");
    const r = await send(`Withdraw from ${tag.toLowerCase()}`, withdrawCalls(v.vault, s, address));
    setShares("");
    return r;
  };

  const mine = pos.data;
  const can = !!signer;

  return (
    <article className={`rp-era rp-era--${era} vault`}>
      <div className="vault__top">
        <div className="rp-era__month">{tag}</div>
        <div className="rp-era__title">{title}</div>
        <div className="vault__note">{note}</div>
      </div>
      <div className="vault__tvl">
        <span className="vault__tvl-num">{tokens(v.totalValue, 2)}</span>
        <span className="vault__tvl-unit">TVL</span>
      </div>
      <dl className="kv kv--card">
        <dt>Range</dt>
        <dd>
          {v.tickLower} → {v.tickUpper}
          <span className="muted"> ({price(v.tickLower)} – {price(v.tickUpper)})</span>
        </dd>
        <dt>Curator</dt>
        <dd>
          <code>{short(v.curator)}</code>
        </dd>
        <dt>Your shares</dt>
        <dd>{address ? tokens(mine?.shares) : "Connect a wallet"}</dd>
        <dt>Your value</dt>
        <dd>{address ? tokens(mine?.value) : "–"}</dd>
      </dl>
      <div className="vault__forms">
        <div className="form">
          <Field label="Token0 max" value={a0} onChange={setA0} />
          <Field label="Token1 max" value={a1} onChange={setA1} />
          <ActionButton className="rp-btn rp-btn--primary rp-btn--sm" disabled={!can} tx busyLabel="Adding…" onRun={doDeposit}>
            Add liquidity
          </ActionButton>
        </div>
        <div className="form">
          <Field
            label="Shares"
            value={shares}
            onChange={setShares}
            placeholder="0.0"
            action={
              <button className="link-btn" disabled={!mine?.shares} onClick={() => setShares(formatUnits(mine?.shares ?? 0n, 18))}>
                Max
              </button>
            }
          />
          <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" disabled={!can || !shares} tx busyLabel="Withdrawing…" onRun={doWithdraw}>
            Take it out
          </ActionButton>
        </div>
      </div>
    </article>
  );
}
