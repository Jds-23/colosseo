import { leaderboard, position } from "@colosseo/sdk";
import { useQueries, useQuery } from "@tanstack/react-query";
import type { Address } from "viem";
import { publicClient as client } from "../lib/env";
import { tokens } from "../lib/format";
import { knownVaults, usePools } from "../lib/pools";
import { useBalances } from "../lib/queries";
import { useWallet } from "../lib/wallet";

export function Portfolio() {
  const { address } = useWallet();
  const bal = useBalances(address);
  const pools = usePools();
  const list = useQuery({
    queryKey: ["portfolio-vaults", (pools.data ?? []).map((p) => p.id)],
    enabled: !!pools.data,
    queryFn: async () => {
      const all = pools.data!;
      const per = await Promise.all(
        all.map(async (p) => {
          const rows = await leaderboard(client, p.d);
          const follows = await knownVaults(p.d, rows.flatMap((r) => (r.agentId === null ? [] : [r.agentId])));
          const tag = all.length > 1 ? ` · ${p.label}` : "";
          const nameOf = (id: bigint) => rows.find((r) => r.agentId === id)?.name?.split(".")[0] ?? `Agent #${id}`;
          return [{ vault: p.d.crownVault, name: `Crown${tag}` }, ...follows.map((v) => ({ vault: v.vault, name: `${nameOf(v.agentId)}${tag}` }))];
        }),
      );
      return per.flat();
    },
  });
  const vaults: { vault: Address; name: string }[] = list.data ?? [];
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
