// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {stdJson} from "forge-std/StdJson.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolNestedActionsTest} from "v4-core/src/test/PoolNestedActionsTest.sol";

import {ArenaFactory} from "../../src/ArenaFactory.sol";
import {ArenaNamer} from "../../src/ArenaNamer.sol";
import {IPermissionedRegistry, IVerifiableFactory, RegistryRoles} from "../../src/interfaces/IENSv2.sol";
import {IIdentityRegistry, IReputationRegistry} from "../../src/interfaces/IERC8004.sol";
import {DnsName} from "../../src/libraries/DnsName.sol";
import {FactoryBase} from "../utils/FactoryBase.sol";

interface IForkRegistry is IPermissionedRegistry {
    function findOwner(string calldata label) external view returns (address);
    function findExpiry(string calldata label) external view returns (uint64);
    function hasRootRoles(uint256 roleBitmap, address account) external view returns (bool);
}

interface IForkResolver {
    function hasRoles(uint256 resource, uint256 roleBitmap, address account) external view returns (bool);
}

interface IUniversalResolverV2 {
    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory, address);
}

interface IAgentIdentity is IIdentityRegistry {
    function register(string calldata agentURI) external returns (uint256);
    function setAgentWallet(uint256 agentId, address newWallet, uint256 deadline, bytes calldata signature) external;
}

abstract contract ForkBase is FactoryBase {
    using stdJson for string;

    uint256 constant FORK_BLOCK = 12_272_119;

    IForkRegistry ethRegistry;
    IForkRegistry parent;
    IUniversalResolverV2 ur;
    IAgentIdentity agents;
    IReputationRegistry rep;
    address parentOwner;
    uint64 parentExpiry;

    function setUp() public virtual override {
        string memory rpc = vm.envOr("SEPOLIA_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc, vm.envOr("SEPOLIA_FORK_BLOCK", FORK_BLOCK));
        vm.setEvmVersion("amsterdam");
        string memory j = vm.readFile(string.concat(vm.projectRoot(), "/deployments/sepolia.json"));
        manager = IPoolManager(j.readAddress(".uniswap.poolManager"));
        swapRouter = new PoolSwapTest(manager);
        modifyLiquidityRouter = new PoolModifyLiquidityTest(manager);
        nestedActionRouter = new PoolNestedActionsTest(manager);
        deployMintAndApprove2Currencies();
        ethRegistry = IForkRegistry(j.readAddress(".ens.ethRegistry"));
        parent = IForkRegistry(j.readAddress(".ens.colosseoRegistry"));
        ur = IUniversalResolverV2(j.readAddress(".ens.universalResolver"));
        agents = IAgentIdentity(j.readAddress(".erc8004.identity"));
        rep = IReputationRegistry(j.readAddress(".erc8004.reputation"));
        assertEq(ethRegistry.getSubregistry("colosseo"), address(parent));
        parentOwner = ethRegistry.findOwner("colosseo");
        parentExpiry = ethRegistry.findExpiry("colosseo");
        colosseoName = DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00"));
        IVerifiableFactory vf = IVerifiableFactory(j.readAddress(".ens.verifiableFactory"));
        address resolverImpl = j.readAddress(".ens.permissionedResolverImpl");
        _deployFactory(
            ArenaFactory.Ens({
                parent: parent,
                proxyFactory: vf,
                registryImpl: j.readAddress(".ens.userRegistryImpl"),
                resolverImpl: resolverImpl,
                namerImpl: new ArenaNamer(vf, resolverImpl, agents, parentExpiry),
                parentName: colosseoName,
                expiry: parentExpiry,
                identity: agents,
                reputation: rep
            })
        );
        assertTrue(parent.hasRootRoles(RegistryRoles.REGISTRAR << 128, parentOwner));
        vm.prank(parentOwner);
        parent.grantRootRoles(RegistryRoles.REGISTRAR, address(factory));
        _initPool();
    }

    function _urCall(bytes memory name, bytes memory call) internal view returns (bytes memory r, address res) {
        (r, res) = ur.resolve(name, call);
    }

    function _urText(bytes memory name, string memory k) internal view returns (string memory) {
        (bytes memory r,) = _urCall(name, abi.encodeWithSignature("text(bytes32,string)", DnsName.namehash(name), k));
        return abi.decode(r, (string));
    }

    function _urData(bytes memory name, string memory k) internal view returns (bytes memory) {
        (bytes memory r,) = _urCall(name, abi.encodeWithSignature("data(bytes32,string)", DnsName.namehash(name), k));
        return abi.decode(r, (bytes));
    }

    function _urAddr(bytes memory name) internal view returns (address) {
        (bytes memory r,) = _urCall(name, abi.encodeWithSignature("addr(bytes32)", DnsName.namehash(name)));
        return abi.decode(r, (address));
    }

    function _urResolver(bytes memory name) internal view returns (address res) {
        (, res) = _urCall(name, abi.encodeWithSignature("addr(bytes32)", DnsName.namehash(name)));
    }
}
