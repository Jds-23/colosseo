// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, Vm, console} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Accountant} from "../src/Accountant.sol";
import {HookParams} from "./utils/HookParams.sol";
import {MockVault} from "./utils/MockVault.sol";
import {Vault} from "../src/Vault.sol";
import {VaultClone} from "./utils/VaultClone.sol";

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

contract AccountantScenarioTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    ColosseoHook hook;
    Vault vault;
    PoolId id;
    uint32 constant W = 600;
    address constant CURATOR = address(0xC0FFEE);
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);

    bytes32 constant EXIT_FEE = keccak256("ExitFee(address,uint256,uint256,int256,int256)");
    bytes32 constant DEPOSITED = keccak256("Deposited(address,uint256,uint256,uint256,uint128)");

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
        vault = VaultClone.deploy(
            new Vault(manager, hook, new Accountant(manager, hook)), key, CURATOR, 2000, -2000, 2000, 50, 50
        );
        vm.startPrank(HookParams.ADMIN);
        hook.setRegistrar(address(vault), true);
        hook.setRegistrar(address(this), true);
        vm.stopPrank();
        _fund(ALICE);
        _fund(BOB);
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).transfer(who, 1e24);
        MockERC20(Currency.unwrap(currency1)).transfer(who, 1e24);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(vault), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }

    function _step(uint32 dt, int256 amount) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        if (amount != 0) {
            swap(key, amount > 0, -(amount > 0 ? amount : -amount), "");
        } else {
            hook.touch(key);
        }
    }

    function _noise(uint256 rounds, uint32 dt) internal {
        for (uint256 i; i < rounds; i++) {
            _step(dt, 4e19);
            swap(key, false, 4e19, "");
        }
    }

    function _sHat() internal view returns (uint160 h) {
        (h,) = hook.closeState(id);
    }

    function _moveTo(uint160 target) internal {
        (uint160 s,,,) = manager.getSlot0(id);
        if (s == target) return;
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: s > target, amountSpecified: -1e30, sqrtPriceLimitX96: target}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    uint256[] internal rec;
    uint256[4] internal gasUsed;

    function _push(uint256 v) internal {
        rec.push(v);
    }

    function _pushLogs() internal {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(vault)) continue;
            bytes32 t = logs[i].topics[0];
            if (t == EXIT_FEE) {
                (uint256 f0, uint256 f1, int256 e, int256 h) =
                    abi.decode(logs[i].data, (uint256, uint256, int256, int256));
                _push(f0);
                _push(f1);
                _push(uint256(e));
                _push(uint256(h));
            } else if (t == DEPOSITED) {
                (,,, uint128 lF) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint128));
                _push(lF);
            }
        }
    }

    function _dep(address who, uint256 a0, uint256 a1) internal returns (uint256 g) {
        vm.recordLogs();
        vm.prank(who);
        g = gasleft();
        uint256 sh = vault.deposit(a0, a1, 0);
        g -= gasleft();
        _push(sh);
        _pushLogs();
    }

    function _exit(address who, uint256 sh, bool emergency) internal returns (uint256 g) {
        (uint256 c0, uint256 c1) = (currency0.balanceOf(CURATOR), currency1.balanceOf(CURATOR));
        vm.recordLogs();
        vm.prank(who);
        g = gasleft();
        (uint256 o0, uint256 o1) = emergency ? vault.emergencyWithdraw(sh, who) : vault.withdraw(sh, who);
        g -= gasleft();
        _push(o0);
        _push(o1);
        _push(currency0.balanceOf(CURATOR) - c0);
        _push(currency1.balanceOf(CURATOR) - c1);
        _pushLogs();
    }

    function _scenario() internal {
        _dep(ALICE, 1e20, 1e20);
        _dep(BOB, 5e19, 8e19);
        _step(3600, 0);
        _noise(20, 60);
        _step(W, 0);
        _step(1, 0);
        gasUsed[0] = _dep(ALICE, 3e19, 3e19);
        _noise(10, 60);
        _step(W, 0);
        _step(1, 0);
        SwapParams memory sp =
            SwapParams({zeroForOne: true, amountSpecified: -2e19, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1});
        vm.prank(CURATOR);
        uint256 g = gasleft();
        uint256 cost = vault.rebalance(-1000, 1400, sp);
        gasUsed[2] = g - gasleft();
        _push(cost);
        _noise(10, 60);
        _step(W, 0);
        _step(1, 0);
        _moveTo(_sHat());
        gasUsed[1] = _exit(ALICE, vault.balanceOf(ALICE) / 2, false);
        int24 t = TickMath.getTickAtSqrtPrice(_sHat());
        _moveTo(TickMath.getSqrtPriceAtTick(t + 200));
        gasUsed[3] = _exit(BOB, vault.balanceOf(BOB), true);
        _step(60, 0);
        _moveTo(_sHat());
        _exit(ALICE, vault.balanceOf(ALICE), false);
        _push(vault.totalSupply());
        _push(vault.idle0());
        _push(vault.idle1());
    }

    function _base() internal pure returns (uint256[34] memory r) {
        r = [
            uint256(200009999999999999999),
            100000000124987501173,
            100005001313538281161,
            50000000062493750587,
            59808374326168002816,
            129951121069338340242,
            401055956227051490,
            57727480131807955310,
            72426701417750052584,
            0,
            0,
            0,
            0,
            13005766643253139,
            958678942399777478,
            39275952944110242855,
            60766644235208357099,
            2358064573395691,
            3648330855755140,
            2358064573395691,
            3648330855755140,
            29581027767439602,
            408800745783081045,
            57730833757329910720,
            72429959189521186230,
            0,
            0,
            0,
            0,
            uint256(int256(-62635974933418375)),
            485822600983997079,
            0,
            0,
            0
        ];
    }

    function test_scenario_matchesBase() public {
        _scenario();
        uint256[34] memory want = _base();
        assertEq(rec.length, want.length, "outcome count");
        for (uint256 i; i < want.length; i++) {
            assertEq(rec[i], want[i], vm.toString(i));
        }
        console.log("gas deposit(top-up) withdraw(partial) rebalance emergencyWithdraw");
        console.log(gasUsed[0], gasUsed[1], gasUsed[2], gasUsed[3]);
    }

    function _earn() internal {
        _noise(10, 60);
        _step(W, 0);
        _step(1, 0);
        _moveTo(_sHat());
    }

    function _reign(address curator) internal {
        _earn();
        _dep(BOB, 1e18, 1e18);
        Accountant acc = vault.accountant();
        vm.prank(address(vault));
        acc.checkpoint(curator);
    }

    function _directExit(address who) internal returns (uint256 fee, Accountant.Cut[] memory cuts) {
        uint256 sh = vault.balanceOf(who);
        Accountant acc = vault.accountant();
        uint160 s = _sHat();
        uint256 v = vault.totalValue();
        vm.prank(address(vault));
        (fee,,, cuts) = acc.onWithdraw(who, sh, sh, s, v);
    }

    function test_reign_checkpointOnlyVault() public {
        Accountant acc = vault.accountant();
        vm.expectRevert(Accountant.NotVault.selector);
        acc.checkpoint(CURATOR);
        vm.prank(address(vault));
        acc.checkpoint(CURATOR);
        assertEq(acc.reignCount(), 1);
        (address c, uint32 ts,,,,,) = acc.reigns(0);
        assertEq(c, CURATOR);
        assertEq(ts, block.timestamp);
    }

    function test_reign_noCheckpoints_allToCurator() public {
        _dep(ALICE, 1e20, 1e20);
        _earn();
        _earn();
        _dep(BOB, 1e18, 1e18);
        (uint256 fee, Accountant.Cut[] memory cuts) = _directExit(ALICE);
        assertGt(fee, 0, "fee");
        assertEq(cuts.length, 1);
        assertEq(cuts[0].curator, CURATOR);
        assertEq(cuts[0].amount, fee);
    }

    function test_reign_multi_splitsByReign() public {
        address c1 = address(0xC1);
        address c2 = address(0xC2);
        _dep(ALICE, 1e20, 1e20);
        _reign(c1);
        _reign(c2);
        _earn();
        _dep(BOB, 1e18, 1e18);
        assertEq(vault.accountant().getLp(ALICE).reign, 0);
        assertEq(vault.accountant().getLp(BOB).reign, 0);
        (uint256 fee, Accountant.Cut[] memory cuts) = _directExit(ALICE);
        assertGt(fee, 0, "fee");
        assertEq(cuts.length, 3);
        assertEq(cuts[0].curator, address(0), "before the first reign");
        assertEq(cuts[1].curator, c1);
        assertEq(cuts[2].curator, c2);
        uint256 sum = cuts[0].amount + cuts[1].amount + cuts[2].amount;
        assertLe(sum, fee);
        assertLt(fee - sum, 3);
        assertGt(cuts[1].amount, 0);
        assertGt(cuts[2].amount, 0);
    }

    function test_reign_entryAfterCheckpoint_skipsEarlierReigns() public {
        address carol = address(0xCA201);
        _fund(carol);
        _dep(ALICE, 1e20, 1e20);
        _reign(address(0xC1));
        _dep(carol, 5e19, 5e19);
        _reign(address(0xC2));
        _earn();
        _dep(BOB, 1e18, 1e18);
        assertEq(vault.accountant().getLp(carol).reign, 1);
        (uint256 fee, Accountant.Cut[] memory cuts) = _directExit(carol);
        assertGt(fee, 0, "fee");
        assertEq(cuts.length, 2);
        assertEq(cuts[0].curator, address(0xC1));
        assertEq(cuts[1].curator, address(0xC2));
        assertLe(cuts[0].amount + cuts[1].amount, fee);
        assertLt(fee - cuts[0].amount - cuts[1].amount, 2);
    }

    function _gasExit(uint256 extraReigns) internal returns (uint256 g) {
        Accountant acc = vault.accountant();
        for (uint256 i; i < extraReigns; i++) {
            vm.prank(address(vault));
            acc.checkpoint(address(uint160(0xC0 + i)));
            _step(60, 0);
        }
        _moveTo(_sHat());
        vm.cool(address(acc));
        uint256 c1 = currency1.balanceOf(CURATOR);
        uint256 sh = vault.balanceOf(ALICE);
        vm.prank(ALICE);
        g = gasleft();
        vault.withdraw(sh, ALICE);
        g -= gasleft();
        assertGt(currency1.balanceOf(CURATOR), c1, "fee paid");
    }

    function test_gas_exit_reigns() public {
        Accountant acc = vault.accountant();
        vm.prank(address(vault));
        acc.checkpoint(CURATOR);
        _dep(ALICE, 1e20, 1e20);
        _earn();
        _earn();
        uint256 snap = vm.snapshotState();
        uint256 g1 = _gasExit(0);
        vm.revertToState(snap);
        uint256 g10 = _gasExit(9);
        console.log("gas withdraw 1 reign, 10 reigns");
        console.log(g1, g10);
    }
}
