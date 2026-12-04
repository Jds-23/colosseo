// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, Vm} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";

import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {HookParams} from "./utils/HookParams.sol";
import {LvrMath} from "../src/libraries/LvrMath.sol";
import {BenchMath} from "../src/libraries/BenchMath.sol";
import {MeterRef} from "./utils/MeterRef.sol";

contract ColosseoHookTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;
    using MeterRef for MeterRef.Path;

    ColosseoHook hook;
    PoolId id;
    uint32 constant W = 600;
    int24 initTick;
    uint32 t0;
    MeterRef.Path path;

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        address target = address(HookParams.FLAGS ^ (0x4444 << 144));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager), target);
        hook = ColosseoHook(target);

        vm.warp(1_700_000_123);
        (key,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        id = key.toId();
        (, initTick,,) = manager.getSlot0(id);
        t0 = uint32(block.timestamp);

        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );

        path.init(W, t0, initTick);
    }

    function _step(uint32 dt, int256 amount) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        swap(key, amount > 0, -(amount > 0 ? amount : -amount), "");
        (, int24 tickAfter,,) = manager.getSlot0(id);
        path.push(block.timestamp, tickAfter);
    }

    function _assertMatchesReference() internal view {
        MeterRef.Expected memory x = path.expected(block.timestamp);
        (uint256 g, uint64 gs) = hook.growth(id);
        (,,,,, int40 meanQ8,) = hook.meter(id);
        assertEq(meanQ8, x.lastMean, "mean");
        assertEq(g, x.lvr, "lvrGlobal");
        assertEq(gs, x.secs, "secondsGlobal");
    }

    function test_permissions() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.afterInitialize);
        assertTrue(p.beforeSwap);
        assertTrue(p.afterSwap);
        assertFalse(p.beforeInitialize);
        assertFalse(p.beforeAddLiquidity);
        assertFalse(p.afterAddLiquidity);
        assertFalse(p.beforeRemoveLiquidity);
        assertFalse(p.afterRemoveLiquidity);
        assertFalse(p.beforeDonate);
        assertFalse(p.afterDonate);
        assertFalse(p.beforeSwapReturnDelta);
        assertFalse(p.afterSwapReturnDelta);
        assertFalse(p.afterAddLiquidityReturnDelta);
        assertFalse(p.afterRemoveLiquidityReturnDelta);
    }

    function test_ctorStoresParams() public view {
        assertEq(address(hook.poolManager()), address(manager));
        assertEq(hook.admin(), HookParams.ADMIN);
        assertEq(hook.WINDOW_LOW_FEE(), HookParams.WINDOW_LOW);
        assertEq(hook.WINDOW_HIGH_FEE(), HookParams.WINDOW_HIGH);
        assertEq(hook.MIN_HOLD_FLOOR(), HookParams.MIN_HOLD_FLOOR);
    }

    function test_ctorCustomParams() public {
        address target = address(HookParams.FLAGS ^ (0x5555 << 144));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager, 5, 10, 7), target);
        ColosseoHook h = ColosseoHook(target);
        assertEq(h.WINDOW_LOW_FEE(), 5);
        assertEq(h.WINDOW_HIGH_FEE(), 10);
        assertEq(h.MIN_HOLD_FLOOR(), 7);
    }

    function test_ctorBadTimeParams() public {
        vm.expectRevert(ColosseoHook.BadTimeParams.selector);
        new ColosseoHook(manager, 0, 3600, 3600, HookParams.ADMIN);
        vm.expectRevert(ColosseoHook.BadTimeParams.selector);
        new ColosseoHook(manager, 3601, 3600, 3600, HookParams.ADMIN);
        vm.expectRevert(ColosseoHook.BadTimeParams.selector);
        new ColosseoHook(manager, 600, uint32(type(uint16).max) + 1, 3600, HookParams.ADMIN);
        vm.expectRevert(ColosseoHook.BadTimeParams.selector);
        new ColosseoHook(manager, 600, 3600, 0, HookParams.ADMIN);
    }

    function test_onlyPoolManager() public {
        vm.expectRevert(ColosseoHook.NotPoolManager.selector);
        hook.afterInitialize(address(this), key, SQRT_PRICE_1_1, 0);
        vm.expectRevert(ColosseoHook.NotPoolManager.selector);
        hook.beforeSwap(address(this), key, SwapParams(true, -1, 0), "");
        vm.expectRevert(ColosseoHook.NotPoolManager.selector);
        hook.afterSwap(address(this), key, SwapParams(true, -1, 0), BalanceDelta.wrap(0), "");
    }

    function test_unusedCallbacksRevert() public {
        ModifyLiquidityParams memory mp;
        vm.expectRevert(ColosseoHook.HookNotImplemented.selector);
        hook.beforeInitialize(address(this), key, SQRT_PRICE_1_1);
        vm.expectRevert(ColosseoHook.HookNotImplemented.selector);
        hook.beforeAddLiquidity(address(this), key, mp, "");
        vm.expectRevert(ColosseoHook.HookNotImplemented.selector);
        hook.afterAddLiquidity(address(this), key, mp, BalanceDelta.wrap(0), BalanceDelta.wrap(0), "");
        vm.expectRevert(ColosseoHook.HookNotImplemented.selector);
        hook.beforeRemoveLiquidity(address(this), key, mp, "");
        vm.expectRevert(ColosseoHook.HookNotImplemented.selector);
        hook.afterRemoveLiquidity(address(this), key, mp, BalanceDelta.wrap(0), BalanceDelta.wrap(0), "");
        vm.expectRevert(ColosseoHook.HookNotImplemented.selector);
        hook.beforeDonate(address(this), key, 0, 0, "");
        vm.expectRevert(ColosseoHook.HookNotImplemented.selector);
        hook.afterDonate(address(this), key, 0, 0, "");
    }

    function test_initAndSwap() public {
        (, int24 before,,) = manager.getSlot0(id);
        swap(key, true, -1e18, "");
        (, int24 afterTick,,) = manager.getSlot0(id);
        assertLt(afterTick, before);
    }

    function test_initialize_setsWindowAndMean() public view {
        (,,, uint32 wid, int56 cum, int40 meanQ8, uint16 window) = hook.meter(id);
        assertEq(window, W);
        assertEq(wid, t0 / W);
        assertEq(meanQ8, int40(initTick) * 256);
        assertEq(cum, int56(initTick) * int56(uint56(t0 - wid * W)));
        (uint160 s, uint96 rate) = hook.closeState(id);
        assertEq(s, LvrMath.sqrtAtMeanUp(int40(initTick) * 256));
        assertEq(rate, 0);
    }

    function test_unsupportedFeeTier_reverts() public {
        vm.expectRevert();
        initPool(currency0, currency1, IHooks(address(hook)), 10000, SQRT_PRICE_1_1);
    }

    function test_dynamicFee_reverts() public {
        vm.expectRevert();
        initPool(currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1);
    }

    function test_minHold() public view {
        assertEq(hook.minHold(600), 3600);
        assertEq(hook.minHold(3600), 7200);
    }

    function test_demoTimeParams_30sWindow() public {
        address target = address(HookParams.FLAGS ^ (0x5555 << 144));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager, 30, 30, 60), target);
        ColosseoHook demo = ColosseoHook(target);
        assertEq(demo.minHold(30), 60);
        assertEq(demo.minHold(45), 90);

        (PoolKey memory k,) = initPool(currency0, currency1, IHooks(address(demo)), 500, SQRT_PRICE_1_1);
        PoolId did = k.toId();
        modifyLiquidityRouter.modifyLiquidity(
            k, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );
        ColosseoHook.Meter memory m = demo.getMeter(did);
        assertEq(m.window, 30);
        uint32 wid = m.windowId;
        assertEq(wid, uint32(block.timestamp) / 30);

        vm.roll(block.number + 1);
        vm.warp(uint256(wid + 1) * 30 - 1);
        vm.recordLogs();
        swap(k, true, -1e18, "");
        assertEq(_windowCloses(address(demo)), 0, "closed early");
        assertEq(demo.getMeter(did).windowId, wid);

        vm.roll(block.number + 1);
        vm.warp(uint256(wid + 1) * 30);
        vm.expectEmit(true, false, false, false, address(demo));
        emit ColosseoHook.WindowClosed(did, wid, 0, 0);
        swap(k, false, -1e18, "");
        assertEq(demo.getMeter(did).windowId, wid + 1);
    }

    function _windowCloses(address emitter) internal returns (uint256 n) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == emitter && logs[i].topics[0] == ColosseoHook.WindowClosed.selector) n++;
        }
    }

    function test_firstTouchGuard_onePerBlock() public {
        _step(7, 1e18);
        (uint40 lb, uint32 lts, int24 lt,, int56 cum,,) = hook.meter(id);
        swap(key, false, -1e19, "");
        (uint40 lb2, uint32 lts2, int24 lt2,, int56 cum2,,) = hook.meter(id);
        assertEq(lb, lb2);
        assertEq(lts, lts2);
        assertEq(lt, lt2, "block-start tick not overwritten");
        assertEq(cum, cum2);
    }

    function test_windowClose_and_multiWindowGap() public {
        _step(30, 5e19);
        _step(W, -8e19);
        _step(5 * W + 17, 3e19);
        _step(1, 1e15);
        _assertMatchesReference();
        assertEq(hook.meanTick(id), LvrMath.floorTick(path.expected(block.timestamp).lastMean));
    }

    function test_setFeeWindow_onlyAdmin() public {
        vm.expectRevert(ColosseoHook.NotAdmin.selector);
        hook.setFeeWindow(10000, 120);
    }

    function test_setFeeWindow_rejectsBadFee() public {
        vm.startPrank(HookParams.ADMIN);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.UnsupportedFee.selector, uint24(1_000_001)));
        hook.setFeeWindow(1_000_001, 120);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.UnsupportedFee.selector, uint24(0x800000)));
        hook.setFeeWindow(0x800000, 120);
        vm.stopPrank();
    }

    function test_setFeeWindow_newTier() public {
        vm.expectEmit(true, false, false, true, address(hook));
        emit ColosseoHook.FeeWindowSet(10000, 120);
        vm.prank(HookParams.ADMIN);
        hook.setFeeWindow(10000, 120);
        assertEq(hook.feeWindow(10000), 120);

        (PoolKey memory k,) = initPool(currency0, currency1, IHooks(address(hook)), 10000, SQRT_PRICE_1_1);
        assertEq(hook.getMeter(k.toId()).window, 120);
    }

    function test_setFeeWindow_overrideLeavesExistingPools() public {
        vm.startPrank(HookParams.ADMIN);
        hook.setFeeWindow(500, 30);
        hook.setFeeWindow(100, 45);
        vm.stopPrank();

        assertEq(hook.getMeter(id).window, 600);
        (PoolKey memory k,) = initPool(currency0, currency1, IHooks(address(hook)), 100, SQRT_PRICE_1_1);
        assertEq(hook.getMeter(k.toId()).window, 45);
    }

    function test_setFeeWindow_overwriteThenClear() public {
        vm.startPrank(HookParams.ADMIN);
        hook.setFeeWindow(3000, 90);
        hook.setFeeWindow(3000, 120);
        assertEq(hook.feeWindow(3000), 120);
        hook.setFeeWindow(3000, 0);
        vm.stopPrank();

        (PoolKey memory k,) = initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
        assertEq(hook.getMeter(k.toId()).window, 3600);
    }

    function _phiPlusLvr() internal view returns (uint256 x) {
        (uint256 phi,,) = hook.bench(id);
        (uint256 lvr,) = hook.growth(id);
        unchecked {
            x = phi + lvr;
        }
    }

    function test_phi_token1Fees_exact() public {
        _step(5, -3e19);
        _step(W, -2e19);
        _step(3 * W, -4e19);
        _step(W, -1e15);
        (uint256 fg0, uint256 fg1) = manager.getFeeGrowthGlobals(id);
        assertEq(fg0, 0);
        assertGt(fg1, 0);
        (, uint256 fg0L, uint256 fg1L) = hook.bench(id);
        assertEq(fg0L, fg0);
        assertLt(fg1L, fg1);
        assertEq(_phiPlusLvr(), fg1L, "phi + lvr == fg1 at last close");
        uint256 phiNow = hook.phiGNow(id);
        (uint256 lvr,) = hook.growth(id);
        unchecked {
            assertEq(phiNow + lvr, fg1, "phiGNow + lvr == fg1");
        }
    }

    function test_phi_matchesFullRangePosition_oneWindow() public {
        int24 lo = TickMath.minUsableTick(key.tickSpacing);
        int24 hi = TickMath.maxUsableTick(key.tickSpacing);
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({tickLower: lo, tickUpper: hi, liquidityDelta: 1e18, salt: bytes32(uint256(9))}),
            ""
        );
        (uint256 fgIn0Before, uint256 fgIn1Before) = manager.getFeeGrowthInside(id, lo, hi);
        (uint160 s0,) = hook.closeState(id);
        uint32 tStart = uint32(block.timestamp);
        _step(1, 4e19);
        swap(key, false, -6e19, "");
        swap(key, true, -1e19, "");
        vm.roll(block.number + 1);
        vm.warp((tStart / W + 1) * W + 1);
        swap(key, true, -1, "");
        (uint256 fgIn0, uint256 fgIn1) = manager.getFeeGrowthInside(id, lo, hi);
        (uint256 fg0, uint256 fg1) = manager.getFeeGrowthGlobals(id);
        assertEq(fgIn0 - fgIn0Before, fg0, "full range earns global0");
        assertEq(fgIn1 - fgIn1Before, fg1, "full range earns global1");
        (, uint256 fg0L, uint256 fg1L) = hook.bench(id);
        assertEq(_phiPlusLvr(), BenchMath.phiFeeIncrement(fg0L, fg1L, s0));
        assertGt(fg0L, 0);
        assertGt(fg1L, 0);
    }
}
