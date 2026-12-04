// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "v4-core/src/types/PoolOperation.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Accountant} from "../src/Accountant.sol";
import {HookParams} from "./utils/HookParams.sol";
import {MockVault} from "./utils/MockVault.sol";

contract AccountantTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;

    ColosseoHook hook;
    MockVault vault;
    PoolId id;
    address constant CURATOR = address(0xC0FFEE);
    address constant ALICE = address(0xA11CE);

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        address target = address(HookParams.FLAGS ^ (0x4444 << 144));
        deployCodeTo("ColosseoHook.sol:ColosseoHook", HookParams.args(manager), target);
        hook = ColosseoHook(target);

        vm.warp(1_700_000_123);
        (key,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        id = key.toId();
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60000, tickUpper: 60000, liquidityDelta: 1e21, salt: 0}), ""
        );
        vault = new MockVault(new Accountant(manager, hook), id, 2000);
    }

    function _sHat() internal view returns (uint160 h) {
        (h,) = hook.closeState(id);
    }

    function test_accountant_createdByVault() public view {
        Accountant acc = vault.accountant();
        assertEq(address(acc), vm.computeCreateAddress(address(vault), 1), "CREATE from the vault, nonce 1");
        assertEq(address(acc.vault()), address(vault));
        assertEq(address(acc.hook()), address(hook));
        assertEq(address(acc.poolManager()), address(manager));
        assertEq(PoolId.unwrap(acc.id()), PoolId.unwrap(id));
        assertEq(acc.perfBps(), vault.perfBps());
    }

    function test_accountant_mutatorsOnlyVault() public {
        uint160 s = _sHat();
        uint128 lF = vault.deposit(ALICE, 1e20, 1e20, s, 2e20);
        assertGt(lF, 0);
        Accountant acc = vault.accountant();
        uint256 sh = vault.balanceOf(ALICE);
        address[3] memory callers = [ALICE, CURATOR, address(this)];
        for (uint256 i; i < callers.length; i++) {
            vm.startPrank(callers[i]);
            vm.expectRevert(Accountant.NotVault.selector);
            acc.onDeposit(ALICE, 1e18, 1e18, s, 0);
            vm.expectRevert(Accountant.NotVault.selector);
            acc.onWithdraw(ALICE, 1, sh, s, 1);
            vm.expectRevert(Accountant.NotVault.selector);
            acc.onEmergencyWithdraw(ALICE, 1, sh, s, 1, s, 1);
            vm.stopPrank();
        }
        assertEq(acc.getLp(ALICE).lF, lF, "account untouched");
    }
}
