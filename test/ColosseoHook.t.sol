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

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {HookParams} from "./utils/HookParams.sol";

contract ColosseoHookTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    ColosseoHook hook;

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        address target = address(HookParams.FLAGS ^ (0x4444 << 144));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager), target);
        hook = ColosseoHook(target);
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
        (key,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        PoolId id = key.toId();
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );
        (, int24 before,,) = manager.getSlot0(id);
        swap(key, true, -1e18, "");
        (, int24 afterTick,,) = manager.getSlot0(id);
        assertLt(afterTick, before);
    }
}
