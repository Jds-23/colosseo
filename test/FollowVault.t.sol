// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {Accountant} from "../src/Accountant.sol";
import {Vault} from "../src/Vault.sol";
import {Seat} from "../src/Seat.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {FollowVault, IFollowArena} from "../src/FollowVault.sol";
import {Arena} from "../src/Arena.sol";
import {ArenaFactory} from "../src/ArenaFactory.sol";
import {ArenaBase} from "./utils/ArenaBase.sol";
import {FactoryBase} from "./utils/FactoryBase.sol";
import {VaultClone} from "./utils/VaultClone.sol";

contract FollowVaultTest is ArenaBase {
    uint256 constant AGENT = 7;
    address constant BOB = address(0xB0B);

    FollowVault follow;
    int24 minTick;
    int24 maxTick;

    function setUp() public override {
        super.setUp();
        FollowVault impl = new FollowVault(manager, hook, acc);
        bytes memory args = abi.encodePacked(VaultClone.args(key, address(arena), 2000, 50, 50), AGENT);
        follow = FollowVault(LibClone.clone(address(impl), args));
        minTick = TickMath.minUsableTick(key.tickSpacing);
        maxTick = TickMath.maxUsableTick(key.tickSpacing);
        follow.initialize(minTick, maxTick);
        gate.setRegistrar(address(follow), true);
        _fund(BOB, address(follow));
        vm.prank(BOB);
        follow.deposit(1e20, 1e20, 0);
    }

    function _range() internal view returns (int24, int24) {
        return (follow.tickLower(), follow.tickUpper());
    }

    function _lastReign() internal view returns (address c) {
        Accountant a = follow.accountant();
        (c,,,,,,) = a.reigns(a.reignCount() - 1);
    }

    function _assertRange(int24 lo, int24 hi) internal view {
        (int24 l, int24 h) = _range();
        assertEq(l, lo, "lo");
        assertEq(h, hi, "hi");
    }

    function _seated() internal returns (Seat s) {
        s = _openAgent(A, AGENT, -1000, 1000);
        follow.sync(none);
    }

    function _earn() internal {
        _noise(10, 4e19);
        _noise(10, 4e19);
        _step(W);
        _step(1);
        _align();
    }

    function test_init() public view {
        assertEq(follow.target(), AGENT);
        assertEq(follow.arena(), address(arena));
        assertEq(follow.curator(), address(0));
        assertEq(follow.steerer(), address(0));
        assertEq(follow.silence(), 3 * W);
        assertEq(follow.accountant().reignCount(), 1);
        assertEq(_lastReign(), address(0));
        _assertRange(minTick, maxTick);
        assertGt(follow.liquidity(), 0);
    }

    function test_depositWithdraw() public {
        uint256 sh = follow.balanceOf(BOB);
        assertGt(sh, 0);
        uint256 v = follow.totalValue();
        uint256 b0 = MockERC20(Currency.unwrap(currency0)).balanceOf(BOB);
        uint256 b1 = MockERC20(Currency.unwrap(currency1)).balanceOf(BOB);
        vm.prank(BOB);
        (uint256 o0, uint256 o1) = follow.withdraw(sh, BOB);
        assertApproxEqRel(o0 + o1, v, 1e15);
        assertEq(MockERC20(Currency.unwrap(currency0)).balanceOf(BOB) - b0, o0);
        assertEq(MockERC20(Currency.unwrap(currency1)).balanceOf(BOB) - b1, o1);
        assertEq(follow.totalSupply(), 0);
    }

    function test_sync_unseated_reverts() public {
        vm.expectRevert(FollowVault.InSync.selector);
        follow.sync(none);
    }

    function test_sync_mirrorsSeat() public {
        Seat s = _openAgent(A, AGENT, -1000, 1000);
        assertEq(follow.seat(), address(s));
        assertEq(follow.curator(), A);
        vm.prank(D);
        follow.sync(none);
        _assertRange(-1000, 1000);
        assertEq(follow.steerer(), A);
        assertEq(follow.accountant().reignCount(), 2);
        assertEq(_lastReign(), A);
        assertGt(follow.liquidity(), 0);
        vm.expectRevert(FollowVault.InSync.selector);
        follow.sync(none);
    }

    function test_sync_followsRebalance() public {
        Seat s = _seated();
        _step(W);
        vm.prank(A);
        arena.rebalanceSeat(address(s), -800, 1200, none, none);
        follow.sync(none);
        _assertRange(-800, 1200);
        assertEq(follow.accountant().reignCount(), 2);
        assertEq(_lastReign(), A);
    }

    function test_closedSeat_parks() public {
        Seat s = _seated();
        vm.prank(A);
        arena.closeSeat(address(s));
        assertEq(follow.seat(), address(0));
        assertEq(follow.curator(), address(0));
        follow.sync(none);
        _assertRange(minTick, maxTick);
        assertEq(follow.steerer(), address(0));
        assertEq(follow.accountant().reignCount(), 3);
        assertEq(_lastReign(), address(0));
    }

    function test_evictedSeat_parks() public {
        Seat s = _seated();
        _open(B, -1000, 1000);
        _open(C, -2000, 2000);
        uint256 sh = s.balanceOf(A);
        vm.prank(A);
        s.withdraw(sh, A);
        _open(D, -1500, 1500);
        assertEq(arena.openedAt(address(s)), 0);
        assertEq(follow.curator(), address(0));
        follow.sync(none);
        _assertRange(minTick, maxTick);
        assertEq(_lastReign(), address(0));
    }

    function test_reopen_followsNewSeat() public {
        Seat s = _seated();
        vm.prank(A);
        arena.closeSeat(address(s));
        follow.sync(none);
        Seat s2 = _openAgent(B, AGENT, -500, 1500);
        assertEq(follow.seat(), address(s2));
        assertEq(follow.curator(), B);
        follow.sync(none);
        _assertRange(-500, 1500);
        assertEq(follow.steerer(), B);
        assertEq(_lastReign(), B);
        assertEq(follow.accountant().reignCount(), 4);
    }

    function test_newCurator_sameRange_checkpointsOnly() public {
        Seat s = _seated();
        vm.prank(A);
        arena.closeSeat(address(s));
        _openAgent(B, AGENT, -1000, 1000);
        uint128 l = follow.liquidity();
        follow.sync(none);
        _assertRange(-1000, 1000);
        assertEq(follow.liquidity(), l);
        assertEq(_lastReign(), B);
    }

    function test_silence_parks() public {
        Seat s = _seated();
        _step(3 * W);
        vm.expectRevert(FollowVault.InSync.selector);
        follow.sync(none);
        _step(1);
        follow.sync(none);
        _assertRange(minTick, maxTick);
        assertEq(follow.curator(), A);
        assertEq(follow.steerer(), address(0));
        assertEq(_lastReign(), address(0));
        vm.prank(A);
        arena.rebalanceSeat(address(s), -800, 1200, none, none);
        follow.sync(none);
        _assertRange(-800, 1200);
        assertEq(follow.steerer(), A);
        assertEq(_lastReign(), A);
    }

    function test_directCalls_revert() public {
        _openAgent(A, AGENT, -1000, 1000);
        address[3] memory callers = [address(arena), A, address(this)];
        for (uint256 i; i < callers.length; i++) {
            vm.startPrank(callers[i]);
            vm.expectRevert(FollowVault.UseSync.selector);
            follow.rebalance(-1000, 1000, none);
            vm.expectRevert(FollowVault.UseSync.selector);
            follow.checkpoint(A);
            vm.stopPrank();
        }
    }

    function test_hostileSync_costCapped() public {
        _openAgent(A, AGENT, -1000, 1000);
        vm.expectPartialRevert(Vault.RebalCostTooHigh.selector);
        follow.sync(_swapParams(true, -9e19));
        follow.sync(_swapParams(true, -1e17));
        _assertRange(-1000, 1000);
    }

    function test_hostileSync_driftReverts() public {
        _openAgent(A, AGENT, -1000, 1000);
        swap(key, true, -5e19, "");
        vm.expectRevert(Vault.Drift.selector);
        follow.sync(none);
        _align();
        follow.sync(none);
        _assertRange(-1000, 1000);
    }

    function test_fees_agentReign_claimable() public {
        _seated();
        _earn();
        _earn();
        uint256 sh = follow.balanceOf(BOB);
        vm.prank(BOB);
        follow.withdraw(sh, BOB);
        uint256 p0 = follow.pot0(A);
        uint256 p1 = follow.pot1(A);
        assertGt(p0 + p1, 0);
        uint256 a0 = MockERC20(Currency.unwrap(currency0)).balanceOf(A);
        uint256 a1 = MockERC20(Currency.unwrap(currency1)).balanceOf(A);
        vm.prank(A);
        (uint256 c0, uint256 c1) = follow.claimFees();
        assertEq(c0, p0);
        assertEq(c1, p1);
        assertEq(MockERC20(Currency.unwrap(currency0)).balanceOf(A) - a0, p0);
        assertEq(MockERC20(Currency.unwrap(currency1)).balanceOf(A) - a1, p1);
        assertEq(follow.pot0(A) + follow.pot1(A), 0);
    }

    function test_fees_unsyncedSeat_noCut() public {
        _openAgent(A, AGENT, -1000, 1000);
        _earn();
        _earn();
        uint256 sh = follow.balanceOf(BOB);
        vm.prank(BOB);
        follow.withdraw(sh, BOB);
        assertEq(follow.pot0(A) + follow.pot1(A), 0);
    }

    function _withdrawSome() internal {
        uint256 sh = follow.balanceOf(BOB) / 5;
        vm.prank(BOB);
        (uint256 o0, uint256 o1) = follow.withdraw(sh, BOB);
        assertGt(o0 + o1, 0);
    }

    function test_withdraw_everyState() public {
        Seat s = _openAgent(A, AGENT, -1000, 1000);
        _withdrawSome();
        follow.sync(none);
        _withdrawSome();
        vm.prank(A);
        arena.closeSeat(address(s));
        _withdrawSome();
        follow.sync(none);
        _withdrawSome();
        _openAgent(A, AGENT, -500, 500);
        follow.sync(none);
        vm.mockCallRevert(address(arena), abi.encodeWithSelector(IFollowArena.seatOfAgent.selector), "");
        vm.expectRevert();
        follow.curator();
        _withdrawSome();
        vm.prank(BOB);
        follow.deposit(1e18, 1e18, 0);
        uint256 sh = follow.balanceOf(BOB);
        vm.prank(BOB);
        follow.withdraw(sh, BOB);
        assertEq(follow.totalSupply(), 0);
    }

    function test_crownVault_unaffected() public {
        Seat sa = _seated();
        Seat sb = _open(B, -2000, 2000);
        arena.crown(address(sb), none);
        assertEq(vault.curator(), B);
        assertEq(vault.tickLower(), -2000);
        assertEq(vault.tickUpper(), 2000);
        assertEq(follow.curator(), A);
        _assertRange(-1000, 1000);
        _step(W);
        vm.prank(B);
        arena.rebalanceSeat(address(sb), -1500, 1500, none, none);
        assertEq(vault.tickLower(), -1500);
        vm.expectRevert(FollowVault.InSync.selector);
        follow.sync(none);
        vm.prank(A);
        arena.rebalanceSeat(address(sa), -800, 1200, none, none);
        assertEq(vault.tickLower(), -1500);
        follow.sync(none);
        _assertRange(-800, 1200);
        assertEq(vault.tickLower(), -1500);
        assertEq(vault.accountant().reignCount(), 1);
    }
}

