// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {stdJson} from "forge-std/StdJson.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolNestedActionsTest} from "v4-core/src/test/PoolNestedActionsTest.sol";

import {IIdentityRegistry, IReputationRegistry} from "../../src/interfaces/IERC8004.sol";
import {FactoryBase} from "../utils/FactoryBase.sol";

interface IAgentIdentity is IIdentityRegistry {
    function register(string calldata agentURI) external returns (uint256);
    function setAgentWallet(uint256 agentId, address newWallet, uint256 deadline, bytes calldata signature) external;
}

abstract contract ForkBase is FactoryBase {
    using stdJson for string;

    uint256 constant FORK_BLOCK = 70_230_000;

    IAgentIdentity agents;
    IReputationRegistry rep;

    function setUp() public virtual override {
        vm.createSelectFork(
            vm.envOr("BASE_SEPOLIA_RPC_URL", string("https://sepolia.base.org")),
            vm.envOr("BASE_SEPOLIA_FORK_BLOCK", FORK_BLOCK)
        );
        string memory j = vm.readFile(string.concat(vm.projectRoot(), "/deployments/base-sepolia.json"));
        assertEq(block.chainid, j.readUint(".chainId"));
        manager = IPoolManager(j.readAddress(".uniswap.poolManager"));
        swapRouter = new PoolSwapTest(manager);
        modifyLiquidityRouter = new PoolModifyLiquidityTest(manager);
        nestedActionRouter = new PoolNestedActionsTest(manager);
        deployMintAndApprove2Currencies();
        agents = IAgentIdentity(j.readAddress(".erc8004.identity"));
        rep = IReputationRegistry(j.readAddress(".erc8004.reputation"));
        _deployFactory(agents, rep);
        _initPool();
    }
}
