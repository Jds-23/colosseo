import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { parseAbi, type Abi } from "viem";

const out = resolve(process.argv[2] ?? process.env.COLOSSEO_OUT ?? "../out");

const artifacts: [string, string, string][] = [
  ["arenaAbi", "Arena.sol", "Arena"],
  ["arenaFactoryAbi", "ArenaFactory.sol", "ArenaFactory"],
  ["arenaRecordsAbi", "ArenaRecords.sol", "ArenaRecords"],
  ["lpRecordsAbi", "LpRecords.sol", "LpRecords"],
  ["accountantAbi", "Accountant.sol", "Accountant"],
  ["scorerAbi", "Scorer.sol", "Scorer"],
  ["seatAbi", "Seat.sol", "Seat"],
  ["crownVaultAbi", "CrownVault.sol", "CrownVault"],
  ["followVaultAbi", "FollowVault.sol", "FollowVault"],
  ["vaultAbi", "Vault.sol", "Vault"],
  ["colosseoHookAbi", "ColosseoHook.sol", "ColosseoHook"],
  ["mockErc20Abi", "MockERC20.sol", "MockERC20"],
  ["poolSwapTestAbi", "PoolSwapTest.sol", "PoolSwapTest"],
  ["modifyLiquidityTestAbi", "PoolModifyLiquidityTest.sol", "PoolModifyLiquidityTest"],
  ["identityRegistryAbi", "IERC8004.sol", "IIdentityRegistry"],
  ["reputationRegistryAbi", "IERC8004.sol", "IReputationRegistry"],
];

const extra: Record<string, Abi> = {
  identityRegistryAbi: parseAbi([
    "function register(string agentURI) returns (uint256 agentId)",
    "event Transfer(address indexed from, address indexed to, uint256 indexed tokenId)",
  ]),
};

const handwritten: [string, Abi][] = [
  [
    "poolManagerAbi",
    parseAbi([
      "struct PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }",
      "function initialize(PoolKey key, uint160 sqrtPriceX96) returns (int24 tick)",
    ]),
  ],
  [
    "stateViewAbi",
    parseAbi([
      "function getSlot0(bytes32 poolId) view returns (uint160 sqrtPriceX96, int24 tick, uint24 protocolFee, uint24 lpFee)",
      "function getLiquidity(bytes32 poolId) view returns (uint128 liquidity)",
    ]),
  ],
];

const load = (file: string, name: string): Abi =>
  JSON.parse(readFileSync(resolve(out, file, `${name}.json`), "utf8")).abi;

const entries: [string, Abi][] = [
  ...artifacts.map(([id, file, name]): [string, Abi] => [id, [...load(file, name), ...(extra[id] ?? [])]]),
  ...handwritten,
];

const body = entries
  .map(([id, abi]) => `export const ${id} = ${JSON.stringify(abi, null, 2)} as const;\n`)
  .join("\n");

writeFileSync(resolve("src/abis.ts"), body);
console.log(`wrote ${entries.length} abis from ${out}`);
