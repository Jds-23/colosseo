import type { Candidate, Deployment } from "@colosseo/sdk";
import { signerToEcdsaValidator } from "@zerodev/ecdsa-validator";
import { deserializePermissionAccount, RATE_LIMIT_POLICY_WITH_RESET_CONTRACT, serializePermissionAccount, toPermissionValidator } from "@zerodev/permissions";
import { CallPolicyVersion, ParamCondition, toCallPolicy, toRateLimitPolicy, toTimestampPolicy } from "@zerodev/permissions/policies";
import { toECDSASigner } from "@zerodev/permissions/signers";
import { createKernelAccount, createKernelAccountClient, getUserOperationGasPrice } from "@zerodev/sdk";
import { getEntryPoint, KERNEL_V3_3 } from "@zerodev/sdk/constants";
import { http, parseAbi, zeroAddress, type Address, type Chain, type Hex, type PublicClient } from "viem";
import { privateKeyToAccount } from "viem/accounts";

export type Curated = {
  owner: Address;
  vaults: Address[];
  tokens: Address[];
  factory: Address;
  poolIds: Hex[];
  maxMovesPerDay: number;
  ttlSeconds: number;
};

export type SessionBackend = {
  publicClient: PublicClient;
  chain: Chain;
  bundler: string;
  paymaster: Parameters<typeof createKernelAccountClient>[0]["paymaster"];
};

const entryPoint = getEntryPoint("0.7");
const kernelVersion = KERNEL_V3_3;
const DAY = 86400;

const uniq = <T extends string>(xs: T[]) => [...new Set(xs.map((x) => x.toLowerCase() as T))].sort();

export function curatedOf(owner: Address, arenas: Deployment[], cs: Candidate[], limits: { maxMovesPerDay: number; ttlSeconds: number }): Curated {
  return {
    owner,
    vaults: uniq([...arenas.map((d) => d.crownVault), ...cs.filter((c) => c.kind === "follow" && c.vault).map((c) => c.vault!)]),
    tokens: uniq(arenas.flatMap((d) => [d.tokens.currency0, d.tokens.currency1]).filter((t) => t !== zeroAddress)),
    factory: arenas[0].factory,
    poolIds: uniq(arenas.map((d) => d.poolId)),
    ...limits,
  };
}

export const curatedKey = (c: Curated) => JSON.stringify([c.owner.toLowerCase(), c.vaults, c.tokens, c.factory.toLowerCase(), c.poolIds, c.maxMovesPerDay]);

const vaultFns = parseAbi([
  "function withdraw(uint256 shares, address to)",
  "function deposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares)",
  "function migrate(uint256 shares, address to, uint256 minSharesOut)",
]);
const approveFn = parseAbi(["function approve(address spender, uint256 amount)"]);
const createFollowFn = parseAbi(["function createFollowVault(bytes32 poolId, uint256 agentId)"]);

export function sessionPolicies(c: Curated, validUntil: number) {
  const curated = { condition: ParamCondition.ONE_OF, value: c.vaults } as const;
  const any = zeroAddress;
  const permissions = [
    { target: any, abi: vaultFns, functionName: "withdraw", args: [null, { condition: ParamCondition.EQUAL, value: c.owner }] } as const,
    { target: any, abi: vaultFns, functionName: "migrate", args: [null, curated, null] } as const,
    { target: any, abi: approveFn, functionName: "approve", args: [curated, null] } as const,
    { target: any, abi: vaultFns, functionName: "deposit", args: [null, null, null] } as const,
    { target: c.factory, abi: createFollowFn, functionName: "createFollowVault", args: [{ condition: ParamCondition.ONE_OF, value: c.poolIds }, null] } as const,
  ];
  return [
    toCallPolicy({ policyVersion: CallPolicyVersion.V0_0_5, permissions }),
    toRateLimitPolicy({ policyAddress: RATE_LIMIT_POLICY_WITH_RESET_CONTRACT, count: c.maxMovesPerDay * 2, interval: DAY }),
    toTimestampPolicy({ validUntil }),
  ];
}

const sessionSigner = (sessionPrivateKey: Hex) => toECDSASigner({ signer: privateKeyToAccount(sessionPrivateKey) });

export async function grantSessionWith(b: SessionBackend, ownerPrivateKey: Hex, sessionPrivateKey: Hex, c: Curated, validUntil: number) {
  const owner = privateKeyToAccount(ownerPrivateKey);
  const regular = await toPermissionValidator(b.publicClient, {
    signer: await sessionSigner(sessionPrivateKey),
    policies: sessionPolicies(c, validUntil),
    entryPoint,
    kernelVersion,
  });
  const sudo = await signerToEcdsaValidator(b.publicClient, { signer: owner, entryPoint, kernelVersion });
  const account = await createKernelAccount(b.publicClient, { eip7702Account: owner, entryPoint, kernelVersion, plugins: { sudo, regular } });
  return serializePermissionAccount(account);
}

export async function createSessionClientWith(b: SessionBackend, approval: string, sessionPrivateKey: Hex) {
  const account = await deserializePermissionAccount(b.publicClient, entryPoint, kernelVersion, approval, await sessionSigner(sessionPrivateKey));
  return createKernelAccountClient({
    account,
    chain: b.chain,
    bundlerTransport: http(b.bundler),
    paymaster: b.paymaster,
    client: b.publicClient,
    userOperation: { estimateFeesPerGas: ({ bundlerClient }) => getUserOperationGasPrice(bundlerClient) },
  });
}

export type SessionClient = Awaited<ReturnType<typeof createSessionClientWith>>;
