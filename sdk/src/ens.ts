import {
  bytesToHex,
  decodeAbiParameters,
  decodeFunctionResult,
  encodeAbiParameters,
  encodeFunctionData,
  hexToBytes,
  stringToBytes,
  type Address,
  type Hex,
  type PublicClient,
} from "viem";
import { namehash } from "viem/ens";
import { recordsAbi, universalResolverAbi } from "./abis";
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

export function dnsEncode(name: string): Hex {
  const out: number[] = [];
  for (const label of name.split(".").filter(Boolean)) {
    const b = stringToBytes(label);
    if (b.length > 255) throw new Error(`label too long: ${label}`);
    out.push(b.length, ...b);
  }
  out.push(0);
  return bytesToHex(Uint8Array.from(out));
}

export function dnsDecode(name: Hex): string {
  const b = hexToBytes(name);
  const labels: string[] = [];
  let i = 0;
  while (i < b.length) {
    const n = b[i];
    if (n === 0 || i + 1 + n > b.length) break;
    labels.push(new TextDecoder().decode(b.slice(i + 1, i + 1 + n)));
    i += 1 + n;
  }
  return labels.join(".");
}

async function resolve(client: PublicClient, d: Deployment, name: string, data: Hex) {
  const [r, resolver] = await client.readContract({
    address: d.sepolia.ens.universalResolver,
    abi: universalResolverAbi,
    functionName: "resolve",
    args: [dnsEncode(name), data],
  });
  return { r, resolver };
}

export async function ensText(client: PublicClient, d: Deployment, name: string, key: string) {
  try {
    const data = encodeFunctionData({ abi: recordsAbi, functionName: "text", args: [namehash(name), key] });
    const { r } = await resolve(client, d, name, data);
    return decodeFunctionResult({ abi: recordsAbi, functionName: "text", data: r });
  } catch {
    return null;
  }
}

export async function ensData(client: PublicClient, d: Deployment, name: string, key: string) {
  try {
    const data = encodeFunctionData({ abi: recordsAbi, functionName: "data", args: [namehash(name), key] });
    const { r } = await resolve(client, d, name, data);
    return decodeFunctionResult({ abi: recordsAbi, functionName: "data", data: r });
  } catch {
    return null;
  }
}

export async function ensAddr(client: PublicClient, d: Deployment, name: string) {
  try {
    const data = encodeFunctionData({ abi: recordsAbi, functionName: "addr", args: [namehash(name)] });
    const { r, resolver } = await resolve(client, d, name, data);
    return { addr: decodeFunctionResult({ abi: recordsAbi, functionName: "addr", data: r }) as Address, resolver };
  } catch {
    return null;
  }
}

export async function ensMandate(client: PublicClient, d: Deployment, name: string) {
  const data = await ensData(client, d, name, MANDATE);
  if (!data || data === "0x") return null;
  try {
    return decodeMandate(data);
  } catch {
    return null;
  }
}

export async function ensAppetite(client: PublicClient, d: Deployment, name: string) {
  const data = await ensData(client, d, name, APPETITE);
  if (!data || data === "0x") return null;
  try {
    return decodeAppetite(data);
  } catch {
    return null;
  }
}
