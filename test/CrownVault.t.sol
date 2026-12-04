// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, Vm, console} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Accountant} from "../src/Accountant.sol";
import {Vault} from "../src/Vault.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {VaultMath} from "../src/libraries/VaultMath.sol";
import {HookParams} from "./utils/HookParams.sol";
import {VaultClone} from "./utils/VaultClone.sol";
import {MockArena} from "./utils/MockArena.sol";

contract CrownVaultTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using CurrencyLibrary for Currency;

    ColosseoHook hook;
    MockArena arena;
    CrownVault vault;
    Vault plain;
    PoolId id;
    uint32 constant W = 600;
    address constant A = address(0xA);
    address constant B = address(0xB);
    address constant CURATOR = address(0xC0FFEE);
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);

    bytes32 constant EXIT_FEE = keccak256("ExitFee(address,uint256,uint256,int256,int256)");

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
        Accountant acc = new Accountant(manager, hook);
        arena = new MockArena();
        CrownVault impl = new CrownVault(manager, hook, acc);
        vault = CrownVault(LibClone.clone(address(impl), VaultClone.args(key, address(arena), 2000, 50, 50)));
        vault.initialize(-2000, 2000);
        plain = VaultClone.deploy(new Vault(manager, hook, acc), key, CURATOR, 2000, -2000, 2000, 50, 50);
        vm.startPrank(HookParams.ADMIN);
        hook.setRegistrar(address(vault), true);
        hook.setRegistrar(address(plain), true);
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
        MockERC20(Currency.unwrap(currency0)).approve(address(plain), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(plain), type(uint256).max);
        vm.stopPrank();
    }

    function _step(uint32 dt) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        hook.touch(key);
    }

    function _sHat() internal view returns (uint160 h) {
        (h,) = hook.closeState(id);
    }

    function _earn() internal {
        for (uint256 i; i < 10; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 60);
            swap(key, true, -4e19, "");
            swap(key, false, 4e19, "");
        }
        _step(W);
        _step(1);
        (uint160 s,,,) = manager.getSlot0(id);
        uint160 h = _sHat();
        if (s == h) return;
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: s > h, amountSpecified: -1e30, sqrtPriceLimitX96: h}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _dep(Vault v, address who, uint256 a) internal {
        vm.prank(who);
        v.deposit(a, a, 0);
    }

    function _crown(address c) internal {
        arena.setLeader(c);
        arena.checkpoint(vault, c);
    }

    function _previewCuts(address who) internal returns (uint256 fee, Accountant.Cut[] memory cuts) {
        _dep(vault, BOB, 1e18);
        uint256 snap = vm.snapshotState();
        uint256 sh = vault.balanceOf(who);
        uint256 v = vault.totalValue();
        uint160 s = _sHat();
        Accountant acc = vault.accountant();
        vm.prank(address(vault));
        (fee,,, cuts) = acc.onWithdraw(who, sh, sh, s, v);
        vm.revertToState(snap);
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return c.balanceOf(who);
    }

    function test_curator_followsLeader() public {
        assertEq(vault.arena(), address(arena));
        assertEq(vault.curator(), address(0));
        arena.setLeader(A);
        assertEq(vault.curator(), A);
        arena.setLeader(B);
        assertEq(vault.curator(), B);
    }

    function test_rebalance_onlyArena() public {
        _dep(vault, ALICE, 1e20);
        arena.setLeader(A);
        SwapParams memory sp = SwapParams({zeroForOne: true, amountSpecified: 0, sqrtPriceLimitX96: 0});
        address[3] memory callers = [A, ALICE, address(this)];
        for (uint256 i; i < callers.length; i++) {
            vm.prank(callers[i]);
            vm.expectRevert(CrownVault.NotArena.selector);
            vault.rebalance(-1000, 1000, sp);
        }
        arena.rebalance(vault, -1000, 1000, sp);
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1000);
    }

    function test_checkpoint_onlyArena() public {
        vm.prank(A);
        vm.expectRevert(CrownVault.NotArena.selector);
        vault.checkpoint(A);
        _dep(vault, ALICE, 1e20);
        _earn();
        _crown(A);
        Accountant acc = vault.accountant();
        assertEq(acc.reignCount(), 1);
        (address c, uint32 ts, uint256 idxFee,,,,) = acc.reigns(0);
        assertEq(c, A);
        assertEq(ts, block.timestamp);
        (uint256 fee,,,) = vault.idx();
        assertEq(idxFee, fee, "synced before checkpoint");
        assertGt(idxFee, 0);
    }

    uint256[2] internal pre;
    uint256[2] internal out;
    uint256[2] internal gross;

    function test_exit_splitsIntoPots() public {
        _dep(vault, ALICE, 1e20);
        _earn();
        _crown(A);
        _earn();
        _crown(B);
        _earn();
        (uint256 fee, Accountant.Cut[] memory cuts) = _previewCuts(ALICE);
        assertGt(fee, 0, "fee");
        assertEq(cuts.length, 3);
        assertEq(cuts[0].curator, address(0));
        assertEq(cuts[1].curator, A);
        assertEq(cuts[2].curator, B);
        assertGt(cuts[0].amount, 0, "pre-crown share");
        assertGt(cuts[1].amount + cuts[2].amount, 0);

        pre[0] = _bal(currency0, address(manager)) + vault.idle0();
        pre[1] = _bal(currency1, address(manager)) + vault.idle1();
        uint256 l0 = _bal(currency0, ALICE);
        uint256 sh = vault.balanceOf(ALICE);
        vm.recordLogs();
        vm.prank(ALICE);
        (out[0], out[1]) = vault.withdraw(sh, ALICE);
        _checkExitFeeLog(vm.getRecordedLogs());
        assertEq(_bal(currency0, ALICE) - l0, out[0], "lp0");
        gross[0] = pre[0] - _bal(currency0, address(manager)) - vault.idle0();
        gross[1] = pre[1] - _bal(currency1, address(manager)) - vault.idle1();
        _checkPots(fee, cuts);
    }

    function _checkPots(uint256 fee, Accountant.Cut[] memory cuts) internal view {
        uint256 total = cuts[0].amount + cuts[1].amount + cuts[2].amount;
        (uint256 f0, uint256 f1) = VaultMath.splitFee(fee, gross[0], gross[1], _sHat());
        for (uint256 i = 1; i < 3; i++) {
            assertEq(vault.pot0(cuts[i].curator), FullMath.mulDiv(f0, cuts[i].amount, total), "pot0");
            assertEq(vault.pot1(cuts[i].curator), FullMath.mulDiv(f1, cuts[i].amount, total), "pot1");
        }
        uint256 p0 = vault.pot0(A) + vault.pot0(B);
        uint256 p1 = vault.pot1(A) + vault.pot1(B);
        assertGt(p0 + p1, 0);
        assertEq(out[0] + p0, gross[0], "sum0");
        assertEq(out[1] + p1, gross[1], "sum1");
        assertGt(out[0] + out[1], gross[0] + gross[1] - f0 - f1, "refund");
        assertEq(_bal(currency0, address(vault)), vault.idle0() + p0, "no stuck0");
        assertEq(_bal(currency1, address(vault)), vault.idle1() + p1, "no stuck1");
    }

    function _checkExitFeeLog(Vm.Log[] memory logs) internal view {
        bool seen;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(vault) || logs[i].topics[0] != EXIT_FEE) continue;
            (uint256 e0, uint256 e1,,) = abi.decode(logs[i].data, (uint256, uint256, int256, int256));
            assertEq(e0, vault.pot0(A) + vault.pot0(B));
            assertEq(e1, vault.pot1(A) + vault.pot1(B));
            seen = true;
        }
        assertTrue(seen);
    }

    function test_claimFees_paysAndZeroes() public {
        _dep(vault, ALICE, 1e20);
        _crown(A);
        _earn();
        _earn();
        uint256 sh = vault.balanceOf(ALICE);
        vm.prank(ALICE);
        vault.withdraw(sh, ALICE);
        uint256 p0 = vault.pot0(A);
        uint256 p1 = vault.pot1(A);
        assertGt(p0 + p1, 0);
        vm.expectEmit(true, false, false, true, address(vault));
        emit CrownVault.FeesClaimed(A, p0, p1);
        vm.prank(A);
        (uint256 a0, uint256 a1) = vault.claimFees();
        assertEq(a0, p0);
        assertEq(a1, p1);
        assertEq(_bal(currency0, A), p0);
        assertEq(_bal(currency1, A), p1);
        assertEq(vault.pot0(A), 0);
        assertEq(vault.pot1(A), 0);
        vm.prank(A);
        (a0, a1) = vault.claimFees();
        assertEq(a0 + a1, 0);
        assertEq(_bal(currency0, A), p0);
    }

    function test_noLeader_noFee() public {
        _dep(vault, ALICE, 1e20);
        _earn();
        _earn();
        (uint256 fee, Accountant.Cut[] memory cuts) = _previewCuts(ALICE);
        assertGt(fee, 0, "fee owed");
        assertEq(cuts.length, 1);
        assertEq(cuts[0].curator, address(0));
        uint256 sh = vault.balanceOf(ALICE);
        vm.recordLogs();
        vm.prank(ALICE);
        vault.withdraw(sh, ALICE);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool seen;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(vault) || logs[i].topics[0] != EXIT_FEE) continue;
            (uint256 e0, uint256 e1,,) = abi.decode(logs[i].data, (uint256, uint256, int256, int256));
            assertEq(e0 + e1, 0);
            seen = true;
        }
        assertTrue(seen);
        assertEq(vault.pot0(address(0)) + vault.pot1(address(0)), 0);
        assertEq(_bal(currency0, address(vault)), vault.idle0());
        assertEq(_bal(currency1, address(vault)), vault.idle1());
    }

    function _gasExit(Vault v) internal returns (uint256 g) {
        _dep(v, ALICE, 1e20);
        _earn();
        _earn();
        uint256 sh = v.balanceOf(ALICE);
        vm.cool(address(v));
        vm.cool(address(v.accountant()));
        vm.prank(ALICE);
        g = gasleft();
        v.withdraw(sh, ALICE);
        g -= gasleft();
    }

    function test_gas_exit_crownVsPlain() public {
        uint256 snap = vm.snapshotState();
        _crown(A);
        uint256 gc = _gasExit(vault);
        assertGt(vault.pot0(A) + vault.pot1(A), 0);
        vm.revertToState(snap);
        Accountant acc = plain.accountant();
        vm.prank(address(plain));
        acc.checkpoint(CURATOR);
        uint256 c1 = _bal(currency1, CURATOR);
        uint256 gp = _gasExit(plain);
        assertGt(_bal(currency1, CURATOR), c1);
        console.log("gas withdraw crown, plain");
        console.log(gc, gp);
    }
}
