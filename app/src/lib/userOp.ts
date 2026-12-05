import { arenaAbi, arenaFactoryAbi, confirm, crownVaultAbi, followVaultAbi, seatAbi, type Call } from "@colosseo/sdk";
import { decodeErrorResult, zeroAddress, type Hex, type TransactionReceipt } from "viem";
import type { SmartAccountClient } from "./aa";
import type { SessionClient } from "./session";
import { errText } from "./format";
import type { Signer } from "./wallet";

export type UserOpState =
  | { phase: "sending"; attempt: number }
  | { phase: "bundling"; attempt: number; userOpHash: Hex }
  | { phase: "retrying"; attempt: number; error: string }
  | { phase: "confirmed"; userOpHash: Hex; txHash: Hex }
  | { phase: "failed"; error: string; userOpHash?: Hex; txHash?: Hex };

const MAX_RETRIES = 3;
const RETRY_MS = 3000;
const MIN_CALL_GAS = 3_000_000n;
const MAX_CALL_GAS = 14_000_000n;
const MAX_OP_GAS = 16_000_000n;

const callGas = (estimate: bigint, room: bigint) => {
  const max = room < MAX_CALL_GAS ? room : MAX_CALL_GAS;
  const g = estimate * 2n < MIN_CALL_GAS ? MIN_CALL_GAS : estimate * 2n;
  if (g > max) return estimate > max ? estimate : max;
  return g;
};
const RETRYABLE = ["Invalid Smart Account nonce", "Paymaster contract has not been deployed", "simulateValidation", "took too long", "timed out"];
const errorsAbi = [...arenaAbi, ...seatAbi, ...crownVaultAbi, ...followVaultAbi, ...arenaFactoryAbi].filter((x) => x.type === "error");

const retryable = (e: unknown) => {
  const t = `${(e as Error)?.message ?? ""} ${(e as { details?: string })?.details ?? ""} ${String(e)}`.toLowerCase();
  return RETRYABLE.some((m) => t.includes(m.toLowerCase()));
};

export function revertReason(data?: Hex | string) {
  if (!data || data === "0x" || data.length < 10) return "userOp reverted";
  try {
    const x = decodeErrorResult({ abi: errorsAbi, data: data as Hex });
    return `${x.errorName}(${(x.args ?? []).map(String).join(", ")})`;
  } catch {
    return `userOp reverted ${data.slice(0, 10)}`;
  }
}

export class UserOpError extends Error {
  constructor(
    message: string,
    readonly userOpHash?: Hex,
    readonly txHash?: Hex,
  ) {
    super(message);
  }
}

export async function executeUserOp(client: SmartAccountClient | SessionClient, calls: Call[], onState: (s: UserOpState) => void = () => {}) {
  let userOpHash: Hex | undefined;
  for (let attempt = 1; ; attempt++) {
    try {
      onState({ phase: "sending", attempt });
      const callData = await client.account.encodeCalls(calls.map((c) => ({ to: c.to, value: c.value ?? 0n, data: c.data })));
      const gas = await client.estimateUserOperationGas({ callData });
      userOpHash = await client.sendUserOperation({
        callData,
        callGasLimit: callGas(
          gas.callGasLimit,
          MAX_OP_GAS - ((gas.verificationGasLimit + gas.preVerificationGas + (gas.paymasterVerificationGasLimit ?? 0n) + (gas.paymasterPostOpGasLimit ?? 0n)) * 5n) / 4n,
        ),
        verificationGasLimit: gas.verificationGasLimit,
        preVerificationGas: gas.preVerificationGas,
      });
      onState({ phase: "bundling", attempt, userOpHash });
      const r = await client.waitForUserOperationReceipt({ hash: userOpHash });
      const txHash = r.receipt.transactionHash;
      if (!r.success) {
        const error = revertReason(r.reason);
        onState({ phase: "failed", error, userOpHash, txHash });
        throw new UserOpError(error, userOpHash, txHash);
      }
      onState({ phase: "confirmed", userOpHash, txHash });
      return { receipt: { ...r.receipt, logs: r.logs } as TransactionReceipt, userOpHash, sponsored: !!r.paymaster && r.paymaster !== zeroAddress };
    } catch (e) {
      if (e instanceof UserOpError) throw e;
      if (attempt > MAX_RETRIES || !retryable(e)) {
        onState({ phase: "failed", error: errText(e), userOpHash });
        throw e;
      }
      onState({ phase: "retrying", attempt, error: errText(e) });
      await new Promise((r) => setTimeout(r, RETRY_MS));
    }
  }
}

export async function sendCalls(signer: Signer, calls: Call[], onState: (s: UserOpState) => void = () => {}) {
  if (signer.kind === "kernel") return executeUserOp(signer.client, calls, onState);
  const w = signer.wallet;
  const receipts: TransactionReceipt[] = [];
  for (const c of calls) receipts.push(await confirm(w, await w.sendTransaction({ to: c.to, data: c.data, value: c.value ?? 0n })));
  const last = receipts.at(-1)!;
  return { receipt: { ...last, logs: receipts.flatMap((r) => r.logs) }, userOpHash: undefined, sponsored: false };
}