contract FollowVaultFactoryTest is FactoryBase {
    function test_createFollowVault() public {
        (Arena arena, CrownVault cv,) = _create();
        vm.expectEmit(true, true, false, false, address(factory));
        emit ArenaFactory.FollowVaultCreated(id, 7, address(0));
        vm.prank(address(0xBEEF));
        FollowVault fv = factory.createFollowVault(id, 7);
        assertEq(factory.followVaultOf(id, 7), address(fv));
        assertTrue(hook.registrar(address(fv)));
        assertEq(fv.target(), 7);
        assertEq(fv.arena(), address(arena));
        assertEq(PoolId.unwrap(fv.id()), PoolId.unwrap(id));
        assertEq(fv.perfBps(), cv.perfBps());
        assertEq(fv.MAX_REBAL_COST_BPS(), cv.MAX_REBAL_COST_BPS());
        assertEq(fv.MAX_DRIFT_BPS(), cv.MAX_DRIFT_BPS());
        assertEq(fv.tickLower(), TickMath.minUsableTick(key.tickSpacing));
        assertEq(fv.tickUpper(), TickMath.maxUsableTick(key.tickSpacing));
        assertEq(address(fv.accountant().vault()), address(fv));
        assertEq(fv.accountant().reignCount(), 1);
        assertEq(address(factory.followVaultImpl()), address(fvImpl));
    }

    function test_createFollowVault_duplicate_reverts() public {
        _create();
        factory.createFollowVault(id, 7);
        vm.expectRevert(ArenaFactory.FollowVaultExists.selector);
        factory.createFollowVault(id, 7);
        factory.createFollowVault(id, 8);
    }

    function test_createFollowVault_noArena_reverts() public {
        vm.expectRevert(ArenaFactory.NoArena.selector);
        factory.createFollowVault(id, 7);
    }

    function test_createFollowVault_agentZero() public {
        (Arena arena,,) = _create();
        FollowVault fv = factory.createFollowVault(id, 0);
        assertEq(factory.followVaultOf(id, 0), address(fv));
        assertEq(fv.target(), 0);
        assertEq(fv.seat(), address(0));
        identity.set(0, address(0xA), address(0));
        _fund(address(0xA), address(arena));
        vm.prank(address(0xA));
        address s = arena.openAgentSeat(0, "zero", -1000, 1000, 1e19, 1e19, 0);
        assertEq(fv.seat(), s);
        assertEq(fv.curator(), address(0xA));
    }

    function test_createFollowVault_followsAgent() public {
        (Arena arena,,) = _create();
        FollowVault fv = factory.createFollowVault(id, 7);
        identity.set(7, address(0xA), address(0));
        _fund(address(0xA), address(arena));
        vm.prank(address(0xA));
        address s = arena.openAgentSeat(7, "agent7", -1000, 1000, 1e19, 1e19, 0);
        _fund(address(0xB0B), address(fv));
        vm.prank(address(0xB0B));
        fv.deposit(1e19, 1e19, 0);
        fv.sync(SwapParams(false, 0, 0));
        assertEq(fv.curator(), address(0xA));
        assertEq(fv.seat(), s);
        assertEq(fv.tickLower(), -1000);
        assertEq(fv.tickUpper(), 1000);
    }
}
