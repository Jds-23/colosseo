import { defineChain, type Address, type Hex } from "viem";
import sepoliaJson from "../../deployments/sepolia.json";

export type PoolKey = {
  currency0: Address;
  currency1: Address;
  fee: number;
  tickSpacing: number;
  hooks: Address;
};

export type ArenaParams = {
  seatSize: bigint;
  maxSeats: number;
  window: number;
  minAge: number;
  minReign: number;
  marginBps: number;
  minHalfWidth: number;
  perfBps: number;
  scoreWindow?: number;
};

export type Sepolia = {
  chainId: number;
  ens: { universalResolver: Address } & Record<string, Address>;
  erc8004: { identity: Address; reputation: Address } & Record<string, Address>;
  uniswap: { poolManager: Address; stateView: Address } & Record<string, Address>;
};

export type Deployment = {
  chainId: number;
  rpc?: string;
  deployBlock?: bigint;
  deployer?: Address;
  arena: Address;
  arenaLabel: string;
  crownVault: Address;
  factory: Address;
  hook: Address;
  modifyLiquidityTest?: Address;
  namer: Address;
  lpNamer?: Address;
  params: ArenaParams;
  poolId: Hex;
  poolKey: PoolKey;
  poolSwapTest: Address;
  scorer: Address;
  tokens: { currency0: Address; currency1: Address };
  pools?: { label: string; fee: number; tickSpacing: number }[];
  sepolia: Sepolia;
};

export const sepolia = sepoliaJson as Sepolia;

export const FORK_CHAIN_ID = 99911155111;
export const FORK_RPC = "http://127.0.0.1:8545";

const int = (v: unknown) => Number(v);

export function loadDeployment(json: any, ext: Sepolia = sepolia): Deployment {
  const p = json.params ?? {};
  return {
    ...json,
    chainId: int(json.chainId),
    deployBlock: json.deployBlock == null ? undefined : BigInt(json.deployBlock),
    poolKey: { ...json.poolKey, fee: int(json.poolKey.fee), tickSpacing: int(json.poolKey.tickSpacing) },
    params: {
      seatSize: BigInt(p.seatSize ?? 0),
      maxSeats: int(p.maxSeats),
      window: int(p.window),
      minAge: int(p.minAge),
      minReign: int(p.minReign),
      marginBps: int(p.marginBps),
      minHalfWidth: int(p.minHalfWidth),
      perfBps: int(p.perfBps),
      scoreWindow: p.scoreWindow == null ? undefined : int(p.scoreWindow),
    },
    sepolia: json.sepolia ?? ext,
  };
}

export function makeForkChain(rpc: string = FORK_RPC, id: number = FORK_CHAIN_ID) {
  return defineChain({
    id,
    name: "Colosseo Fork",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
    rpcUrls: { default: { http: [rpc] } },
    contracts: { multicall3: { address: "0xcA11bde05977b3631167028862bE2a173976CA11" } },
    testnet: true,
  });
}

export const forkChain = makeForkChain();

export const chainOf = (d: Deployment) => makeForkChain(d.rpc ?? FORK_RPC, d.chainId);

export const arenaName = (d: Deployment) => `${d.arenaLabel}.colosseo.eth`;
export const agentName = (d: Deployment, label: string) => `${label}.${arenaName(d)}`;
export const crownName = (d: Deployment) => agentName(d, "crown");
export const lpName = (label: string) => `${label}.lp.colosseo.eth`;
