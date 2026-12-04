// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ColosseoHook} from "../../src/ColosseoHook.sol";
import {Accountant} from "../../src/Accountant.sol";
import {Seat} from "../../src/Seat.sol";
import {CrownVault} from "../../src/CrownVault.sol";
import {Arena} from "../../src/Arena.sol";
import {Scorer, IValued} from "../../src/Scorer.sol";
import {HookParams} from "./HookParams.sol";
import {VaultClone} from "./VaultClone.sol";
import {MockGate} from "./MockGate.sol";
import {ArenaHarness} from "./ArenaHarness.sol";
import {MockAgentDirectory} from "./MockAgentDirectory.sol";
import {MockIdentity, MockReputation} from "./MockERC8004.sol";
import {IArenaNamer} from "../../src/interfaces/IArenaNamer.sol";

abstract contract ArenaBase is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    ColosseoHook hook;
    MockGate gate;
    MockAgentDirectory directory;
    IArenaNamer namer;
    MockIdentity identity;
    MockReputation reputation;
    ArenaHarness arena;
    CrownVault vault;
    Scorer scorer;
    PoolId id;
    Accountant acc;
    ArenaHarness arenaImpl;
    CrownVault cvImpl;
    Scorer scorerImpl;
    uint32 constant W = HookParams.WINDOW_LOW;
    uint32 constant N = 3 * W;
    uint32 constant R_MIN = 120;
    uint16 constant M_BPS = 10;
    uint256 constant S = 1e20;
    uint8 constant K = 3;
    address constant A = address(0xA);
    address constant B = address(0xB);
    address constant C = address(0xC);
    address constant D = address(0xD);
    address constant ALICE = address(0xA11CE);

    SwapParams none;

    function setUp() public virtual {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        address target = address(HookParams.FLAGS ^ (0x4444 << 144));
        gate = new MockGate(ColosseoHook(target));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager, address(gate)), target);
        hook = ColosseoHook(target);
        gate.setRegistrar(address(this), true);
        vm.warp(1_700_000_123);
        (key,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        id = key.toId();
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );
        acc = new Accountant(manager, hook);
        arenaImpl = new ArenaHarness(manager, hook, new Seat(manager, hook, acc));
        cvImpl = new CrownVault(manager, hook, acc);
        scorerImpl = new Scorer(hook);
        directory = new MockAgentDirectory();
        namer = directory;
        identity = new MockIdentity();
        reputation = new MockReputation(identity);
        _deploy(K);
    }

    function _deploy(uint8 k) internal {
        arena = ArenaHarness(LibClone.clone(address(arenaImpl)));
        vault = CrownVault(LibClone.clone(address(cvImpl), VaultClone.args(key, address(arena), 2000, 50, 50)));
        vault.initialize(TickMath.minUsableTick(key.tickSpacing), TickMath.maxUsableTick(key.tickSpacing));
        gate.setRegistrar(address(vault), true);
        scorer = Scorer(LibClone.clone(address(scorerImpl)));
        scorer.initialize(address(arena), key, IValued(address(vault)), S, W, N);
        arena.initialize(
            key,
            vault,
            gate,
            scorer,
            Arena.Params({
                seatSize: S,
                maxSeats: k,
                window: N,
                minAge: N,
                minReign: R_MIN,
                marginBps: M_BPS,
                minHalfWidth: 100,
                perfBps: 2000
            }),
            namer,
            identity,
            reputation
        );
        _fund(ALICE, address(vault));
        vm.prank(ALICE);
        vault.deposit(1e20, 1e20, 0);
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

    function _open(address who, int24 lo, int24 hi) internal returns (Seat s) {
        _fund(who, address(arena));
        vm.prank(who);
        s = Seat(arena.openSeat(lo, hi, 1e20, 1e20, 0));
    }

    function _openAgent(address who, uint256 agentId, int24 lo, int24 hi) internal returns (Seat s) {
        identity.set(agentId, who, address(0));
        _fund(who, address(arena));
        vm.prank(who);
        s = Seat(arena.openAgentSeat(agentId, string.concat("agent", vm.toString(agentId)), lo, hi, 1e20, 1e20, 0));
    }

    function _step(uint32 dt) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        hook.touch(key);
    }

    function _noise(uint256 rounds, int256 amt) internal {
        for (uint256 i; i < rounds; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + W / rounds);
            swap(key, true, -amt, "");
            swap(key, false, amt, "");
        }
    }

    function _pokeAll(Seat[] memory ss) internal {
        for (uint256 i; i < ss.length; i++) {
            scorer.poke(address(ss[i]));
        }
    }

    function _slots(Seat[] memory ss, uint256 n, int256 amt) internal {
        for (uint256 i; i < n; i++) {
            _noise(10, amt);
            _pokeAll(ss);
        }
    }

    function _align() internal {
        (uint160 h,) = hook.closeState(id);
        (uint160 s,,,) = manager.getSlot0(id);
        if (s == h) return;
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: s > h, amountSpecified: -1e30, sqrtPriceLimitX96: h}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _swapParams(bool zeroForOne, int256 amt) internal pure returns (SwapParams memory) {
        return SwapParams(zeroForOne, amt, zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT);
    }

    function _two(Seat a, Seat b) internal pure returns (Seat[] memory ss) {
        ss = new Seat[](2);
        ss[0] = a;
        ss[1] = b;
    }

    function _one(Seat a) internal pure returns (Seat[] memory ss) {
        ss = new Seat[](1);
        ss[0] = a;
    }

    function _i(Seat s) internal view returns (int256 i) {
        (i,,,,,,,,) = scorer.books(address(s));
    }
}
