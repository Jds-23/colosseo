import { alignCalls, createAdmin, mintCalls, mockErc20Abi, noiseCalls, pokeCalls, slot, type Call } from "@colosseo/sdk";
import { parseEther, type Address } from "viem";
import { cheats, createSmartAccountClient, storedKey, type SmartAccountClient } from "./aa";
import { adminUrl, deployment as d, publicClient } from "./env";
import { executeUserOp, type UserOpState } from "./userOp";

export const NOISE = parseEther("60");
const MINT = parseEther("1000000");

export const admin = adminUrl && cheats && d ? createAdmin(adminUrl, d) : null;

let market: Promise<SmartAccountClient> | null = null;
export const marketClient = () => (market ??= createSmartAccountClient(storedKey("colosseo.market")));

async function topUp(me: Address): Promise<Call[]> {
  const bal = await publicClient.readContract({ address: d!.tokens.currency0, abi: mockErc20Abi, functionName: "balanceOf", args: [me] });
  return bal < NOISE * 20n ? mintCalls(d!, me, MINT) : [];
}

export type MarketOp = { label: string; calls: number; userOpHash: `0x${string}`; txHash: `0x${string}` };

export async function marketRound(o: { rounds: number; align: boolean; seats: Address[]; onState?: (s: UserOpState) => void }) {
  const client = await marketClient();
  const ops: MarketOp[] = [];
  const run = async (label: string, calls: Call[]) => {
    if (!calls.length) return;
    const { receipt, userOpHash } = await executeUserOp(client, calls, o.onState);
    ops.push({ label, calls: calls.length, userOpHash, txHash: receipt.transactionHash });
  };
  const step = admin ? (await slot(publicClient, d!)) / BigInt(Math.max(o.rounds, 1)) : 0n;
  for (let i = 0; i < o.rounds; i++) {
    if (admin) await admin.timeSkip(step);
    await run("Swap noise", [...(i === 0 ? await topUp(client.account.address) : []), ...noiseCalls(d!, NOISE)]);
  }
  await run(o.align ? "Align + poke" : "Poke seats", [...(o.align ? await alignCalls(publicClient, d!) : []), ...pokeCalls(d!, o.seats)]);
  return { ops, skipped: step * BigInt(o.rounds) };
}
