// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {FixedPointMathLib} from "solmate/src/utils/FixedPointMathLib.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {HookParams} from "./utils/HookParams.sol";
import {Vault} from "../src/Vault.sol";
import {Accountant} from "../src/Accountant.sol";
import {VaultMath} from "../src/libraries/VaultMath.sol";
import {VaultRef} from "./utils/VaultRef.sol";
import {VaultClone} from "./utils/VaultClone.sol";
import {LibClone} from "solady/utils/LibClone.sol";

contract VaultTest is Test, Deployers {
    using VaultRef for VaultRef.Lp;
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;
    using CurrencyLibrary for Currency;

    ColosseoHook hook;
    Vault vault;
    Vault impl;
    PoolId id;
    uint32 constant W = 600;
    int24 constant VLO = -2000;
    int24 constant VHI = 2000;
    uint16 constant REBAL_BPS = 50;
    uint16 constant DRIFT_BPS = 50;
    address constant CURATOR = address(0xC0FFEE);
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);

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

        impl = new Vault(manager, hook, new Accountant(manager, hook));
        vault = _newVault(2000, VLO, VHI, REBAL_BPS, DRIFT_BPS);
        _fund(ALICE);
        _fund(BOB);
    }

    function _newVault(uint16 perf, int24 lo, int24 hi, uint16 rebalBps, uint16 driftBps) internal returns (Vault v) {
        v = VaultClone.deploy(impl, key, CURATOR, perf, lo, hi, rebalBps, driftBps);
        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(address(v), true);
    }

    function _expectInitRevert(bytes memory args, bytes memory err) internal {
        Vault v = Vault(LibClone.clone(address(impl), args));
        vm.expectRevert(err);
        v.initialize(VLO, VHI);
    }

    function _ranges(Vault v, int24 lo, int24 hi) internal view returns (uint256) {
        return hook.rangeCount(keccak256(abi.encode(address(v), id, lo, hi)));
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).transfer(who, 1e24);
        MockERC20(Currency.unwrap(currency1)).transfer(who, 1e24);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(vault), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }

    function _bal(address who) internal view returns (uint256 b0, uint256 b1) {
        b0 = currency0.balanceOf(who);
        b1 = currency1.balanceOf(who);
    }

    function _deposit(address who, uint256 a0, uint256 a1) internal returns (uint256 shares) {
        vm.prank(who);
        shares = vault.deposit(a0, a1, 0);
    }

    function _withdraw(address who, uint256 shares) internal returns (uint256 o0, uint256 o1) {
        vm.prank(who);
        (o0, o1) = vault.withdraw(shares, who);
    }

    function _step(uint32 dt, int256 amount) internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + dt);
        if (amount != 0) swap(key, amount > 0, -(amount > 0 ? amount : -amount), "");
        else hook.touch(key);
    }

    function _withinDrift(uint256 bps) internal view returns (bool) {
        (uint160 s,,,) = manager.getSlot0(id);
        uint160 h = _sHat();
        uint256 p = uint256(s) * s * 10_000;
        uint256 q = uint256(h) * h;
        return p <= q * (10_000 + bps) && p >= q * (10_000 - bps);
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

    function _align() internal {
        if (!_withinDrift(DRIFT_BPS)) _moveTo(_sHat());
    }

    function _sHat() internal view returns (uint160 h) {
        (h,) = hook.closeState(id);
    }

    function _noise(uint256 rounds, uint32 dt) internal {
        for (uint256 i; i < rounds; i++) {
            _step(dt, 4e19);
            swap(key, false, 4e19, "");
        }
    }

    function test_vault_registersRange() public {
        assertEq(_ranges(vault, VLO, VHI), 0, "not registered before liquidity");
        _deposit(ALICE, 1e20, 1e20);
        assertEq(_ranges(vault, VLO, VHI), 1, "registered by the vault");
        (,, uint32 refs,,) = hook.ticks(id, VLO);
        assertEq(refs, 1);
        assertGt(vault.liquidity(), 0);
        _step(1, 0);
        _deposit(BOB, 1e20, 1e20);
        assertEq(_ranges(vault, VLO, VHI), 1, "top-up does not register again");
    }

    function test_vault_notRegistrar_reverts() public {
        vm.prank(HookParams.ADMIN);
        hook.setRegistrar(address(vault), false);
        vm.prank(ALICE);
        vm.expectRevert(ColosseoHook.NotRegistrar.selector);
        vault.deposit(1e20, 1e20, 0);
    }

    function test_vault_narrowRange_reverts() public {
        Vault v = _newVault(2000, -60, 60, REBAL_BPS, DRIFT_BPS);
        vm.startPrank(ALICE);
        MockERC20(Currency.unwrap(currency0)).approve(address(v), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(v), type(uint256).max);
        vm.expectRevert(ColosseoHook.TooNarrow.selector);
        v.deposit(1e20, 1e20, 0);
        vm.stopPrank();
    }

    function test_vault_roundTrip_sameBlock() public {
        (uint256 b0, uint256 b1) = _bal(ALICE);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        assertEq(vault.balanceOf(ALICE), sh);
        _withdraw(ALICE, sh);
        (uint256 a0, uint256 a1) = _bal(ALICE);
        assertApproxEqAbs(a0, b0, 2, "token0 back");
        assertApproxEqAbs(a1, b1, 2, "token1 back");
        assertEq(vault.totalSupply(), 0);
        assertEq(vault.liquidity(), 0);
        assertEq(_ranges(vault, VLO, VHI), 0, "deregistered when empty");
        (,, uint32 refs,,) = hook.ticks(id, VLO);
        assertEq(refs, 0);
    }

    function test_vault_sharesNonTransferable() public {
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        vm.prank(ALICE);
        vm.expectRevert(Vault.NonTransferable.selector);
        vault.transfer(BOB, sh);
    }

    function test_vault_feesCollectedToIdle() public {
        _deposit(ALICE, 1e20, 1e20);
        _noise(5, 30);
        assertEq(vault.idle0() + vault.idle1(), 0);
        _step(1, 0);
        _deposit(BOB, 1e18, 1e18);
        assertGt(vault.idle0() + vault.idle1(), 0, "fees collected");
    }

    function test_vault_twoLps_proRata() public {
        uint256 sa = _deposit(ALICE, 1e20, 1e20);
        uint256 sb = _deposit(BOB, 1e20, 1e20);
        assertApproxEqRel(sa, sb, 1e12);
        _noise(10, 30);
        _step(1, 0);
        uint256 v = vault.totalValue();
        (uint160 s,) = hook.closeState(id);
        uint256 vA = v * sa / vault.totalSupply();
        (uint256 b0, uint256 b1) = _bal(ALICE);
        _withdraw(ALICE, sa);
        (uint256 a0, uint256 a1) = _bal(ALICE);
        uint256 got = VaultMath.value0(a0 - b0, s, false) + (a1 - b1);
        assertApproxEqRel(got, vA, 1e15, "half the vault");
    }

    VaultRef.Lp refA;

    function _ctx() internal view returns (VaultRef.Ctx memory) {
        return VaultRef.Ctx({manager: manager, hook: hook, id: id, perfBps: 2000});
    }

    function _twin(uint256 a) internal {
        (uint256 b0, uint256 b1) = _bal(ALICE);
        uint128 l0 = manager.getPositionLiquidity(id, vault.positionKey());
        _deposit(ALICE, a, a);
        uint128 l = manager.getPositionLiquidity(id, vault.positionKey()) - l0;
        (uint256 a0, uint256 a1) = _bal(ALICE);
        refA.deposit(_ctx(), VLO, VHI, l, b0 - a0, b1 - a1);
    }

    function _assertTwin(uint256 tol) internal view {
        (int256 vc, int256 vf) = vault.accountant().pendingNet(ALICE);
        (int256 rc, int256 rf) = refA.net(_ctx());
        assertApproxEqAbs(vc, rc, tol, "netVault == reference");
        assertApproxEqAbs(vf, rf, tol, "netBenchmark == reference");
    }

    function test_account_opensOnDeposit() public {
        _deposit(ALICE, 1e20, 1e20);
        Accountant.Lp memory p = vault.accountant().getLp(ALICE);
        assertEq(p.entryTs, block.timestamp);
        assertGt(p.lF, 0);
        assertGt(p.x0Dep, 0);
        assertGt(p.y0Dep, 0);
        (int256 c, int256 f) = vault.accountant().pendingNet(ALICE);
        assertEq(c, 0);
        assertEq(f, 0);
    }

    function test_twin_shortHold() public {
        _twin(1e20);
        _noise(5, 30);
        _step(W, 3e19);
        _step(1, 0);
        _assertTwin(4);
    }

    function test_twin_longHold() public {
        _twin(1e20);
        _step(3600, 0);
        _noise(20, 60);
        _step(W, -5e19);
        _step(W, 0);
        _step(1, 0);
        (int256 vc,) = vault.accountant().pendingNet(ALICE);
        assertTrue(vc != 0);
        _assertTwin(4);
    }

    function testFuzz_twin_matchesReference(uint256 seed) public {
        _twin(1e20);
        uint256 n = bound(seed % 1000, 3, 15);
        for (uint256 i; i < n; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            int256 amt = int256((seed >> 32) % 2e20) - 1e20;
            _step(uint32(seed % 1500), amt);
            if ((seed >> 200) % 2 == 0) swap(key, amt < 0, -(amt > 0 ? amt : -amt), "");
            if ((seed >> 210) % 4 == 0) {
                _align();
                _deposit(BOB, 1e10, 1e10);
                refA.checkpoint(_ctx());
            }
        }
        _step(1, 0);
        _assertTwin(1e9);
    }

    function _value(uint256 a0, uint256 a1) internal view returns (uint256) {
        (uint160 s,) = hook.closeState(id);
        return VaultMath.value0(a0, s, false) + a1;
    }

    function _exit(address who, uint256 shares) internal returns (uint256 lpValue, uint256 feeValue) {
        (uint256 c0, uint256 c1) = _bal(CURATOR);
        (uint256 o0, uint256 o1) = _withdraw(who, shares);
        (uint256 c0b, uint256 c1b) = _bal(CURATOR);
        lpValue = _value(o0, o1);
        feeValue = _value(c0b - c0, c1b - c1);
    }

    function test_exit_sameBlock_paysZero() public {
        _noise(5, 30);
        _step(W, 0);
        vm.roll(block.number + 1);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        (uint256 lp, uint256 f) = _exit(ALICE, sh);
        assertEq(f, 0);
        assertGt(lp, 0);
        assertEq(vault.accountant().getLp(ALICE).entryTs, 0, "account closed");
    }

    function test_exit_neverInRange_paysZero() public {
        Vault v2 = _newVault(3000, 20000, 22000, REBAL_BPS, DRIFT_BPS);
        vm.startPrank(ALICE);
        MockERC20(Currency.unwrap(currency0)).approve(address(v2), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(v2), type(uint256).max);
        uint256 sh = v2.deposit(1e20, 0, 0);
        vm.stopPrank();
        _step(3600, 0);
        _noise(20, 30);
        _step(W, 0);
        _step(1, 0);
        (uint256 c0, uint256 c1) = _bal(CURATOR);
        vm.prank(ALICE);
        v2.withdraw(sh, ALICE);
        (uint256 c0b, uint256 c1b) = _bal(CURATOR);
        assertEq(c0b, c0);
        assertEq(c1b, c1);
    }

    function test_exit_win_matchesReference() public {
        _twin(1e20);
        _step(3600, 0);
        _noise(40, 60);
        _step(W, 0);
        _step(1, 0);
        uint256 sh = vault.balanceOf(ALICE);
        (uint256 want, int256 excess, int256 h) = vault.accountant().previewExitFee(ALICE, sh);
        assertGt(excess, 0, "beats benchmark");
        assertGt(h, 0, "beats HODL");
        assertGt(want, 0);
        (uint256 refFee, int256 refExcess, int256 refH) = refA.exitFee(_ctx(), refA.l);
        assertApproxEqAbs(excess, refExcess, 4, "excess vault == reference");
        assertApproxEqAbs(h, refH, 4, "H vault == reference");
        (, uint256 fee) = _exit(ALICE, sh);
        assertApproxEqAbs(fee, refFee, 8, "vault fee == reference fee");
        assertLe(fee, want, "never above the rule");
        assertApproxEqAbs(fee, want, 3, "split loses only rounding");
        assertLe(fee * 10_000, 2000 * uint256(h), "fee <= PERF * H");
    }

    function test_exit_loss_paysZero() public {
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        _step(3600, 0);
        _step(5, -6e20);
        _step(3 * W, 0);
        _step(1, 0);
        (uint256 want, int256 excess, int256 h) = vault.accountant().previewExitFee(ALICE, sh);
        assertEq(want, 0);
        assertTrue(excess <= 0 || h <= 0);
        (, uint256 fee) = _exit(ALICE, sh);
        assertEq(fee, 0);
    }

    function test_exit_partialEqualsFull() public {
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        _step(3600, 0);
        _noise(30, 60);
        _step(W, 0);
        _step(1, 0);
        uint256 snap = vm.snapshotState();
        (, uint256 full) = _exit(ALICE, sh);
        vm.revertToState(snap);
        (, uint256 half1) = _exit(ALICE, sh / 2);
        assertGt(vault.accountant().getLp(ALICE).entryTs, 0, "account kept");
        (, uint256 half2) = _exit(ALICE, vault.balanceOf(ALICE));
        assertGt(full, 0);
        assertApproxEqRel(half1 + half2, full, 1e12, "partial == full");
    }

    function test_exit_lateEntrant_ownH() public {
        uint256 sa = _deposit(ALICE, 1e20, 1e20);
        _step(3600, 0);
        _noise(100, 60);
        _step(W, 0);
        _step(1, 0);
        uint256 sb = _deposit(BOB, 1e20, 1e20);
        _step(3600, 0);
        _step(5, -8e19);
        _step(2 * W, 0);
        _step(1, 0);
        (uint256 wantA,, int256 hA) = vault.accountant().previewExitFee(ALICE, sa);
        (uint256 wantB,, int256 hB) = vault.accountant().previewExitFee(BOB, sb);
        assertGt(hA, hB, "ALICE's H includes her earlier fees");
        assertLe(hB, 0, "BOB lost vs HODL");
        assertEq(wantB, 0);
        (, uint256 feeB) = _exit(BOB, sb);
        assertEq(feeB, 0, "late entrant pays nothing");
        (, uint256 feeA) = _exit(ALICE, sa);
        assertLe(feeA, wantA);
        if (hA > 0) assertLe(feeA * 10_000, 2000 * uint256(hA));
    }

    function testFuzz_exit_rule(uint256 seed, uint256 frac) public {
        _deposit(ALICE, 1e20, 1e20);
        uint256 n = bound(seed % 1000, 3, 15);
        for (uint256 i; i < n; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            int256 amt = int256((seed >> 32) % 2e20) - 1e20;
            _step(uint32(seed % 1500), amt);
            if ((seed >> 200) % 2 == 0) swap(key, amt < 0, -(amt > 0 ? amt : -amt), "");
            if (i == n / 2) {
                _align();
                _deposit(BOB, 5e19, 5e19);
            }
        }
        _step(1, 0);
        _align();
        address who = seed % 2 == 0 ? ALICE : BOB;
        uint256 sh = vault.balanceOf(who);
        uint256 shares = bound(frac, 1, sh);
        (uint256 want,, int256 h) = vault.accountant().previewExitFee(who, shares);
        (uint256 lp, uint256 fee) = _exit(who, shares);
        assertLe(fee, want);
        if (want > 0) assertApproxEqAbs(fee, want, 3);
        if (h <= 0) assertEq(fee, 0);
        else assertLe(fee * 10_000 * sh, 2000 * uint256(h) * shares + sh * 10_000);
        if (shares > 1e9) assertGt(lp, 0);
    }

    function _rebalance(int24 lo, int24 hi, bool zfo, int256 amt) internal returns (uint256 cost) {
        SwapParams memory sp = SwapParams({
            zeroForOne: zfo,
            amountSpecified: amt,
            sqrtPriceLimitX96: zfo ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
        vm.prank(CURATOR);
        cost = vault.rebalance(lo, hi, sp);
    }

    function test_rebalance_onlyCurator() public {
        _deposit(ALICE, 1e20, 1e20);
        SwapParams memory sp;
        vm.prank(ALICE);
        vm.expectRevert(Vault.NotCurator.selector);
        vault.rebalance(-1000, 1000, sp);
    }

    function test_rebalance_booksSwapCost_movesRange() public {
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        _step(3600, 0);
        _noise(5, 60);
        _step(W, 0);
        _step(1, 0);
        uint128 lF = vault.accountant().getLp(ALICE).lF;
        Accountant.PnlSinceEntry memory t0 = vault.accountant().pendingPnlSinceEntry(ALICE);
        uint256 cost = _rebalance(-1000, 1400, true, -2e19);
        assertGt(cost, 0, "swap fee + impact cost at P-hat");
        assertLt(cost, 2e19 / 20, "bounded: fee + impact on the remaining depth");
        assertEq(_ranges(vault, VLO, VHI), 0, "old range deregistered");
        assertEq(_ranges(vault, -1000, 1400), 1, "new range registered");
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1400);
        assertGt(vault.liquidity(), 0);
        Accountant.PnlSinceEntry memory t1 = vault.accountant().pendingPnlSinceEntry(ALICE);
        assertApproxEqAbs(t1.rebalanceCost, t0.rebalanceCost + cost, 2, "cost booked to the LP");
        assertEq(vault.accountant().getLp(ALICE).lF, lF, "benchmark not resized");
        assertGe(t1.benchmarkFees, t0.benchmarkFees, "benchmark earns the swap's fees too");
        _align();
        (uint256 o0, uint256 o1) = _withdraw(ALICE, sh);
        assertGt(o0 + o1, 0);
        assertEq(vault.totalSupply(), 0);
    }

    VaultRef.Lp refB;
    bytes32 constant SALT_B = bytes32(uint256(11));

    function test_rebalance_rollGaming_perLpBeatsPerPosition() public {
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        _step(3600, 0);
        _step(5, -4e20);
        _step(3 * W, 0);
        _step(1, 0);
        (, int24 tick,,) = manager.getSlot0(id);
        int24 lo = ((tick - 1500) / 10) * 10;
        int24 hi = ((tick + 1500) / 10) * 10;
        _rebalance(lo, hi, false, -int256(1e18));
        uint128 lB = vault.liquidity();
        BalanceDelta dB = modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({tickLower: lo, tickUpper: hi, liquidityDelta: int256(uint256(lB)), salt: SALT_B}),
            ""
        );
        refB.deposit(_ctx(), lo, hi, lB, uint256(int256(-dB.amount0())), uint256(int256(-dB.amount1())));
        _step(3600, 0);
        _noise(60, 60);
        _step(W, 0);
        _step(1, 0);

        (uint256 perPositionFee,,) = refB.exitFee(_ctx(), refB.l);
        (, uint256 vaultFee) = _exit(ALICE, sh);
        assertGt(perPositionFee, 0, "per-position account charges B's win");
        assertLt(vaultFee, perPositionFee, "per-LP account nets A's loss");
        assertEq(vaultFee, 0);
    }

    function _setCap(uint16 bps) internal {
        address acc = address(vault.accountant());
        Vault tmp = _newVault(2000, VLO, VHI, bps, DRIFT_BPS);
        vm.etch(address(vault), address(tmp).code);
        assertEq(vault.MAX_REBAL_COST_BPS(), bps);
        assertEq(address(vault.accountant()), acc);
    }

    function _tryRebalance(int24 lo, int24 hi, int256 amt) internal returns (bool ok, uint256 c, uint256 v) {
        SwapParams memory sp =
            SwapParams({zeroForOne: true, amountSpecified: amt, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1});
        vm.prank(CURATOR);
        try vault.rebalance(lo, hi, sp) returns (uint256 cost) {
            return (true, cost, 0);
        } catch (bytes memory e) {
            assertEq(bytes4(e), Vault.RebalCostTooHigh.selector, "cap error");
            assembly {
                c := mload(add(e, 36))
                v := mload(add(e, 68))
            }
        }
    }

    function test_ctor_rebalCap_bounded() public {
        Vault v = _newVault(2000, VLO, VHI, 1000, DRIFT_BPS);
        assertEq(v.MAX_REBAL_COST_BPS(), 1000);
        _expectInitRevert(
            VaultClone.args(key, CURATOR, 2000, 1001, DRIFT_BPS),
            abi.encodeWithSelector(Vault.RebalCapTooHigh.selector, uint16(1001))
        );
        assertEq(vault.MAX_REBAL_COST_BPS(), 50, "default");
    }

    function test_rebalance_zeroCap_noSwapPasses() public {
        _deposit(ALICE, 1e20, 1e20);
        _step(60, 0);
        _setCap(0);
        (bool ok, uint256 c,) = _tryRebalance(-1000, 1400, 0);
        assertTrue(ok);
        assertEq(c, 0);
        assertEq(vault.tickLower(), -1000);
    }

    function test_rebalance_costCap_boundary() public {
        _deposit(ALICE, 1e20, 1e20);
        _deposit(BOB, 5e19, 5e19);
        _step(3600, 0);
        _noise(5, 60);
        _step(W, 0);
        _step(1, 0);
        uint256 tv = vault.totalValue();

        _setCap(0);
        (bool ok, uint256 cost, uint256 value) = _tryRebalance(-1000, 1400, -2e19);
        assertFalse(ok, "cap 0 reverts on any loss");
        assertGt(cost, 0);
        assertApproxEqRel(value, tv, 1e15, "value at P-hat before the swap (incl. just-collected fees)");
        uint256 b = (cost * 10_000 + value - 1) / value;
        assertGt(b, 1, "boundary above 1 bp");
        assertLe(b, REBAL_BPS, "a normal swap fits the default cap");

        _setCap(uint16(b - 1));
        (bool ok2, uint256 cost2, uint256 value2) = _tryRebalance(-1000, 1400, -2e19);
        assertFalse(ok2, "reverts just below the boundary");
        assertEq(cost2, cost);
        assertEq(value2, value);

        _setCap(uint16(b));
        Accountant.PnlSinceEntry memory a0 = vault.accountant().pendingPnlSinceEntry(ALICE);
        Accountant.PnlSinceEntry memory b0 = vault.accountant().pendingPnlSinceEntry(BOB);
        (bool ok3, uint256 cost3,) = _tryRebalance(-1000, 1400, -2e19);
        assertTrue(ok3, "passes at the boundary");
        assertEq(cost3, cost, "same swap");
        assertEq(vault.tickLower(), -1000);
        Accountant.PnlSinceEntry memory a1 = vault.accountant().pendingPnlSinceEntry(ALICE);
        Accountant.PnlSinceEntry memory b1 = vault.accountant().pendingPnlSinceEntry(BOB);
        assertApproxEqAbs(
            a1.rebalanceCost + b1.rebalanceCost - a0.rebalanceCost - b0.rebalanceCost, cost, 2, "cost booked to net_c"
        );
        assertApproxEqAbs(
            a1.rebalanceCost - a0.rebalanceCost,
            cost * vault.balanceOf(ALICE) / vault.totalSupply(),
            2,
            "pro rata by shares"
        );
    }

    function test_rebalance_aboveDefaultCap_reverts() public {
        _deposit(ALICE, 1e20, 1e20);
        _step(60, 0);
        _step(1, 0);
        bytes32 pk = vault.positionKey();
        uint128 l = vault.liquidity();
        (bool ok, uint256 cost, uint256 value) = _tryRebalance(-1000, 1400, -9e19);
        assertFalse(ok);
        assertGt(cost * 10_000, value * REBAL_BPS, "above 50 bp");
        assertEq(vault.positionKey(), pk, "range unchanged");
        assertEq(vault.liquidity(), l);
        assertEq(vault.accountant().pendingPnlSinceEntry(ALICE).rebalanceCost, 0, "nothing booked");
    }

    function _ePrime(address who) internal view returns (int256) {
        (, int256 excess,) = vault.accountant().previewExitFee(who, vault.balanceOf(who));
        return excess - int256(vault.accountant().getLp(who).hwmCarry);
    }

    function _twinExit(uint256 shares) internal returns (uint256 fee) {
        uint256 sh = vault.balanceOf(ALICE);
        (, fee) = _exit(ALICE, shares);
        refA.exitPart(_ctx(), sh - shares, sh);
    }

    function _assertCarry(uint256 tol) internal view {
        assertApproxEqAbs(vault.accountant().getLp(ALICE).hwmCarry, refA.hwmCarry, tol, "carry vault == reference");
    }

    function _loss() internal {
        _step(3600, 0);
        _step(5, -5e19);
        _step(3 * W, 0);
        _step(1, 0);
    }

    function test_topUp_carriesHurdle_matchesReference() public {
        _twin(1e20);
        _step(3600, 0);
        _noise(40, 60);
        _step(W, 0);
        _step(1, 0);
        (int256 netVault, int256 netBenchmark) = vault.accountant().pendingNet(ALICE);
        assertGt(netBenchmark, 0, "benchmark earned");
        int256 e0 = _ePrime(ALICE);
        assertEq(vault.accountant().getLp(ALICE).hwmCarry, 0);

        _twin(2e20);
        Accountant.Lp memory p = vault.accountant().getLp(ALICE);
        assertGt(p.hwmCarry, 0, "hurdle crystallised");
        assertEq(p.benchmarkFeesAcc, 0);
        assertEq(p.benchmarkLvrAcc, 0);
        _assertCarry(4);
        (int256 netVault1,) = vault.accountant().pendingNet(ALICE);
        assertApproxEqAbs(
            netVault1,
            netVault,
            uint256(netVault > 0 ? netVault : -netVault) / 10 + 1e12,
            "curator side stays cumulative"
        );
        assertLe(_ePrime(ALICE), e0 + 4, "a top-up never forgives");

        _noise(20, 60);
        _step(W, 0);
        _step(1, 0);
        _assertTwin(8);
        uint256 sh = vault.balanceOf(ALICE);
        (uint256 want,,) = vault.accountant().previewExitFee(ALICE, sh);
        (uint256 refFee,,) = refA.exitFee(_ctx(), refA.l);
        assertApproxEqAbs(want, refFee, 16, "fee vault == reference");
    }

    function test_topUp_shortHold_noCarry() public {
        _twin(1e20);
        _noise(5, 30);
        _step(W, 3e19);
        _step(1, 0);
        _align();
        _twin(1e20);
        assertEq(vault.accountant().getLp(ALICE).hwmCarry, 0);
        _assertCarry(0);
        _step(1, 0);
        _assertTwin(8);
    }

    function _underWaterTopUp(uint256 rounds) internal returns (uint256 lossAlone, uint256 merged, uint256 fresh) {
        uint256 sa = _deposit(ALICE, 1e20, 1e20);
        _loss();
        int256 e0 = _ePrime(ALICE);
        assertLt(e0, 0, "under water");
        uint256 snap = vm.snapshotState();

        _deposit(BOB, 2e20, 2e20);
        _recover(rounds);
        (, lossAlone) = _exit(ALICE, sa);
        vm.revertToState(snap);

        _deposit(ALICE, 2e20, 2e20);
        assertLe(_ePrime(ALICE), e0, "deficit kept at the merge");
        (uint256 feeNow,,) = vault.accountant().previewExitFee(ALICE, vault.balanceOf(ALICE));
        assertEq(feeNow, 0, "no fee at a top-up");
        uint256 sb = _deposit(BOB, 2e20, 2e20);
        _recover(rounds);
        (, merged) = _exit(ALICE, vault.balanceOf(ALICE));
        (, fresh) = _exit(BOB, sb);
        emit log_named_uint("loss lot alone", lossAlone);
        emit log_named_uint("merged", merged);
        emit log_named_uint("fresh new lot", fresh);
    }

    function test_topUp_underWater_lossEarnedBackFirst() public {
        (uint256 lossAlone, uint256 merged, uint256 fresh) = _underWaterTopUp(15);
        assertEq(lossAlone, 0, "loss lot still under water");
        assertGt(fresh, 0, "the new lot wins");
        assertLt(merged, fresh, "the loss is earned back before any fee");
    }

    function test_topUp_underWater_neverBelowLossLot() public {
        (uint256 lossAlone, uint256 merged, uint256 fresh) = _underWaterTopUp(80);
        assertGt(lossAlone, 0, "loss lot recovered");
        assertGe(merged, lossAlone, "never below the loss lot alone");
        assertLe(merged, lossAlone + fresh, "never above separate lots");
    }

    function _recover(uint256 rounds) internal {
        _step(3600, 0);
        _noise(rounds, 60);
        _step(W, 0);
        _step(1, 0);
    }

    function test_partialExit_keepsHwm_laterExitMatchesFull() public {
        _deposit(ALICE, 1e20, 1e20);
        _deposit(BOB, 1e20, 1e20);
        _recover(5);
        _deposit(ALICE, 1e20, 1e20);
        _deposit(BOB, 1e20, 1e20);
        _loss();
        assertLt(_ePrime(ALICE), 0, "under water");
        uint256 carryBefore = vault.accountant().getLp(ALICE).hwmCarry;
        assertGt(carryBefore, 0);
        uint256 sa = vault.balanceOf(ALICE);
        (, uint256 fee1) = _exit(ALICE, sa * 2 / 5);
        assertEq(fee1, 0, "under water: no fee");
        uint256 saRem = vault.balanceOf(ALICE);
        assertEq(
            vault.accountant().getLp(ALICE).hwmCarry, (carryBefore * saRem + sa - 1) / sa, "carry scaled, rounded up"
        );
        _recover(120);
        uint256 sb = vault.balanceOf(BOB);
        (, uint256 feeA) = _exit(ALICE, saRem);
        (, uint256 feeB) = _exit(BOB, sb);
        assertGt(feeB, 0, "recovered");
        assertApproxEqRel(feeA * sb, feeB * saRem, 1e13, "later exit == its share of one full exit");
    }

    function testFuzz_twin_topUpPartial(uint256 seed) public {
        _twin(1e20);
        uint256 n = bound(seed % 1000, 4, 16);
        for (uint256 i; i < n; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            int256 amt = int256((seed >> 32) % 2e20) - 1e20;
            _step(uint32(seed % 1500), amt);
            if ((seed >> 200) % 2 == 0) swap(key, amt < 0, -(amt > 0 ? amt : -amt), "");
            uint256 op = (seed >> 210) % 6;
            if (op == 0) {
                _align();
                _deposit(BOB, 1e10, 1e10);
                refA.checkpoint(_ctx());
            } else if (op == 1) {
                _step(1, 0);
                _align();
                _twin(1e18 + (seed >> 100) % 2e20);
            } else if (op == 2) {
                _step(1, 0);
                _align();
                uint256 sh = vault.balanceOf(ALICE);
                _twinExit(bound(seed >> 120, 1, sh - sh / 10));
            }
        }
        _step(1, 0);
        _align();
        _assertTwin(1e9);
        _assertCarry(1e9);
        uint256 sh = vault.balanceOf(ALICE);
        uint256 part = bound(seed >> 40, 1, sh);
        (uint256 want, int256 excess, int256 h) = vault.accountant().previewExitFee(ALICE, part);
        (uint256 refFee, int256 refExcess, int256 refH) = refA.exitFee(_ctx(), uint128(uint256(refA.l) * part / sh));
        assertApproxEqAbs(excess, refExcess, 1e9, "excess");
        int256 eP = excess - int256(vault.accountant().getLp(ALICE).hwmCarry);
        if (eP + 1e9 < (h < refH ? h : refH)) assertApproxEqAbs(want, refFee, 1e9, "fee");
        uint256 fee = _twinExit(part);
        assertLe(fee, want, "fee <= rule");
        if (h <= 0) assertEq(fee, 0);
        else assertLe(fee * 10_000 * sh, 2000 * uint256(h) * part + sh * 10_000, "fee <= PERF * phi * H");
    }

    function test_ctor_driftCap_bounded() public {
        Vault v = _newVault(2000, VLO, VHI, REBAL_BPS, 1000);
        assertEq(v.MAX_DRIFT_BPS(), 1000);
        _expectInitRevert(
            VaultClone.args(key, CURATOR, 2000, REBAL_BPS, 1001), abi.encodePacked(Vault.DriftCapTooHigh.selector)
        );
        assertEq(vault.MAX_DRIFT_BPS(), 50, "default");
    }

    function _driftBounds(uint256 bps) internal view returns (uint160 up, uint160 dn) {
        uint256 q = uint256(_sHat()) * _sHat();
        up = uint160(FixedPointMathLib.sqrt(q * (10_000 + bps) / 10_000));
        uint256 t = (q * (10_000 - bps) + 9_999) / 10_000;
        uint256 r = FixedPointMathLib.sqrt(t);
        dn = uint160(r * r < t ? r + 1 : r);
    }

    function _assertGuard(uint160 sqrtP, bool ok) internal {
        uint256 snap = vm.snapshotState();
        _moveTo(sqrtP);
        (uint160 s,,,) = manager.getSlot0(id);
        assertEq(s, sqrtP, "live price set");
        assertEq(_withinDrift(DRIFT_BPS), ok, "oracle agrees");
        uint256 sh = vault.balanceOf(ALICE);
        if (!ok) {
            vm.expectRevert(Vault.Drift.selector);
            _deposit(BOB, 1e19, 1e19);
            vm.expectRevert(Vault.Drift.selector);
            _withdraw(ALICE, sh / 2);
        } else {
            assertGt(_deposit(BOB, 1e19, 1e19), 0);
            (uint256 o0, uint256 o1) = _withdraw(ALICE, sh / 2);
            assertGt(o0 + o1, 0);
        }
        vm.revertToState(snap);
    }

    function test_drift_boundary() public {
        _deposit(ALICE, 1e20, 1e20);
        (uint160 up, uint160 dn) = _driftBounds(DRIFT_BPS);
        _assertGuard(up - 1, true);
        _assertGuard(up + 1, false);
        _assertGuard(dn + 1, true);
        _assertGuard(dn - 1, false);
        _assertGuard(_sHat(), true);
    }

    function testFuzz_drift_matchesExactBound(uint256 x) public {
        _deposit(ALICE, 1e20, 1e20);
        uint256 h = _sHat();
        uint160 s = uint160(bound(x, h * 9960 / 10_000, h * 10_040 / 10_000));
        _moveTo(s);
        vm.prank(BOB);
        try vault.deposit(1e19, 1e19, 0) {
            assertTrue(_withinDrift(DRIFT_BPS), "never lenient");
        } catch (bytes memory e) {
            assertEq(bytes4(e), Vault.Drift.selector);
            uint256 p = uint256(s) * s * 1e12;
            uint256 q = h * h;
            uint256 b = uint256(DRIFT_BPS) * 1e8;
            bool inside = p <= q * (1e12 + b - 1e4) && p >= q * (1e12 - b + 1e4);
            assertFalse(inside, "refused well inside the cap");
        }
    }

    function test_drift_onPriceNotSqrt() public {
        _deposit(ALICE, 1e20, 1e20);
        int24 t = TickMath.getTickAtSqrtPrice(_sHat());
        assertEq(TickMath.getSqrtPriceAtTick(t), _sHat(), "P-hat sits on a tick");
        _assertGuard(TickMath.getSqrtPriceAtTick(t + 49), true);
        _assertGuard(TickMath.getSqrtPriceAtTick(t + 50), false);
        _assertGuard(TickMath.getSqrtPriceAtTick(t - 50), true);
        _assertGuard(TickMath.getSqrtPriceAtTick(t - 51), false);
    }

    function test_drift_clearsWhenPHatCatchesUp() public {
        _deposit(ALICE, 1e20, 1e20);
        _step(1, 3e19);
        _step(1, 0);
        assertFalse(_withinDrift(DRIFT_BPS));
        vm.expectRevert(Vault.Drift.selector);
        _deposit(BOB, 1e19, 1e19);
        _step(2 * W, 0);
        assertTrue(_withinDrift(DRIFT_BPS));
        assertGt(_deposit(BOB, 1e19, 1e19), 0);
    }

    function test_emergencyWithdraw_bypassesGuard_worseOfFee() public {
        _deposit(ALICE, 1e20, 1e20);
        _deposit(BOB, 1e20, 1e20);
        _step(3600, 0);
        _noise(40, 60);
        _step(W, 0);
        _step(1, 0);
        uint256 sh = vault.balanceOf(ALICE);

        uint256 snap = vm.snapshotState();
        _moveTo(_sHat());
        (uint256 want,,) = vault.accountant().previewExitFee(ALICE, sh);
        assertGt(want, 0, "a winning hold");
        uint256[4] memory a = _exitPaid(sh, false);
        vm.revertToState(snap);
        _moveTo(_sHat());
        uint256[4] memory b = _exitPaid(sh, true);
        for (uint256 i; i < 4; i++) {
            assertEq(a[i], b[i], "same tokens out, same fee");
        }
        vm.revertToState(snap);

        int24 t = TickMath.getTickAtSqrtPrice(_sHat());
        for (uint256 k; k < 2; k++) {
            snap = vm.snapshotState();
            _moveTo(TickMath.getSqrtPriceAtTick(k == 0 ? t + 200 : t - 200));
            vm.expectRevert(Vault.Drift.selector);
            _withdraw(ALICE, sh);
            (want,,) = vault.accountant().previewExitFee(ALICE, sh);
            b = _exitPaid(sh, true);
            assertGt(b[0] + b[1], 0, "LP gets out");
            assertEq(vault.balanceOf(ALICE), 0);
            assertGe(_value(b[2], b[3]) + 3, want, "never below the fee at P-hat");
            vm.revertToState(snap);
        }
    }

    function test_emergencyWithdraw_hBindsAtLive_paysMore() public {
        _deposit(ALICE, 1e20, 1e20);
        _deposit(BOB, 1e20, 1e20);
        _step(3600, 0);
        _noise(40, 60);
        _step(5, -5e19);
        _step(3 * W, 0);
        _step(W, 0);
        _step(1, 0);
        uint256 sh = vault.balanceOf(ALICE);
        (uint256 want, int256 excess, int256 h) = vault.accountant().previewExitFee(ALICE, sh);
        assertGt(want, 0);
        assertLt(h, excess - int256(vault.accountant().getLp(ALICE).hwmCarry), "H binds at P-hat");
        _moveTo(TickMath.getSqrtPriceAtTick(0));
        vm.expectRevert(Vault.Drift.selector);
        _withdraw(ALICE, sh);
        uint256[4] memory b = _exitPaid(sh, true);
        assertGt(_value(b[2], b[3]), want + want / 20, "fee at the live price, > 5% above the fee at P-hat");
    }

    function _exitPaid(uint256 sh, bool emergency) internal returns (uint256[4] memory r) {
        (uint256 c0, uint256 c1) = _bal(CURATOR);
        vm.prank(ALICE);
        (r[0], r[1]) = emergency ? vault.emergencyWithdraw(sh, ALICE) : vault.withdraw(sh, ALICE);
        (uint256 c0b, uint256 c1b) = _bal(CURATOR);
        r[2] = c0b - c0;
        r[3] = c1b - c1;
    }

    function test_argsRoundTrip() public view {
        assertEq(address(vault.poolManager()), address(manager));
        assertEq(address(vault.hook()), address(hook));
        assertEq(vault.curator(), CURATOR);
        assertEq(vault.perfBps(), 2000);
        assertEq(vault.MAX_REBAL_COST_BPS(), REBAL_BPS);
        assertEq(vault.MAX_DRIFT_BPS(), DRIFT_BPS);
        assertEq(PoolId.unwrap(vault.id()), PoolId.unwrap(id));
        assertEq(vault.tickLower(), VLO);
        assertEq(vault.tickUpper(), VHI);
        assertEq(vault.name(), "Colosseo vault share");
        assertEq(vault.symbol(), "COLV");
        assertEq(vault.decimals(), 18);
    }

    function test_accountant_createdByClone() public view {
        Accountant acc = vault.accountant();
        assertEq(address(acc), vm.computeCreateAddress(address(vault), 1), "CREATE from the vault, nonce 1");
        assertGt(address(acc).code.length, 0);
        assertEq(address(acc.vault()), address(vault));
        assertEq(PoolId.unwrap(acc.id()), PoolId.unwrap(id));
        assertEq(acc.perfBps(), 2000);
        assertEq(address(acc.hook()), address(hook));
        assertEq(address(acc.poolManager()), address(manager));
    }

    function test_initialize_onlyOnce() public {
        vm.expectRevert(Vault.AlreadyInitialized.selector);
        vault.initialize(-10, 10);
        vm.expectRevert(Vault.AlreadyInitialized.selector);
        impl.initialize(-10, 10);
    }

    function test_initialize_nativeUnsupported() public {
        PoolKey memory k = key;
        k.currency0 = Currency.wrap(address(0));
        _expectInitRevert(
            VaultClone.args(k, CURATOR, 2000, REBAL_BPS, DRIFT_BPS), abi.encodePacked(Vault.NativeUnsupported.selector)
        );
    }

    function test_initialize_perfTooHigh() public {
        uint16 bad = vault.MAX_PERF_BPS() + 1;
        _expectInitRevert(
            VaultClone.args(key, CURATOR, bad, REBAL_BPS, DRIFT_BPS),
            abi.encodeWithSelector(Vault.PerfTooHigh.selector, bad)
        );
    }

    function test_initialize_idMismatch_reverts() public {
        bytes memory args = abi.encodePacked(
            CURATOR,
            bytes32(uint256(1)),
            Currency.unwrap(key.currency0),
            Currency.unwrap(key.currency1),
            key.fee,
            key.tickSpacing,
            uint16(2000),
            REBAL_BPS,
            DRIFT_BPS
        );
        _expectInitRevert(args, abi.encodePacked(Vault.BadPoolId.selector));
    }

    function test_domainSeparator_perClone() public {
        Vault other = _newVault(2000, VLO, VHI, REBAL_BPS, DRIFT_BPS);
        assertTrue(other.DOMAIN_SEPARATOR() != vault.DOMAIN_SEPARATOR());
        assertTrue(vault.DOMAIN_SEPARATOR() != impl.DOMAIN_SEPARATOR());
    }

    function _lvrIn(int24 lo, int24 hi) internal view returns (uint256 x) {
        (x,) = hook.lvrGrowthInside(id, lo, hi);
    }

    function _lvrIdx() internal view returns (uint256 x) {
        (, x,,) = vault.idx();
    }

    function test_e2e_meterMatchesBooking() public {
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        uint256 a0 = _lvrIn(VLO, VHI);
        assertEq(vault.lvrInsideSnapX128(), a0, "snap at registration");
        uint128 l0 = vault.liquidity();

        _step(3600, 0);
        _noise(10, 60);
        _step(5, -5e19);
        _step(3 * W, 0);
        _step(1, 0);
        uint256 a1 = _lvrIn(VLO, VHI);
        assertGt(a1, a0, "range took LVR");
        uint256 want = FullMath.mulDivRoundingUp(l0, a1 - a0, FixedPoint128.Q128);

        SwapParams memory sp =
            SwapParams({zeroForOne: false, amountSpecified: -1e18, sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1});
        vm.prank(CURATOR);
        vault.rebalance(-1000, 1400, sp);
        assertApproxEqAbs(FullMath.mulDiv(_lvrIdx(), sh, FixedPoint128.Q128), want, 2, "range A booked");
        assertEq(_ranges(vault, VLO, VHI), 0);
        assertEq(_ranges(vault, -1000, 1400), 1);
        uint256 b0 = _lvrIn(-1000, 1400);
        assertEq(vault.lvrInsideSnapX128(), b0, "snap at the new range");
        uint128 l1 = vault.liquidity();

        _step(3600, 0);
        _noise(10, 60);
        _step(5, 4e19);
        _step(3 * W, 0);
        _step(1, 0);
        uint256 b1 = _lvrIn(-1000, 1400);
        assertGt(b1, b0, "range B took LVR");
        want += FullMath.mulDivRoundingUp(l1, b1 - b0, FixedPoint128.Q128);

        _align();
        _withdraw(ALICE, sh / 2);
        assertApproxEqAbs(FullMath.mulDiv(_lvrIdx(), sh, FixedPoint128.Q128), want, 4, "both ranges booked");
        assertApproxEqAbs(vault.accountant().getLp(ALICE).vaultLvrAcc, want - want / 2, 4, "accountant booked");

        _withdraw(ALICE, vault.balanceOf(ALICE));
        assertEq(vault.totalSupply(), 0);
        assertEq(_ranges(vault, -1000, 1400), 0, "deregistered on the last exit");
    }

    function _migrate(Vault from, Vault to, address who, uint256 shares, uint256 minOut) internal returns (uint256) {
        vm.prank(who);
        return from.migrate(shares, to, minOut);
    }

    function _claims(Vault v) internal view returns (uint256) {
        return manager.balanceOf(address(v), currency0.toId()) + manager.balanceOf(address(v), currency1.toId());
    }

    function test_migrate_full_netOnly() public {
        Vault dest = _newVault(2000, -1000, 1400, REBAL_BPS, DRIFT_BPS);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        uint256 v = vault.totalValue();
        (uint256 b0, uint256 b1) = _bal(ALICE);
        uint256 m0 = currency0.balanceOf(address(manager));
        uint256 m1 = currency1.balanceOf(address(manager));

        uint256 out = _migrate(vault, dest, ALICE, sh, 1);

        assertEq(vault.balanceOf(ALICE), 0);
        assertEq(vault.totalSupply(), 0);
        assertEq(vault.liquidity(), 0);
        assertEq(_ranges(vault, VLO, VHI), 0, "source deregistered");
        assertEq(dest.balanceOf(ALICE), out);
        assertEq(_ranges(dest, -1000, 1400), 1, "dest registered");
        (uint256 a0, uint256 a1) = _bal(ALICE);
        assertEq(a0, b0, "no token0 to the LP");
        assertEq(a1, b1, "no token1 to the LP");
        assertEq(_claims(vault) + _claims(dest), 0, "claims settled");
        assertGt(dest.idle0() + dest.idle1(), 0, "leftover to idle");
        assertEq(m0 - currency0.balanceOf(address(manager)), dest.idle0(), "only leftover token0 leaves");
        assertEq(m1 - currency1.balanceOf(address(manager)), dest.idle1(), "only leftover token1 leaves");
        assertApproxEqRel(dest.totalValue(), v, 1e15, "value carried");
        assertLe(out, dest.totalValue(), "leftover haircut");
        assertEq(dest.accountant().getLp(ALICE).entryTs, block.timestamp, "dest booked");
        assertEq(vault.accountant().getLp(ALICE).entryTs, 0, "source closed");
    }

    function test_migrate_sameRange_matchesDeposit() public {
        Vault dest = _newVault(2000, VLO, VHI, REBAL_BPS, DRIFT_BPS);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        uint256 out = _migrate(vault, dest, ALICE, sh, 0);
        assertApproxEqRel(out, sh, 1e14, "same shares as a deposit");
        assertLe(out, sh, "priced at the worse of spot and TWAP");
        assertLe(dest.idle0() + dest.idle1(), 2, "no leftover");
    }

    function test_migrate_partial() public {
        Vault dest = _newVault(2000, -1000, 1400, REBAL_BPS, DRIFT_BPS);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        _migrate(vault, dest, ALICE, sh / 2, 0);
        assertEq(vault.balanceOf(ALICE), sh - sh / 2);
        assertGt(vault.liquidity(), 0);
        assertEq(_ranges(vault, VLO, VHI), 1, "source still registered");
        assertGt(dest.balanceOf(ALICE), 0);
        assertEq(_claims(vault) + _claims(dest), 0);
    }

    function test_migrate_existingDestLpsNotDiluted() public {
        Vault dest = _newVault(2000, -1000, 1400, REBAL_BPS, DRIFT_BPS);
        vm.startPrank(BOB);
        MockERC20(Currency.unwrap(currency0)).approve(address(dest), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(dest), type(uint256).max);
        uint256 sb = dest.deposit(1e20, 1e20, 0);
        vm.stopPrank();
        uint256 perShare = FullMath.mulDiv(dest.totalValue(), 1e18, dest.totalSupply());
        uint256 sh = _deposit(ALICE, 3e20, 1e20);
        _migrate(vault, dest, ALICE, sh, 0);
        assertGe(FullMath.mulDiv(dest.totalValue(), 1e18, dest.totalSupply()), perShare, "share price kept");
        assertEq(dest.balanceOf(BOB), sb);
    }

    function test_migrate_slippage_reverts() public {
        Vault dest = _newVault(2000, -1000, 1400, REBAL_BPS, DRIFT_BPS);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        vm.prank(ALICE);
        vm.expectRevert(Vault.Slippage.selector);
        vault.migrate(sh, dest, type(uint256).max);
    }

    function test_migrate_drift_reverts() public {
        Vault dest = _newVault(2000, -1000, 1400, REBAL_BPS, DRIFT_BPS);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        _moveTo(TickMath.getSqrtPriceAtTick(200));
        vm.prank(ALICE);
        vm.expectRevert(Vault.Drift.selector);
        vault.migrate(sh, dest, 0);
    }

    function test_migrate_tooManyShares_reverts() public {
        Vault dest = _newVault(2000, -1000, 1400, REBAL_BPS, DRIFT_BPS);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        vm.prank(ALICE);
        vm.expectRevert(Vault.InsufficientShares.selector);
        vault.migrate(sh + 1, dest, 0);
    }

    function test_migrateIn_notVault_reverts() public {
        vm.prank(ALICE);
        vm.expectRevert(Vault.NotVault.selector);
        vault.migrateIn(ALICE, 1e18, 1e18, 0);
    }

    function test_migrateIn_self_reverts() public {
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        vm.prank(ALICE);
        vm.expectRevert(Vault.NotVault.selector);
        vault.migrate(sh, vault, 0);
    }

    function test_migrate_afterFees_chargesExitFee() public {
        Vault dest = _newVault(2000, -1000, 1400, REBAL_BPS, DRIFT_BPS);
        uint256 sh = _deposit(ALICE, 1e20, 1e20);
        _noise(10, 30);
        _step(1, 0);
        _align();
        (uint256 fee,,) = vault.accountant().previewExitFee(ALICE, sh);
        (uint256 c0, uint256 c1) = _bal(CURATOR);
        _migrate(vault, dest, ALICE, sh, 0);
        (uint256 d0, uint256 d1) = _bal(CURATOR);
        if (fee > 0) assertGt(d0 + d1, c0 + c1, "curator paid");
        assertEq(_claims(vault) + _claims(dest), 0);
        assertEq(vault.totalSupply(), 0);
    }
}
