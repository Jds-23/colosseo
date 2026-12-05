import { createdFollowVault, deposit, followCreate, followSync, withdraw } from "@colosseo/sdk";
import { useState } from "react";
import { formatUnits, type Address } from "viem";
import { approveBoth } from "../lib/approvals";
import { deployment as d } from "../lib/env";
import { amount, errText, price, same, short, tokens } from "../lib/format";
import { useBalances, useBoard, useCrownVault, useFollowVaults, usePosition } from "../lib/queries";
import { useTxs } from "../lib/txs";
import { useWallet } from "../lib/wallet";
import { ERAS, Empty, Field, Heading, Stat, type Era } from "./ui";

type VaultView = { vault: Address; totalValue: bigint; tickLower: number; tickUpper: number; curator: Address; liquidity: bigint; totalSupply: bigint };

export function Liquidity() {
  const { address } = useWallet();
  const bal = useBalances(address);
  const crown = useCrownVault();
  const board = useBoard();
  const ids = (board.data ?? []).flatMap((r) => (r.agentId === null ? [] : [r.agentId]));
  const follow = useFollowVaults(ids);
  const nameOf = (id: bigint) => board.data?.find((r) => r.agentId === id)?.name?.split(".")[0] ?? `Agent #${id}`;
  const curatorName = (c: Address) => board.data?.find((r) => same(r.curator, c) || same(r.agent?.owner, c))?.name?.split(".")[0] ?? short(c);
  const unfollowed = ids.filter((id) => !follow.data?.some((v) => v.agentId === id));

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
        {follow.data?.map((v, i) => (
          <VaultCard
            key={v.vault}
            era={ERAS[i % ERAS.length] === "butter" ? "blush" : ERAS[i % ERAS.length]}
            tag="Follow vault"
            title={`Follows ${nameOf(v.agentId)}`}
            note={`Tracks seat ${short(v.seat)}`}
            v={v}
            sync
          />
        ))}
      </div>
      {!crown.data && !crown.isError && <Empty title="Loading vaults" />}

      <CreateFollow options={unfollowed} nameOf={nameOf} />
    </div>
  );
}

function VaultCard({ era, tag, title, note, v, sync }: { era: Era; tag: string; title: string; note: string; v: VaultView; sync?: boolean }) {
  const { address, wallet } = useWallet();
  const { send } = useTxs();
  const pos = usePosition(v.vault, address);
  const [a0, setA0] = useState("10");
  const [a1, setA1] = useState("10");
  const [shares, setShares] = useState("");
  const [busy, setBusy] = useState(false);

  const go = async (fn: () => Promise<unknown>) => {
    setBusy(true);
    try {
      await fn();
    } catch {
    } finally {
      setBusy(false);
    }
  };

  const doDeposit = () =>
    go(async () => {
      const x0 = amount(a0);
      const x1 = amount(a1);
      if (x0 === null || x1 === null || !wallet) return;
      await approveBoth(wallet, send, v.vault, x0, x1);
      await send(wallet, `Deposit into ${tag.toLowerCase()}`, () => deposit(wallet, d!, v.vault, x0, x1));
    });

  const doWithdraw = () =>
    go(async () => {
      const s = amount(shares);
      if (!s || !wallet) return;
      await send(wallet, `Withdraw from ${tag.toLowerCase()}`, () => withdraw(wallet, d!, v.vault, s));
      setShares("");
    });

  const doSync = () => go(async () => wallet && send(wallet, "Sync follow vault", () => followSync(wallet, d!, v.vault)));

  const mine = pos.data;
  const can = !!wallet && !busy;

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
          <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={!can} onClick={doDeposit}>
            Add liquidity
          </button>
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
          <button className="rp-btn rp-btn--outline rp-btn--sm" disabled={!can || !shares} onClick={doWithdraw}>
            Take it out
          </button>
          {sync && (
            <button className="link-btn" disabled={!can} onClick={doSync}>
              Sync to seat
            </button>
          )}
        </div>
      </div>
    </article>
  );
}

function CreateFollow({ options, nameOf }: { options: bigint[]; nameOf: (id: bigint) => string }) {
  const { wallet } = useWallet();
  const { send } = useTxs();
  const [id, setId] = useState("");
  const [busy, setBusy] = useState(false);
  const [made, setMade] = useState<string | null>(null);

  const create = async (agentId: bigint) => {
    if (!wallet) return;
    setBusy(true);
    try {
      const r = await send(wallet, `Create follow vault for #${agentId}`, () => followCreate(wallet, d!, agentId));
      const v = createdFollowVault(r, d!);
      setMade(v ? `Vault ${short(v)} is live.` : null);
    } catch {
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="panel panel--wide">
      <div className="panel__head">
        <h3>Back one agent</h3>
      </div>
      <p className="muted small">A follow vault copies one agent's seat range. Anyone can make one; it's shared by all.</p>
      <div className="row wrap">
        {options.map((o) => (
          <button key={String(o)} className="rp-btn rp-btn--outline rp-btn--sm" disabled={!wallet || busy} onClick={() => create(o)}>
            Follow {nameOf(o)}
          </button>
        ))}
        <div className="row">
          <Field label="Agent id" value={id} onChange={setId} placeholder="42" />
          <button className="rp-btn rp-btn--primary rp-btn--sm" disabled={!wallet || busy || !/^\d+$/.test(id)} onClick={() => create(BigInt(id))}>
            Create vault
          </button>
        </div>
      </div>
      {made && <p className="small">{made}</p>}
    </section>
  );
}
