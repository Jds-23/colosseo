// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Accountant} from "../src/Accountant.sol";
import {Vault} from "../src/Vault.sol";
import {Seat} from "../src/Seat.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {Arena} from "../src/Arena.sol";
import {HookParams} from "./utils/HookParams.sol";
import {VaultClone} from "./utils/VaultClone.sol";
import {MockGate} from "./utils/MockGate.sol";
import {ArenaHarness} from "./utils/ArenaHarness.sol";

contract ArenaTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    ColosseoHook hook;
    MockGate gate;
    ArenaHarness arena;
    CrownVault vault;
    uint32 constant W = HookParams.WINDOW_LOW;
    uint256 constant S = 1e20;
    uint8 constant K = 3;
    address constant A = address(0xA);
    address constant B = address(0xB);
    address constant ALICE = address(0xA11CE);

    SwapParams none;

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        address target = address(HookParams.FLAGS ^ (0x4444 << 144));
        gate = new MockGate(ColosseoHook(target));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager, address(gate)), target);
        hook = ColosseoHook(target);
        gate.setRegistrar(address(this), true);
        vm.warp(1_700_000_123);
        (key,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );

        Accountant acc = new Accountant(manager, hook);
        ArenaHarness impl = new ArenaHarness(manager, hook, new Seat(manager, hook, acc));
        arena = ArenaHarness(LibClone.clone(address(impl)));
        CrownVault cvImpl = new CrownVault(manager, hook, acc);
        vault = CrownVault(LibClone.clone(address(cvImpl), VaultClone.args(key, address(arena), 2000, 50, 50)));
        vault.initialize(TickMath.minUsableTick(key.tickSpacing), TickMath.maxUsableTick(key.tickSpacing));
        gate.setRegistrar(address(vault), true);
        arena.initialize(
            key,
            vault,
            gate,
            Arena.Params({
                seatSize: S,
                maxSeats: K,
                window: 300,
                minAge: 300,
                minReign: 120,
                marginBps: 10,
                minHalfWidth: 100,
                perfBps: 2000
            })
        );

        _fund(A, address(vault));
        _fund(B, address(vault));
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
        vm.prank(who);
        s = Seat(arena.openSeat(lo, hi));
        _fund(who, address(s));
    }

    function _openFunded(address who, int24 lo, int24 hi) internal returns (Seat s) {
        s = _open(who, lo, hi);
        vm.prank(who);
        s.deposit(1e20, 1e20, 0);
    }

    function _step(uint32 dt) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        hook.touch(key);
    }

    function test_openSeat_fund() public {
        Seat s = _open(A, -1000, 1000);
        assertEq(arena.seatCount(), 1);
        assertEq(arena.seats(0), address(s));
        assertEq(arena.openedAt(address(s)), block.timestamp);
        assertEq(s.curator(), A);
        assertEq(s.arena(), address(arena));
        assertEq(s.perfBps(), 0);
        assertTrue(hook.registrar(address(s)));
        _step(5);
        vm.prank(A);
        uint256 sh = s.deposit(1e20, 1e20, 0);
        assertGe(sh, S);
        assertGe(s.totalValue(), S);
        assertEq(s.fundedAt(), block.timestamp);
    }

    function test_deposit_underfunded_reverts() public {
        Seat s = _open(A, -1000, 1000);
        vm.prank(A);
        vm.expectPartialRevert(Seat.SeatTooSmall.selector);
        s.deposit(1e19, 1e19, 0);
    }

    function test_openSeat_cap() public {
        for (uint256 i; i < K; i++) {
            _open(A, -1000, 1000);
        }
        vm.prank(B);
        vm.expectRevert(Arena.SeatsFull.selector);
        arena.openSeat(-1000, 1000);
    }

    function test_rebalanceSeat_nonCurator_reverts() public {
        Seat s = _openFunded(A, -1000, 1000);
        _step(W);
        vm.prank(B);
        vm.expectRevert(Arena.NotCurator.selector);
        arena.rebalanceSeat(address(s), -800, 1200, none, none);
    }

    function test_seatRebalance_direct_reverts() public {
        Seat s = _openFunded(A, -1000, 1000);
        _step(W);
        vm.prank(A);
        vm.expectRevert(Seat.NotArena.selector);
        s.rebalance(-800, 1200, none);
    }

    function test_mirror_onlyLeader() public {
        Seat sa = _openFunded(A, -1000, 1000);
        Seat sb = _openFunded(B, -2000, 2000);
        arena.crown(address(sa), none);
        assertEq(arena.leader(), A);
        assertEq(arena.leaderSeat(), address(sa));
        assertEq(arena.reignStart(), block.timestamp);
        assertEq(vault.curator(), A);
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1000);

        _step(W);
        vm.prank(B);
        uint256 g0 = gasleft();
        arena.rebalanceSeat(address(sb), -1500, 1500, none, none);
        g0 -= gasleft();
        console.log("gas rebalanceSeat without mirror", g0);
        assertEq(sb.tickLower(), -1500);
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1000);

        vm.prank(A);
        uint256 g = gasleft();
        arena.rebalanceSeat(address(sa), -800, 1200, none, none);
        g -= gasleft();
        console.log("gas rebalanceSeat with mirror", g);
        assertEq(sa.tickLower(), -800);
        assertEq(sa.tickUpper(), 1200);
        assertEq(vault.tickLower(), -800);
        assertEq(vault.tickUpper(), 1200);
        assertGt(vault.liquidity(), 0);
    }

    function test_leader_cannotCloseOrWithdraw() public {
        Seat s = _openFunded(A, -1000, 1000);
        arena.crown(address(s), none);
        uint256 sh = s.balanceOf(A);
        vm.startPrank(A);
        vm.expectRevert(Arena.IsLeader.selector);
        arena.closeSeat(address(s));
        vm.expectRevert(Seat.IsLeader.selector);
        s.withdraw(sh, A);
        vm.expectRevert(Seat.IsLeader.selector);
        s.emergencyWithdraw(sh, A);
        vm.stopPrank();
    }

    function test_abdicate() public {
        Seat s = _openFunded(A, -1000, 1000);
        arena.crown(address(s), none);
        Accountant acc = vault.accountant();
        uint256 n = acc.reignCount();
        vm.prank(B);
        vm.expectRevert(Arena.NotLeader.selector);
        arena.abdicate(none);
        _step(5);
        vm.prank(A);
        arena.abdicate(none);
        assertEq(arena.leader(), address(0));
        assertEq(arena.leaderSeat(), address(0));
        assertEq(vault.curator(), address(0));
        assertEq(vault.tickLower(), TickMath.minUsableTick(key.tickSpacing));
        assertEq(vault.tickUpper(), TickMath.maxUsableTick(key.tickSpacing));
        assertEq(acc.reignCount(), n + 1);
        (address c, uint32 ts,,,,,) = acc.reigns(n);
        assertEq(c, address(0));
        assertEq(ts, block.timestamp);

        vm.startPrank(A);
        arena.closeSeat(address(s));
        s.withdraw(s.balanceOf(A), A);
        vm.stopPrank();
        assertEq(arena.seatCount(), 0);
        assertEq(s.totalSupply(), 0);
    }

    function test_closeSeat() public {
        Seat sa = _open(A, -1000, 1000);
        Seat sb = _open(B, -1000, 1000);
        Seat sc = _open(A, -2000, 2000);
        vm.prank(B);
        vm.expectRevert(Arena.NotCurator.selector);
        arena.closeSeat(address(sa));
        vm.prank(A);
        arena.closeSeat(address(sa));
        assertEq(arena.seatCount(), 2);
        assertEq(arena.seats(0), address(sc));
        assertEq(arena.seats(1), address(sb));
        assertEq(arena.openedAt(address(sa)), 0);
        vm.prank(A);
        vm.expectRevert(Arena.UnknownSeat.selector);
        arena.closeSeat(address(sa));
        _open(B, -1000, 1000);
    }

    function test_initialize_once() public {
        Arena.Params memory p;
        vm.expectRevert(Arena.AlreadyInitialized.selector);
        arena.initialize(key, vault, gate, p);
    }
}
