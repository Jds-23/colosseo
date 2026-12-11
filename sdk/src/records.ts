import { decodeAbiParameters, encodeAbiParameters, zeroAddress, type Address, type Hex, type PublicClient } from "viem";
import { arenaRecordsAbi, lpRecordsAbi } from "./abis";
import type { Deployment } from "./deployment";

export const STATUS = "colosseo.status";
export const SEAT = "colosseo.seat";
export const SCORE = "colosseo.score";
export const REIGNS = "colosseo.reigns";
export const REIGN_BLOCKS = "colosseo.reignBlocks";
export const SCORED_AT = "colosseo.scoredAt";
export const CONTEXT = "agent-context";
export const MANDATE = "colosseo.mandate";
export const THESIS = "description";
export const AGENT_KEYS = [STATUS, SEAT, SCORE, REIGNS, REIGN_BLOCKS, SCORED_AT, CONTEXT, THESIS] as const;

export type Mandate = {
  minWidth: number;
  maxWidth: number;
  maxTickShift: number;
  maxRebalancesPerEpoch: number;
  minRebalanceInterval: number;
  epochLength: number;
};

const mandateParams = [
  {
    type: "tuple",
    components: [
      { name: "minWidth", type: "int24" },
      { name: "maxWidth", type: "int24" },
      { name: "maxTickShift", type: "int24" },
      { name: "maxRebalancesPerEpoch", type: "uint8" },
      { name: "minRebalanceInterval", type: "uint32" },
      { name: "epochLength", type: "uint32" },
    ],
  },
] as const;

export const encodeMandate = (m: Mandate): Hex => encodeAbiParameters(mandateParams, [m]);

export const decodeMandate = (data: Hex): Mandate => ({ ...decodeAbiParameters(mandateParams, data)[0] });

export const APPETITE = "colosseo.appetite";

export type Appetite = {
  minWidth: number;
  maxWidth: number;
  maxRebalancesPerEpoch: number;
  minReigns: number;
  minMarginBps: number;
  maxStaleBlocks: number;
  maxMovesPerDay: number;
};

const appetiteParams = [
  {
    type: "tuple",
    components: [
      { name: "minWidth", type: "int24" },
      { name: "maxWidth", type: "int24" },
      { name: "maxRebalancesPerEpoch", type: "uint8" },
      { name: "minReigns", type: "uint16" },
      { name: "minMarginBps", type: "uint16" },
      { name: "maxStaleBlocks", type: "uint32" },
      { name: "maxMovesPerDay", type: "uint8" },
    ],
  },
] as const;

export const encodeAppetite = (a: Appetite): Hex => encodeAbiParameters(appetiteParams, [a]);

export const decodeAppetite = (data: Hex): Appetite => ({ ...decodeAbiParameters(appetiteParams, data)[0] });

export const fitsAppetite = (m: Mandate, a: Appetite) =>
  m.minWidth >= a.minWidth && m.maxWidth <= a.maxWidth && m.maxRebalancesPerEpoch <= a.maxRebalancesPerEpoch;

type Reader = Pick<PublicClient, "readContract">;

const records = (d: Deployment) => ({ address: d.records, abi: arenaRecordsAbi }) as const;

const lpRecords = (d: Deployment) => {
  if (!d.lpRecords) throw new Error("deployment has no lpRecords");
  return { address: d.lpRecords, abi: lpRecordsAbi } as const;
};

const decodeOr = <T>(data: Hex | null, decode: (data: Hex) => T) => {
  if (!data || data === "0x") return null;
  try {
    return decode(data);
  } catch {
    return null;
  }
};

export async function agentText(client: Reader, d: Deployment, agentId: bigint, key: string) {
  const v = await client.readContract({ ...records(d), functionName: "text", args: [agentId, key] }).catch(() => null);
  return v || null;
}

export async function agentData(client: Reader, d: Deployment, agentId: bigint, key: string) {
  return client.readContract({ ...records(d), functionName: "data", args: [agentId, key] }).catch(() => null);
}

export async function agentMandate(client: Reader, d: Deployment, agentId: bigint) {
  return decodeOr(await agentData(client, d, agentId, MANDATE), decodeMandate);
}

export async function agentLabel(client: Reader, d: Deployment, agentId: bigint) {
  const v = await client.readContract({ ...records(d), functionName: "labelOf", args: [agentId] });
  return v || null;
}

export async function agentIdByLabel(client: Reader, d: Deployment, label: string) {
  return client.readContract({ ...records(d), functionName: "agentOf", args: [label] }).catch(() => null);
}

export async function crownedAgent(client: Reader, d: Deployment) {
  const [crowned, agentId] = await client.readContract({ ...records(d), functionName: "crown" });
  return crowned ? agentId : null;
}

export async function lpLabel(client: Reader, d: Deployment, lp: Address) {
  if (!d.lpRecords) return null;
  const v = await client.readContract({ ...lpRecords(d), functionName: "labelOf", args: [lp] });
  return v || null;
}

export async function lpByLabel(client: Reader, d: Deployment, label: string) {
  const v = await client.readContract({ ...lpRecords(d), functionName: "lpOf", args: [label] });
  return v === zeroAddress ? null : v;
}

export async function lpAppetite(client: Reader, d: Deployment, lp: Address) {
  if (!d.lpRecords) return null;
  const data = await client.readContract({ ...lpRecords(d), functionName: "data", args: [lp, APPETITE] }).catch(() => null);
  return decodeOr(data, decodeAppetite);
}
