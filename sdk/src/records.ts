import { decodeAbiParameters, encodeAbiParameters, type Hex, type PublicClient } from "viem";
import { arenaRecordsAbi } from "./abis";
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

type Reader = Pick<PublicClient, "readContract">;

const records = (d: Deployment) => ({ address: d.records, abi: arenaRecordsAbi }) as const;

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
