// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";

import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {HookParams} from "./utils/HookParams.sol";
import {LvrMath} from "../src/libraries/LvrMath.sol";

contract ColosseoHookTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    ColosseoHook hook;
    PoolId id;
    uint32 constant W = 600;
    int24 initTick;
    uint32 t0;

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
        ColosseoHook.Meter memory m = demo.getMeter(k.toId());
        assertEq(m.window, 30);
        assertEq(m.windowId, uint32(block.timestamp) / 30);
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
}
