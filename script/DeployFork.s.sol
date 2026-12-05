// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/src/test/PoolModifyLiquidityTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {HookMiner} from "v4-periphery/test/shared/HookMiner.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Accountant} from "../src/Accountant.sol";
import {Seat} from "../src/Seat.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {FollowVault} from "../src/FollowVault.sol";
import {Arena} from "../src/Arena.sol";
import {Scorer} from "../src/Scorer.sol";
import {ArenaFactory} from "../src/ArenaFactory.sol";
import {ArenaNamer} from "../src/ArenaNamer.sol";
import {IPermissionedRegistry, IVerifiableFactory, RegistryRoles} from "../src/interfaces/IENSv2.sol";
import {IIdentityRegistry, IReputationRegistry} from "../src/interfaces/IERC8004.sol";
import {DnsName} from "../src/libraries/DnsName.sol";
import {HookParams} from "../test/utils/HookParams.sol";

interface IEthRegistry {
    function findExpiry(string calldata label) external view returns (uint64);
}

contract DeployFork is Script {
    using stdJson for string;
    using PoolIdLibrary for PoolKey;

    uint16 constant M_BPS = 10;
    uint256 constant S = 1e19;
    uint8 constant K = 3;
    uint160 constant SQRT_PRICE_1_1 = 79228162514264337593543950336;

    string j;
    address deployer;
    IPoolManager manager;
    Currency currency0;
    Currency currency1;
    ColosseoHook hook;
    ArenaFactory factory;
    PoolSwapTest swapRouter;
    PoolModifyLiquidityTest modifyLiquidityRouter;
    PoolKey key;
    Arena arena;
    CrownVault crownVault;
    Scorer scorer;
    string label;
    uint32 W;
    uint32 N;
    uint32 R_MIN;
    uint256 deployBlock;

    function run() external {
        j = vm.readFile(string.concat(vm.projectRoot(), "/deployments/sepolia.json"));
        manager = IPoolManager(j.readAddress(".uniswap.poolManager"));
        label = vm.envOr("ARENA_LABEL", string("eth-usdc"));
        W = uint32(vm.envOr("DEMO_WINDOW", uint256(HookParams.WINDOW_LOW)));
        N = 3 * W;
        R_MIN = W / 5 < 12 ? 12 : W / 5;
        uint256 pk = vm.envUint("PRIVATE_KEY");
        deployer = vm.addr(pk);
        deployBlock = block.number;
        vm.startBroadcast(pk);
        _tokens();
        _deploy();
        IPermissionedRegistry(j.readAddress(".ens.colosseoRegistry"))
            .grantRootRoles(RegistryRoles.REGISTRAR, address(factory));
        _pool();
        (arena, crownVault, scorer) = factory.createArena(key, _params(), W, 50, 50, label);
        vm.stopBroadcast();
        _write();
    }

    function _tokens() internal {
        MockERC20 a = new MockERC20("Test0", "TST0", 18);
        MockERC20 b = new MockERC20("Test1", "TST1", 18);
        a.mint(deployer, 2 ** 255);
        b.mint(deployer, 2 ** 255);
        (currency0, currency1) = address(a) < address(b)
            ? (Currency.wrap(address(a)), Currency.wrap(address(b)))
            : (Currency.wrap(address(b)), Currency.wrap(address(a)));
    }

    function _deploy() internal {
        ArenaNamer namerImpl = new ArenaNamer(
            IVerifiableFactory(j.readAddress(".ens.verifiableFactory")),
            j.readAddress(".ens.permissionedResolverImpl"),
            IIdentityRegistry(j.readAddress(".erc8004.identity")),
            IEthRegistry(j.readAddress(".ens.ethRegistry")).findExpiry("colosseo")
        );
        address predicted = vm.computeCreateAddress(deployer, vm.getNonce(deployer) + 7);
        bytes memory args = abi.encode(manager, W, HookParams.WINDOW_HIGH, HookParams.MIN_HOLD_FLOOR, predicted);
        (address target, bytes32 salt) = HookMiner.find(
            j.readAddress(".uniswap.create2Deployer"), HookParams.FLAGS, type(ColosseoHook).creationCode, args
        );
        hook = new ColosseoHook{salt: salt}(manager, W, HookParams.WINDOW_HIGH, HookParams.MIN_HOLD_FLOOR, predicted);
        require(address(hook) == target, "hook");
        Accountant acc = new Accountant(manager, hook);
        Seat seatImpl = new Seat(manager, hook, acc);
        Arena arenaImpl = new Arena(
            manager,
            hook,
            seatImpl,
            IIdentityRegistry(j.readAddress(".erc8004.identity")),
            IReputationRegistry(j.readAddress(".erc8004.reputation"))
        );
        CrownVault cvImpl = new CrownVault(manager, hook, acc);
        FollowVault fvImpl = new FollowVault(manager, hook, acc);
        Scorer scorerImpl = new Scorer(hook);
        factory = new ArenaFactory(arenaImpl, cvImpl, fvImpl, scorerImpl, _ens(namerImpl));
        require(address(factory) == predicted, "factory");
    }

    function _ens(ArenaNamer namerImpl) internal view returns (ArenaFactory.Ens memory) {
        return ArenaFactory.Ens({
            parent: IPermissionedRegistry(j.readAddress(".ens.colosseoRegistry")),
            proxyFactory: IVerifiableFactory(j.readAddress(".ens.verifiableFactory")),
            registryImpl: j.readAddress(".ens.userRegistryImpl"),
            resolverImpl: j.readAddress(".ens.permissionedResolverImpl"),
            namerImpl: namerImpl,
            parentName: DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00")),
            expiry: IEthRegistry(j.readAddress(".ens.ethRegistry")).findExpiry("colosseo"),
            identity: IIdentityRegistry(j.readAddress(".erc8004.identity")),
            reputation: IReputationRegistry(j.readAddress(".erc8004.reputation"))
        });
    }

    function _pool() internal {
        swapRouter = new PoolSwapTest(manager);
        modifyLiquidityRouter = new PoolModifyLiquidityTest(manager);
        key = PoolKey(currency0, currency1, 500, 10, IHooks(address(hook)));
        manager.initialize(key, SQRT_PRICE_1_1);
        MockERC20(Currency.unwrap(currency0)).approve(address(modifyLiquidityRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(modifyLiquidityRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );
    }

    function _params() internal view returns (Arena.Params memory) {
        return Arena.Params({
            seatSize: S,
            maxSeats: K,
            window: N,
            minAge: N,
            minReign: R_MIN,
            marginBps: M_BPS,
            minHalfWidth: 100,
            perfBps: 2000
        });
    }

    function _write() internal {
        string memory o = "tokens";
        vm.serializeAddress(o, "currency0", Currency.unwrap(currency0));
        string memory tokens = vm.serializeAddress(o, "currency1", Currency.unwrap(currency1));

        o = "poolKey";
        vm.serializeAddress(o, "currency0", Currency.unwrap(key.currency0));
        vm.serializeAddress(o, "currency1", Currency.unwrap(key.currency1));
        vm.serializeUint(o, "fee", key.fee);
        vm.serializeInt(o, "tickSpacing", key.tickSpacing);
        string memory pk = vm.serializeAddress(o, "hooks", address(key.hooks));

        Arena.Params memory p = _params();
        o = "params";
        vm.serializeUint(o, "seatSize", p.seatSize);
        vm.serializeUint(o, "maxSeats", p.maxSeats);
        vm.serializeUint(o, "window", p.window);
        vm.serializeUint(o, "minAge", p.minAge);
        vm.serializeUint(o, "minReign", p.minReign);
        vm.serializeUint(o, "marginBps", p.marginBps);
        vm.serializeInt(o, "minHalfWidth", p.minHalfWidth);
        vm.serializeUint(o, "perfBps", p.perfBps);
        string memory params = vm.serializeUint(o, "scoreWindow", W);

        o = "root";
        vm.serializeJson(o, j);
        vm.serializeUint(o, "chainId", block.chainid);
        vm.serializeUint(o, "deployBlock", deployBlock);
        vm.serializeAddress(o, "deployer", deployer);
        vm.serializeString(o, "tokens", tokens);
        vm.serializeAddress(o, "hook", address(hook));
        vm.serializeString(o, "poolKey", pk);
        vm.serializeBytes32(o, "poolId", PoolId.unwrap(key.toId()));
        vm.serializeAddress(o, "poolSwapTest", address(swapRouter));
        vm.serializeAddress(o, "modifyLiquidityTest", address(modifyLiquidityRouter));
        vm.serializeAddress(o, "factory", address(factory));
        vm.serializeAddress(o, "arena", address(arena));
        vm.serializeAddress(o, "crownVault", address(crownVault));
        vm.serializeAddress(o, "scorer", address(scorer));
        vm.serializeAddress(o, "namer", address(factory.namerOf(address(arena))));
        vm.serializeString(o, "arenaLabel", label);
        string memory out = vm.serializeString(o, "params", params);
        vm.writeJson(out, string.concat(vm.projectRoot(), "/", vm.envOr("DEPLOY_OUT", string("deployments/fork.json"))));
    }
}
