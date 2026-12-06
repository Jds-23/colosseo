import { mintCalls } from "@colosseo/sdk";
import { parseEther } from "viem";
import { deployment } from "../lib/env";
import { admin as cheat, marketRound } from "../lib/market";
import { useTxs } from "../lib/txs";
import { useWallet } from "../lib/wallet";
import { ActionButton } from "./ui";

export function DemoPanel() {
  const { send, task } = useTxs();
  const { address, signer } = useWallet();
  const d = deployment;
  const admin = cheat;
  if (!d) return null;
  const window = d.params.window;

  return (
    <section className="panel panel--demo">
      <div className="panel__head">
        <h3>Backstage</h3>
        <span className="tag tag--blush">Demo</span>
      </div>
      <p className="muted small">{admin ? "Fork cheats. Bend time, move the market." : "Mint test tokens, move the market."}</p>
      <div className="grid2">
        <ActionButton
          className="rp-btn rp-btn--outline rp-btn--sm"
          disabled={!address || !signer}
          tx
          done="Funded"
          busyLabel="Funding…"
          onRun={() => send("Fund your wallet", mintCalls(d, address!, parseEther("1000000")))}
        >
          Fund me
        </ActionButton>
        <ActionButton
          className="rp-btn rp-btn--outline rp-btn--sm"
          busyLabel="Swapping…"
          onRun={() =>
            task("Swap noise", async () => {
              const r = await marketRound({ rounds: admin ? 3 : 1, align: false, seats: [] });
              return `${r.ops.length} sponsored userOps from the market account${admin ? `, +${r.skipped}s` : ""}`;
            })
          }
        >
          Swap noise
        </ActionButton>
        {admin && (
          <>
            <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" busyLabel="Skipping…" onRun={() => task(`Skip ${window}s`, async () => `Block ${(await admin.timeSkip(window)).clock.block}`)}>
              +1 window
            </ActionButton>
            <ActionButton className="rp-btn rp-btn--outline rp-btn--sm" busyLabel="Mining…" onRun={() => task("Mine 10 blocks", async () => `Block ${(await admin.mine(10)).clock.block}`)}>
              Mine 10
            </ActionButton>
          </>
        )}
      </div>
    </section>
  );
}
