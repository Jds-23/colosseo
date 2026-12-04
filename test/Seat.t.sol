// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Accountant} from "../src/Accountant.sol";
import {Vault} from "../src/Vault.sol";
import {Seat} from "../src/Seat.sol";
import {HookParams} from "./utils/HookParams.sol";
import {VaultClone} from "./utils/VaultClone.sol";

contract SeatTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;
    using CurrencyLibrary for Currency;

    ColosseoHook hook;
    Seat impl;
    Seat seat;
    PoolId id;
    uint32 constant W = HookParams.WINDOW_LOW;
    int24 constant LO = -1000;
    int24 constant HI = 1000;
    uint16 constant REBAL_BPS = 50;
    uint16 constant DRIFT_BPS = 50;
    address constant CURATOR = address(0xC0FFEE);
    address constant ALICE = address(0xA11CE);

    uint256 public seatSize;
    address public leaderSeat;

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        address target = address(HookParams.FLAGS ^ (0x4444 << 144));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager), target);
        hook = ColosseoHook(target);
        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(address(this), true);

        vm.warp(1_700_000_123);
        (key,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        id = key.toId();
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );

        impl = new Seat(manager, hook, new Accountant(manager, hook));
        seat = _clone(0);
        seat.initialize(LO, HI);
        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(address(seat), true);
        _fund(CURATOR);
        _fund(ALICE);
    }

    function _clone(uint16 perf) internal returns (Seat s) {
        s = Seat(LibClone.clone(address(impl), VaultClone.args(key, CURATOR, perf, REBAL_BPS, DRIFT_BPS)));
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).transfer(who, 1e24);
        MockERC20(Currency.unwrap(currency1)).transfer(who, 1e24);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(seat), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(seat), type(uint256).max);
        vm.stopPrank();
    }

    function _give(uint256 a0, uint256 a1) internal {
        vm.startPrank(CURATOR);
        MockERC20(Currency.unwrap(currency0)).transfer(address(seat), a0);
        MockERC20(Currency.unwrap(currency1)).transfer(address(seat), a1);
        vm.stopPrank();
    }

    function _deposit() internal returns (uint256 shares) {
        _give(1e20, 1e20);
        shares = seat.fund(1e20, 1e20, 0);
    }

    function _step(uint32 dt, int256 amount) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        if (amount != 0) swap(key, amount > 0, -(amount > 0 ? amount : -amount), "");
        else hook.touch(key);
    }

    function _rebalance(int24 lo, int24 hi) internal returns (uint256 cost) {
        SwapParams memory sp;
        cost = seat.rebalance(lo, hi, sp);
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

    function test_seat_happyPath() public {
        (uint256 b0, uint256 b1) = (currency0.balanceOf(CURATOR), currency1.balanceOf(CURATOR));
        uint256 sh = _deposit();
        assertEq(seat.balanceOf(CURATOR), sh);
        assertEq(seat.totalSupply(), sh);
        _step(60, 4e19);
        swap(key, false, 4e19, "");
        _step(W, 0);
        _rebalance(-800, 1200);
        assertEq(seat.tickLower(), -800);
        assertEq(seat.tickUpper(), 1200);
        assertEq(seat.lastRebalance(), block.timestamp);
        _step(W, 0);
        _rebalance(-1200, 800);
        _align();
        vm.prank(CURATOR);
        seat.withdraw(sh, CURATOR);
        assertEq(seat.totalSupply(), 0);
        assertEq(seat.liquidity(), 0);
        assertApproxEqRel(currency0.balanceOf(CURATOR) + currency1.balanceOf(CURATOR), b0 + b1, 1e15);
    }

    function test_seat_sharesNonTransferable() public {
        uint256 sh = _deposit();
        vm.prank(CURATOR);
        vm.expectRevert(Vault.NonTransferable.selector);
        seat.transfer(ALICE, sh);
    }

    function test_seat_directDeposit_reverts() public {
        vm.prank(CURATOR);
        vm.expectRevert(Seat.NotArena.selector);
        seat.deposit(1e20, 1e20, 0);
    }

    function test_seat_migrate_reverts() public {
        uint256 sh = _deposit();
        vm.prank(CURATOR);
        vm.expectRevert(Seat.NotArena.selector);
        seat.migrate(sh, Vault(address(0xBEEF)), 0);
        vm.expectRevert(Seat.NotArena.selector);
        seat.migrateIn(ALICE, 1, 1, 0);
    }

    function test_seat_fundNonArena_reverts() public {
        vm.prank(CURATOR);
        vm.expectRevert(Seat.NotArena.selector);
        seat.fund(1e20, 1e20, 0);
    }

    function test_seat_secondFund_reverts() public {
        _deposit();
        _step(1, 0);
        vm.expectRevert(Seat.AlreadyFunded.selector);
        seat.fund(0, 0, 0);
    }

    function test_seat_fund_refundsUnused() public {
        uint256 b1 = currency1.balanceOf(CURATOR);
        _give(1e20, 3e20);
        uint256 sh = seat.fund(1e20, 3e20, 0);
        assertEq(seat.balanceOf(CURATOR), sh);
        assertEq(seat.idle0() + seat.idle1(), 0);
        assertEq(currency0.balanceOf(address(seat)) + currency1.balanceOf(address(seat)), 0);
        assertGt(currency1.balanceOf(CURATOR), b1 - 3e20 + 1e20);
    }

    function test_seat_fundTooSmall_reverts() public {
        seatSize = 1e20;
        _give(1e18, 1e18);
        vm.expectPartialRevert(Seat.SeatTooSmall.selector);
        seat.fund(1e18, 1e18, 0);
    }

    function test_seat_tooNarrowAtInit_reverts() public {
        Seat s = _clone(0);
        vm.expectRevert(Seat.SeatTooNarrow.selector);
        s.initialize(-90, 100);
    }

    function test_seat_tooNarrowAtRebalance_reverts() public {
        _deposit();
        _step(W, 0);
        SwapParams memory sp;
        vm.expectRevert(Seat.SeatTooNarrow.selector);
        seat.rebalance(-100, 90, sp);
    }

    function test_seat_rebalanceWithinWindow_reverts() public {
        _deposit();
        _step(W, 0);
        _rebalance(-800, 1200);
        uint256 next = block.timestamp + W;
        _step(W - 1, 0);
        SwapParams memory sp;
        vm.expectRevert(abi.encodeWithSelector(Seat.RebalanceTooSoon.selector, next));
        seat.rebalance(LO, HI, sp);
    }

    function test_seat_perfNotZero_reverts() public {
        Seat s = _clone(1);
        vm.expectRevert(Seat.PerfNotZero.selector);
        s.initialize(LO, HI);
    }
}
