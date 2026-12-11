import { defineChain, type Address, type Hex } from "viem";
import { baseSepolia } from "viem/chains";
import baseSepoliaJson from "../../deployments/base-sepolia.json";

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

export type Ref = {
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
  records: Address;
  lpRecords?: Address;
  params: ArenaParams;
  poolId: Hex;
  poolKey: PoolKey;
  poolSwapTest: Address;
  scorer: Address;
  tokens: { currency0: Address; currency1: Address };
  pools?: { label: string; fee: number; tickSpacing: number }[];
  ref: Ref;
};

export const ref: Ref = { erc8004: baseSepoliaJson.erc8004, uniswap: baseSepoliaJson.uniswap } as Ref;

export { baseSepolia };

export const FORK_CHAIN_ID = 9984532;
export const FORK_RPC = "http://127.0.0.1:8545";

const int = (v: unknown) => Number(v);

export function loadDeployment(json: any, ext: Ref = ref): Deployment {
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
    ref: { erc8004: json.erc8004 ?? ext.erc8004, uniswap: json.uniswap ?? ext.uniswap },
  };
}

export function makeForkChain(rpc: string = FORK_RPC, id: number = FORK_CHAIN_ID, name = "Colosseo Fork") {
  return defineChain({
    id,
    name,
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
    rpcUrls: { default: { http: [rpc] } },
    contracts: { multicall3: { address: "0xcA11bde05977b3631167028862bE2a173976CA11" } },
    testnet: true,
  });
}

export const forkChain = makeForkChain();

export const chainOf = (d: Deployment) =>
  d.chainId === baseSepolia.id
    ? makeForkChain(d.rpc ?? baseSepolia.rpcUrls.default.http[0], d.chainId, baseSepolia.name)
    : makeForkChain(d.rpc ?? FORK_RPC, d.chainId);
