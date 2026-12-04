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
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";

import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";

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
    int24 constant LO = -1000;
    int24 constant HI = 1000;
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

        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(address(this), true);
        hook.register(key, LO, HI);

        path.init(W, t0, initTick);
    }

    function _step(uint32 dt, int256 amount) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        if (amount != 0) swap(key, amount > 0, -(amount > 0 ? amount : -amount), "");
        else hook.touch(key);
        (, int24 tickAfter,,) = manager.getSlot0(id);
        path.push(block.timestamp, tickAfter);
    }

    function _assertMatchesReference() internal view {
        MeterRef.Expected memory x = path.expected(block.timestamp, LO, HI);
        (uint256 g, uint64 gs) = hook.growth(id);
        (,,,,, int40 meanQ8,) = hook.meter(id);
        assertEq(meanQ8, x.lastMean, "mean");
        assertEq(g, x.lvr, "lvrGlobal");
        assertEq(gs, x.secs, "secondsGlobal");
        (uint256 li, uint64 si) = hook.lvrGrowthInside(id, LO, HI);
        assertEq(li, x.lvrIn, "lvrInside");
        assertEq(si, x.secsIn, "secondsInside");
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
        _step(1, 0);
        _assertMatchesReference();
        assertEq(hook.meanTick(id), LvrMath.floorTick(path.expected(block.timestamp, LO, HI).lastMean));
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

    function testFuzz_meter_matchesReference(uint256 seed) public {
        uint256 n = bound(seed % 1000, 5, 25);
        for (uint256 i; i < n; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            uint32 dt = uint32(seed % 1500);
            int256 amt = int256((seed >> 32) % 2e20) - 1e20;
            if ((seed >> 128) % 5 == 0) amt = 0;
            _step(dt, amt);
        }
        _assertMatchesReference();
    }

    function test_meanCrossesRegisteredTick_insideStops() public {
        _step(5, -1e21);
        (, int24 t,,) = manager.getSlot0(id);
        assertGt(t, HI);
        _step(3 * W, 0);
        _step(W, 1e21);
        _step(2 * W, 0);
        _assertMatchesReference();
    }

    function test_setRegistrar() public {
        address r = address(0xBEEF);
        vm.expectRevert(ColosseoHook.NotAdmin.selector);
        hook.setRegistrar(r, true);

        vm.expectEmit(true, false, false, true, address(hook));
        emit ColosseoHook.RegistrarSet(r, true);
        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(r, true);
        assertTrue(hook.registrar(r));

        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(r, false);
        assertFalse(hook.registrar(r));
    }

    function test_onlyRegistrar() public {
        vm.startPrank(address(0xBEEF));
        vm.expectRevert(ColosseoHook.NotRegistrar.selector);
        hook.touch(key);
        vm.expectRevert(ColosseoHook.NotRegistrar.selector);
        hook.register(key, -3000, 3000);
        vm.expectRevert(ColosseoHook.NotRegistrar.selector);
        hook.deregister(key, LO, HI);
        vm.stopPrank();
    }

    function test_register_tooNarrow_reverts() public {
        vm.expectRevert(ColosseoHook.TooNarrow.selector);
        hook.register(key, -50, 50);
        vm.expectRevert(ColosseoHook.TooNarrow.selector);
        hook.register(key, 100, 290);
        hook.register(key, 100, 300);
    }

    function test_registration_refcount_and_deregister() public {
        (,, uint32 refs,,) = hook.ticks(id, LO);
        assertEq(refs, 1);

        vm.expectEmit(true, false, false, true, address(hook));
        emit ColosseoHook.RangeRegistered(id, LO, 3000);
        hook.register(key, LO, 3000);
        (,, refs,,) = hook.ticks(id, LO);
        assertEq(refs, 2);

        vm.expectEmit(true, false, false, true, address(hook));
        emit ColosseoHook.RangeDeregistered(id, LO, HI);
        hook.deregister(key, LO, HI);
        (,, refs,,) = hook.ticks(id, LO);
        assertEq(refs, 1);
        (,, refs,,) = hook.ticks(id, HI);
        assertEq(refs, 0);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.NotRegistered.selector, HI));
        hook.lvrGrowthInside(id, LO, HI);

        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.RangeNotRegistered.selector, LO, HI));
        hook.deregister(key, LO, HI);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.RangeNotRegistered.selector, -3000, 3000));
        hook.deregister(key, -3000, 3000);
    }

    function test_deregister_unregisteredCombination_reverts() public {
        hook.register(key, 0, 200);
        hook.register(key, 200, 400);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.RangeNotRegistered.selector, 0, 400));
        hook.deregister(key, 0, 400);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.RangeNotRegistered.selector, 400, 0));
        hook.deregister(key, 400, 0);
        hook.lvrGrowthInside(id, 0, 200);
        hook.lvrGrowthInside(id, 200, 400);
        hook.rawFeeInside(id, 0, 200);
        hook.rawFeeInside(id, 200, 400);
    }

    function test_deregister_otherRegistrarsRange_reverts() public {
        address other = address(0xBEEF);
        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(other, true);
        vm.prank(other);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.RangeNotRegistered.selector, LO, HI));
        hook.deregister(key, LO, HI);
        hook.lvrGrowthInside(id, LO, HI);

        vm.prank(other);
        hook.register(key, LO, HI);
        (,, uint32 refs,,) = hook.ticks(id, LO);
        assertEq(refs, 2);
        vm.prank(other);
        hook.deregister(key, LO, HI);
        vm.prank(other);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.RangeNotRegistered.selector, LO, HI));
        hook.deregister(key, LO, HI);
        hook.deregister(key, LO, HI);
        (,, refs,,) = hook.ticks(id, LO);
        assertEq(refs, 0);
    }

    function test_register_touchesFirst() public {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + W);
        hook.register(key, -3000, 3000);
        ColosseoHook.Meter memory m = hook.getMeter(id);
        assertEq(m.lastBlock, block.number);
        assertEq(m.windowId, uint32(block.timestamp) / W);
    }

    uint256 constant Q128 = 1 << 128;

    function _feeGrowthAsRaw(uint256 dfg, uint128 l) internal pure returns (uint256) {
        return FullMath.mulDiv(dfg, l, Q128);
    }

    function test_rawFee_token1In_tracksFeeGrowth() public {
        uint128 l = manager.getLiquidity(id);
        (, uint256 fg1Before) = manager.getFeeGrowthGlobals(id);
        BalanceDelta d = swap(key, false, -1e18, "");
        (, uint256 fg1) = manager.getFeeGrowthGlobals(id);
        (uint256 raw, uint256 perL) = hook.rawFee(id);
        assertEq(raw, uint256(uint128(-d.amount1())) * 500 / 1e6);
        assertApproxEqAbs(raw, _feeGrowthAsRaw(fg1 - fg1Before, l), 1);
        assertEq(perL, fg1 - fg1Before);
        assertApproxEqAbs(perL, (raw << 128) / l, Q128 / l + 1);
    }

    function test_rawFee_token0In_valuedAtMean() public {
        _step(5, -2e20);
        _step(W, 0);
        (uint160 s,) = hook.closeState(id);
        assertGt(s, uint160(BenchMath.Q96));
        (uint256 rawBefore, uint256 perLBefore) = hook.rawFee(id);
        uint128 l = manager.getLiquidity(id);
        (uint256 fg0Before,) = manager.getFeeGrowthGlobals(id);
        BalanceDelta d = swap(key, true, -1e18, "");
        (uint256 fg0,) = manager.getFeeGrowthGlobals(id);
        (uint256 raw, uint256 perL) = hook.rawFee(id);
        uint256 fee0 = uint256(uint128(-d.amount0())) * 500 / 1e6;
        uint256 want = FullMath.mulDiv(FullMath.mulDiv(fee0, s, BenchMath.Q96), s, BenchMath.Q96);
        assertEq(raw - rawBefore, want);
        uint256 perL0 = FullMath.mulDiv(FullMath.mulDiv(fg0 - fg0Before, s, BenchMath.Q96), s, BenchMath.Q96);
        assertEq(perL - perLBefore, perL0);
        assertApproxEqRel(perL - perLBefore, (want << 128) / l, 1e9);
        assertApproxEqAbs(fee0, _feeGrowthAsRaw(fg0 - fg0Before, l), 1);
    }

    function test_rawFee_excludesProtocolFee() public {
        vm.prank(feeController);
        manager.setProtocolFee(key, (1000 << 12) | 1000);
        uint128 l = manager.getLiquidity(id);
        (, uint256 fg1Before) = manager.getFeeGrowthGlobals(id);
        BalanceDelta d = swap(key, false, -1e18, "");
        (, uint256 fg1) = manager.getFeeGrowthGlobals(id);
        (uint256 raw, uint256 perL) = hook.rawFee(id);
        uint256 amountIn = uint256(uint128(-d.amount1()));
        uint256 swapFee = 1500;
        assertEq(raw, amountIn * (swapFee - 1000) / 1e6);
        assertLt(raw, amountIn * swapFee / 1e6 / 2);
        assertApproxEqAbs(raw, _feeGrowthAsRaw(fg1 - fg1Before, l), 1);
        assertEq(perL, fg1 - fg1Before);
    }

    function test_rawFee_zeroStartLiquidity_booked() public {
        (PoolKey memory k,) = initPool(currency0, currency1, IHooks(address(hook)), 100, SQRT_PRICE_1_1);
        PoolId kid = k.toId();
        modifyLiquidityRouter.modifyLiquidity(
            k, ModifyLiquidityParams({tickLower: 600, tickUpper: 1200, liquidityDelta: 1e21, salt: 0}), ""
        );
        assertEq(manager.getLiquidity(kid), 0);
        BalanceDelta d = swap(k, false, -1e18, "");
        (, uint256 fg1) = manager.getFeeGrowthGlobals(kid);
        assertGt(fg1, 0);
        (uint256 raw, uint256 perL) = hook.rawFee(kid);
        assertEq(raw, uint256(uint128(-d.amount1())) * 100 / 1e6);
        assertEq(perL, fg1);
    }

    function test_rawFeePerL_thinStartIntoDeep_matchesFeeGrowth() public {
        (PoolKey memory k, PoolId kid) = initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            k, ModifyLiquidityParams({tickLower: -600, tickUpper: 120, liquidityDelta: 1e16, salt: 0}), ""
        );
        modifyLiquidityRouter.modifyLiquidity(
            k, ModifyLiquidityParams({tickLower: 120, tickUpper: 6000, liquidityDelta: 1e22, salt: 0}), ""
        );
        hook.register(k, -600, 120);
        hook.register(k, 120, 6000);
        swap(k, false, -1e20, "");
        (, int24 t,,) = manager.getSlot0(kid);
        assertGt(t, 120);
        assertLt(t, 6000);
        (, uint256 fgThin) = manager.getFeeGrowthInside(kid, -600, 120);
        (, uint256 fgDeep) = manager.getFeeGrowthInside(kid, 120, 6000);
        (, uint256 fg1) = manager.getFeeGrowthGlobals(kid);
        assertEq(fgThin + fgDeep, fg1);
        assertEq(hook.rawFeePerLInside(kid, -600, 120), fg1);
        assertEq(hook.rawFeePerLInside(kid, 120, 6000), 0);
        (uint256 raw,) = hook.rawFee(kid);
        assertEq(hook.rawFeeInside(kid, -600, 120), raw);
        assertApproxEqRel(raw, _feeGrowthAsRaw(fgThin, 1e16) + _feeGrowthAsRaw(fgDeep, 1e22), 1e12);
    }

    function _rawSwap(bool zeroForOne, int256 amountIn) internal returns (uint256 fee, uint256 feePerL) {
        (uint256 g, uint256 gl) = hook.rawFee(id);
        swap(key, zeroForOne, -amountIn, "");
        (uint256 g2, uint256 gl2) = hook.rawFee(id);
        fee = g2 - g;
        feePerL = gl2 - gl;
    }

    function _tick() internal view returns (int24 t) {
        (, t,,) = manager.getSlot0(id);
    }

    function test_rawFeeInside_inRangeCollectsAll() public {
        hook.register(key, 2000, 3000);
        hook.register(key, -3000, -2000);
        _rawSwap(false, 1e18);
        _rawSwap(true, 3e18);
        assertGt(_tick(), LO);
        assertLt(_tick(), HI);
        (uint256 g, uint256 gl) = hook.rawFee(id);
        assertGt(g, 0);
        assertEq(hook.rawFeeInside(id, LO, HI), g);
        assertEq(hook.rawFeePerLInside(id, LO, HI), gl);
        assertEq(hook.rawFeeInside(id, 2000, 3000), 0);
        assertEq(hook.rawFeePerLInside(id, 2000, 3000), 0);
        assertEq(hook.rawFeeInside(id, -3000, -2000), 0);
        assertEq(hook.rawFeePerLInside(id, -3000, -2000), 0);
    }

    function test_rawFeeInside_crossingSwapGoesToStartRange() public {
        hook.register(key, HI, 3000);
        (uint256 up, uint256 upL) = _rawSwap(false, 1e20);
        assertGt(_tick(), HI);
        assertLt(_tick(), 3000);
        assertEq(hook.rawFeeInside(id, LO, HI), up);
        assertEq(hook.rawFeePerLInside(id, LO, HI), upL);
        assertEq(hook.rawFeeInside(id, HI, 3000), 0);

        (uint256 small,) = _rawSwap(false, 1e18);
        assertEq(hook.rawFeeInside(id, LO, HI), up);
        assertEq(hook.rawFeeInside(id, HI, 3000), small);

        (uint256 down,) = _rawSwap(true, 1e20);
        assertLt(_tick(), HI);
        assertGe(_tick(), LO);
        assertEq(hook.rawFeeInside(id, LO, HI), up);
        assertEq(hook.rawFeeInside(id, HI, 3000), small + down);

        (uint256 last,) = _rawSwap(true, 1e18);
        assertEq(hook.rawFeeInside(id, LO, HI), up + last);
        assertEq(hook.rawFeeInside(id, HI, 3000), small + down);
        (uint256 g,) = hook.rawFee(id);
        assertEq(g, up + small + down + last);
    }

    function test_rawFeeInside_registerAfterSwapsStartsAtZero() public {
        _rawSwap(false, 1e18);
        _rawSwap(true, 5e18);
        hook.register(key, -3000, 3000);
        hook.register(key, -5000, -3000);
        hook.register(key, 3000, 5000);
        assertEq(hook.rawFeeInside(id, -3000, 3000), 0);
        assertEq(hook.rawFeePerLInside(id, -3000, 3000), 0);
        assertEq(hook.rawFeeInside(id, -5000, -3000), 0);
        assertEq(hook.rawFeeInside(id, 3000, 5000), 0);
        (uint256 f, uint256 fl) = _rawSwap(false, 2e18);
        assertEq(hook.rawFeeInside(id, -3000, 3000), f);
        assertEq(hook.rawFeePerLInside(id, -3000, 3000), fl);
        assertEq(hook.rawFeeInside(id, -5000, -3000), 0);
        assertEq(hook.rawFeeInside(id, 3000, 5000), 0);
    }

    function test_rawFeeInside_deregisterReregister() public {
        (uint256 f1,) = _rawSwap(false, 1e18);
        hook.register(key, LO, 3000);
        assertEq(hook.rawFeeInside(id, LO, 3000), f1);
        (uint256 f2,) = _rawSwap(true, 1e18);
        assertEq(hook.rawFeeInside(id, LO, HI), f1 + f2);
        assertEq(hook.rawFeeInside(id, LO, 3000), f1 + f2);

        hook.deregister(key, LO, HI);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.NotRegistered.selector, HI));
        hook.rawFeeInside(id, LO, HI);
        vm.expectRevert(abi.encodeWithSelector(ColosseoHook.NotRegistered.selector, HI));
        hook.rawFeePerLInside(id, LO, HI);
        assertEq(hook.rawFeeInside(id, LO, 3000), f1 + f2);

        (uint256 f3,) = _rawSwap(false, 1e18);
        assertEq(hook.rawFeeInside(id, LO, 3000), f1 + f2 + f3);
        hook.register(key, LO, HI);
        uint256 base = hook.rawFeeInside(id, LO, HI);
        uint256 baseL = hook.rawFeePerLInside(id, LO, HI);
        (uint256 f4, uint256 f4L) = _rawSwap(true, 1e18);
        assertEq(hook.rawFeeInside(id, LO, HI) - base, f4);
        assertEq(hook.rawFeePerLInside(id, LO, HI) - baseL, f4L);
        assertEq(hook.rawFeeInside(id, LO, 3000), f1 + f2 + f3 + f4);

        hook.deregister(key, LO, HI);
        hook.deregister(key, LO, 3000);
        hook.register(key, LO, HI);
        assertEq(hook.rawFeeInside(id, LO, HI), 0);
        assertEq(hook.rawFeePerLInside(id, LO, HI), 0);
    }

    function test_rawFeeInside_zeroLiquiditySwapStillCrosses() public {
        (key, id) = initPool(currency0, currency1, IHooks(address(hook)), 100, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -400, tickUpper: 200, liquidityDelta: 1e21, salt: 0}), ""
        );
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: 600, tickUpper: 1200, liquidityDelta: 1e21, salt: 0}), ""
        );
        hook.register(key, -400, 500);
        hook.register(key, 500, 1000);

        (uint256 gBefore,) = hook.rawFee(id);
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: false, amountSpecified: -1e24, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(400)
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        (uint256 fA,) = hook.rawFee(id);
        fA -= gBefore;
        assertEq(_tick(), 400);
        assertEq(manager.getLiquidity(id), 0);

        (uint256 fB,) = _rawSwap(false, 1e18);
        assertGt(fB, 0);
        assertGt(_tick(), 600);
        assertLt(_tick(), 1000);

        (uint256 fC,) = _rawSwap(false, 1e18);
        assertGt(fA, 0);
        assertGt(fC, 0);
        assertEq(hook.rawFeeInside(id, -400, 500), fA + fB);
        assertEq(hook.rawFeeInside(id, 500, 1000), fC);
    }

    function _swapGas(PoolKey memory k, bool zfo, int256 amountIn) internal returns (uint256 used) {
        uint256 g0 = gasleft();
        swap(k, zfo, -amountIn, "");
        used = g0 - gasleft();
    }

    function test_gas_firstCrossing_noFreshStores() public {
        hook.register(key, HI, 3000);
        swap(key, false, -1e18, "");
        swap(key, true, -1e18, "");
        uint256 first = _swapGas(key, false, 1e20);
        assertGt(_tick(), HI);
        swap(key, true, -1e20, "");
        assertLt(_tick(), HI);
        uint256 again = _swapGas(key, false, 1e20);
        emit log_named_uint("first upward crossing of a fresh tick", first);
        emit log_named_uint("later upward crossing", again);
        assertLe(first, again);
    }

    function test_gas_swap() public {
        (PoolKey memory bare,) = initPool(currency0, currency1, IHooks(address(0)), 500, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            bare, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );
        hook.register(key, HI, 3000);
        _step(1, 1e18);
        swap(bare, true, -1e18, "");

        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 1);
        uint256 first = _swapGas(key, true, 1e18);
        uint256 second = _swapGas(key, true, 1e18);
        uint256 bareFirst = _swapGas(bare, true, 1e18);
        uint256 bareSecond = _swapGas(bare, true, 1e18);

        vm.roll(block.number + 1);
        vm.warp(((block.timestamp / W) + 1) * W + 3);
        uint256 firstClose = _swapGas(key, true, 1e18);

        vm.roll(block.number + 1);
        vm.warp(((block.timestamp / W) + 1) * W + 3);
        uint256 closing = _swapGas(key, true, 1e18);

        uint256 crossing = _swapGas(key, false, 1e20);
        uint256 bareCrossing = _swapGas(bare, false, 1e20);
        assertGt(_tick(), HI);

        emit log_named_int("hook overhead, first swap in block", int256(first) - int256(bareFirst));
        emit log_named_int("hook overhead, later swap in block", int256(second) - int256(bareSecond));
        emit log_named_int("hook overhead, swap closing the first window", int256(firstClose) - int256(bareFirst));
        emit log_named_int("hook overhead, swap closing a window", int256(closing) - int256(bareFirst));
        emit log_named_int("hook overhead, swap crossing a registered tick", int256(crossing) - int256(bareCrossing));
    }
}
