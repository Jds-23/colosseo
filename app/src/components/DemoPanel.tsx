import { createAdmin } from "@colosseo/sdk";
import { useMemo } from "react";
import { parseEther } from "viem";
import { adminUrl, deployment as d } from "../lib/env";
import { tokens } from "../lib/format";
import { useTxs } from "../lib/txs";
import { useWallet } from "../lib/wallet";

export function DemoPanel() {
  const admin = useMemo(() => (adminUrl && d ? createAdmin(adminUrl, d) : null), []);
  const { task } = useTxs();
  const { address } = useWallet();
  if (!admin || !d) return null;
  const window = d.params.window;

  return (
    <section className="panel panel--demo">
      <div className="panel__head">
        <h3>Backstage</h3>
        <span className="tag tag--blush">Demo</span>
      </div>
      <p className="muted small">VNet cheats. Bend time, move the market.</p>
      <div className="grid2">
        <button
          className="rp-btn rp-btn--outline rp-btn--sm"
          disabled={!address}
          onClick={() =>
            task("Fund your wallet", async () => {
              const r = await admin.fund(address!, parseEther("100"), parseEther("1000000"));
              return `${tokens(r.eth)} ETH, ${tokens(r.token0)} / ${tokens(r.token1)} tokens`;
            })
          }
        >
          Fund me
        </button>
        <button
          className="rp-btn rp-btn--outline rp-btn--sm"
          onClick={() => task(`Skip ${window}s`, async () => `Block ${(await admin.timeSkip(window)).clock.block}`)}
        >
          +1 window
        </button>
        <button
          className="rp-btn rp-btn--outline rp-btn--sm"
          onClick={() => task("Swap noise", async () => `${(await admin.noise(10, parseEther("60"))).rounds} rounds`)}
        >
          Swap noise
        </button>
        <button className="rp-btn rp-btn--outline rp-btn--sm" onClick={() => task("Mine 10 blocks", async () => `Block ${(await admin.mine(10)).clock.block}`)}>
          Mine 10
        </button>
      </div>
    </section>
  );
}
