import { position } from "@colosseo/sdk";
import { useQueries } from "@tanstack/react-query";
import type { Address } from "viem";
import { publicClient as client } from "../lib/env";
import { tokens } from "../lib/format";
import { useBalances, useBoard, useCrownVault, useFollowVaults } from "../lib/queries";
import { useWallet } from "../lib/wallet";

export function Portfolio() {
  const { address } = useWallet();
  const bal = useBalances(address);
  const crown = useCrownVault();
  const board = useBoard();
  const ids = (board.data ?? []).flatMap((r) => (r.agentId === null ? [] : [r.agentId]));
  const follow = useFollowVaults(ids);
  const nameOf = (id: bigint) => board.data?.find((r) => r.agentId === id)?.name?.split(".")[0] ?? `Agent #${id}`;

  const vaults: { vault: Address; name: string }[] = [
    ...(crown.data ? [{ vault: crown.data.vault, name: "Crown" }] : []),
    ...(follow.data ?? []).map((v) => ({ vault: v.vault, name: nameOf(v.agentId) })),
  ];
  const positions = useQueries({
    queries: vaults.map((v) => ({
      queryKey: ["position", v.vault, address],
      queryFn: () => position(client, v.vault, address!),
      enabled: !!address,
    })),
  });
  const held = vaults.flatMap((v, i) => {
    const p = positions[i].data;
    return p && p.shares > 0n ? [{ ...v, ...p }] : [];
  });
  const total = held.reduce((s, p) => s + p.value, 0n);
  const idle = bal.data && (bal.data.token0 > 0n || bal.data.token1 > 0n);

  return (
    <section className="panel portfolio">
      <div className="panel__head">
        <h3>Your portfolio</h3>
        {held.length > 0 && <span className="portfolio__total">{tokens(total, 2)}</span>}
      </div>
      {!address ? (
        <p className="muted small">Connect a wallet to see your positions.</p>
      ) : (
        <>
          {held.length === 0 ? (
            <p className="muted small">No positions yet.</p>
          ) : (
            <ul className="portfolio__list">
              {held.map((p) => (
                <li key={p.vault} className="portfolio__row">
                  <span className="portfolio__name">{p.name}</span>
                  <span className="portfolio__pct muted">{pct(p.shares, p.totalSupply)}</span>
                  <span className="portfolio__value">{tokens(p.value, 2)}</span>
                </li>
              ))}
            </ul>
          )}
          {idle && (
            <dl className="kv">
              <dt>Idle token0</dt>
              <dd>{tokens(bal.data?.token0, 2)}</dd>
              <dt>Idle token1</dt>
              <dd>{tokens(bal.data?.token1, 2)}</dd>
            </dl>
          )}
        </>
      )}
    </section>
  );
}

function pct(shares: bigint, supply: bigint) {
  if (supply === 0n) return "–";
  const n = Number((shares * 1_000_000n) / supply) / 10_000;
  return `${n.toLocaleString("en-US", { maximumFractionDigits: n < 1 ? 2 : 1 })}%`;
}
