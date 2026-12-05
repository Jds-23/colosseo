// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {ColosseoHook} from "../../src/ColosseoHook.sol";
import {Accountant} from "../../src/Accountant.sol";
import {Seat} from "../../src/Seat.sol";
import {CrownVault} from "../../src/CrownVault.sol";
import {FollowVault} from "../../src/FollowVault.sol";
import {Arena} from "../../src/Arena.sol";
import {Scorer} from "../../src/Scorer.sol";
import {ArenaFactory} from "../../src/ArenaFactory.sol";
import {HookParams} from "./HookParams.sol";
import {MockIdentity, MockReputation} from "./MockERC8004.sol";
import {ArenaNamer} from "../../src/ArenaNamer.sol";
import {
    IPermissionedRegistry,
    IVerifiableFactory,
    RoleGrant,
    RegistryRoles,
    EACRoles
} from "../../src/interfaces/IENSv2.sol";
import {IExtendedResolver} from "../../src/interfaces/IExtendedResolver.sol";
import {DnsName} from "../../src/libraries/DnsName.sol";
import {MockRegistry} from "./MockRegistry.sol";
import {MockPermissionedResolver} from "./MockPermissionedResolver.sol";
import {MockVerifiableFactory} from "./MockVerifiableFactory.sol";

abstract contract FactoryBase is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    ColosseoHook hook;
    ArenaFactory factory;
    MockIdentity identity;
    MockReputation reputation;
    Arena arenaImpl;
    CrownVault cvImpl;
    FollowVault fvImpl;
    Scorer scorerImpl;
    PoolId id;
    MockRegistry colosseo;
    MockVerifiableFactory proxyFactory;
    bytes colosseoName;

    uint32 constant W = HookParams.WINDOW_LOW;
    uint32 constant N = 3 * W;
    uint32 constant R_MIN = 120;
    uint16 constant M_BPS = 10;
    uint256 constant S = 1e19;
    uint8 constant K = 3;

    function setUp() public virtual {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        identity = new MockIdentity();
        reputation = new MockReputation(identity);
        _deployFactory(_ens());
        colosseo.grantRootRoles(RegistryRoles.REGISTRAR, address(factory));
        vm.warp(1_700_000_123);
        _initPool();
    }

    function _deployFactory(ArenaFactory.Ens memory ens) internal {
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 7);
        address target = address(HookParams.FLAGS ^ (0x4444 << 144));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager, predicted), target);
        hook = ColosseoHook(target);
        Accountant acc = new Accountant(manager, hook);
        Seat seatImpl = new Seat(manager, hook, acc);
        arenaImpl = new Arena(manager, hook, seatImpl, ens.identity, ens.reputation);
        cvImpl = new CrownVault(manager, hook, acc);
        fvImpl = new FollowVault(manager, hook, acc);
        scorerImpl = new Scorer(hook);
        factory = new ArenaFactory(arenaImpl, cvImpl, fvImpl, scorerImpl, ens);
        assertEq(address(factory), predicted);
    }

    function _initPool() internal {
        (key,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        id = key.toId();
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );
    }

    function _params() internal pure returns (Arena.Params memory) {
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

    function _ens() internal returns (ArenaFactory.Ens memory) {
        proxyFactory = new MockVerifiableFactory();
        colosseo = new MockRegistry();
        RoleGrant[] memory g = new RoleGrant[](1);
        g[0] = RoleGrant(address(this), EACRoles.ALL);
        colosseo.initialize(g);
        colosseoName = DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00"));
        address resolverImpl = address(new MockPermissionedResolver());
        return ArenaFactory.Ens({
            parent: IPermissionedRegistry(address(colosseo)),
            proxyFactory: IVerifiableFactory(address(proxyFactory)),
            registryImpl: address(new MockRegistry()),
            resolverImpl: resolverImpl,
            namerImpl: new ArenaNamer(IVerifiableFactory(address(proxyFactory)), resolverImpl, identity, 4_000_000_000),
            parentName: colosseoName,
            expiry: 4_000_000_000,
            identity: identity,
            reputation: reputation
        });
    }

    function _create() internal returns (Arena, CrownVault, Scorer) {
        return _create("eth-usdc");
    }

    function _create(string memory label) internal returns (Arena, CrownVault, Scorer) {
        return factory.createArena(key, _params(), W, 50, 50, label);
    }

    function _name(string memory label, string memory arenaLabel) internal view returns (bytes memory) {
        return DnsName.prepend(label, DnsName.prepend(arenaLabel, colosseoName));
    }

    function _text(address r, bytes memory name, string memory k) internal view returns (string memory) {
        return abi.decode(
            IExtendedResolver(r).resolve(name, abi.encodeWithSignature("text(bytes32,string)", bytes32(0), k)), (string)
        );
    }

    function _addr(address r, bytes memory name) internal view returns (address) {
        return
            abi.decode(
                IExtendedResolver(r).resolve(name, abi.encodeWithSignature("addr(bytes32)", bytes32(0))), (address)
            );
    }

    function _fund(address who, address spender) internal {
        if (MockERC20(Currency.unwrap(currency0)).balanceOf(who) == 0) {
            MockERC20(Currency.unwrap(currency0)).transfer(who, 1e24);
            MockERC20(Currency.unwrap(currency1)).transfer(who, 1e24);
        }
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(spender, type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(spender, type(uint256).max);
        vm.stopPrank();
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return MockERC20(Currency.unwrap(c)).balanceOf(who);
    }

    function _noise(uint256 rounds, int256 amt) internal {
        for (uint256 i; i < rounds; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + W / rounds);
            swap(key, true, -amt, "");
            swap(key, false, amt, "");
        }
    }

    function _moveTo(uint160 sqrtP) internal {
        (uint160 s,,,) = manager.getSlot0(id);
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: s > sqrtP, amountSpecified: -1e30, sqrtPriceLimitX96: sqrtP}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _align() internal {
        (uint160 h,) = hook.closeState(id);
        (uint160 s,,,) = manager.getSlot0(id);
        if (s != h) _moveTo(h);
    }
}
