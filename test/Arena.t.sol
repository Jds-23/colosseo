// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {Accountant} from "../src/Accountant.sol";
import {Vault} from "../src/Vault.sol";
import {Seat} from "../src/Seat.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {Arena} from "../src/Arena.sol";
import {ArenaBase} from "./utils/ArenaBase.sol";

contract ArenaTest is ArenaBase {
    function test_openSeat_fund() public {
        _fund(A, address(arena));
        (uint256 b0, uint256 b1) = (_bal(0, A), _bal(1, A));
        vm.prank(A);
        uint256 g = gasleft();
        Seat s = Seat(arena.openSeat(-1000, 1000, 1e20, 2e20, 0));
        g -= gasleft();
        console.log("gas openSeat (open + fund)", g);
        assertEq(arena.seatCount(), 1);
        assertEq(arena.seats(0), address(s));
        assertEq(arena.openedAt(address(s)), block.timestamp);
        assertEq(s.curator(), A);
        assertEq(s.arena(), address(arena));
        assertEq(s.perfBps(), 0);
        assertTrue(hook.registrar(address(s)));
        uint256 sh = s.balanceOf(A);
        assertEq(s.totalSupply(), sh);
        assertGe(sh, S);
        assertGe(s.totalValue(), S);
        assertEq(s.fundedAt(), block.timestamp);
        assertEq(s.idle0() + s.idle1(), 0);
        assertEq(_bal(0, address(s)) + _bal(1, address(s)), 0);
        assertEq(_bal(0, address(arena)) + _bal(1, address(arena)), 0);
        assertApproxEqRel(b0 - _bal(0, A) + b1 - _bal(1, A), s.totalValue(), 1e15);
        assertLt(b1 - _bal(1, A), 2e20);
    }

    function test_openSeat_underfunded_reverts() public {
        _fund(A, address(arena));
        vm.prank(A);
        vm.expectPartialRevert(Seat.SeatTooSmall.selector);
        arena.openSeat(-1000, 1000, 1e19, 1e19, 0);
    }

    function test_openSeat_slippage_reverts() public {
        _fund(A, address(arena));
        vm.prank(A);
        vm.expectRevert(Vault.Slippage.selector);
        arena.openSeat(-1000, 1000, 1e20, 1e20, 1e30);
    }

    function test_seat_directFunding_reverts() public {
        Seat s = _open(A, -1000, 1000);
        vm.startPrank(A);
        vm.expectRevert(Seat.NotArena.selector);
        s.deposit(1e20, 1e20, 0);
        vm.expectRevert(Seat.NotArena.selector);
        s.fund(1e20, 1e20, 0);
        vm.stopPrank();
    }

    function _bal(uint256 i, address who) internal view returns (uint256) {
        return MockERC20(Currency.unwrap(i == 0 ? currency0 : currency1)).balanceOf(who);
    }

    function test_openSeat_cap() public {
        for (uint256 i; i < K; i++) {
            _open(A, -1000, 1000);
        }
        vm.prank(B);
        vm.expectRevert(Arena.SeatsFull.selector);
        arena.openSeat(-1000, 1000, 1e20, 1e20, 0);
    }

    function test_rebalanceSeat_nonCurator_reverts() public {
        Seat s = _open(A, -1000, 1000);
        _step(W);
        vm.prank(B);
        vm.expectRevert(Arena.NotCurator.selector);
        arena.rebalanceSeat(address(s), -800, 1200, none, none);
    }

    function test_seatRebalance_direct_reverts() public {
        Seat s = _open(A, -1000, 1000);
        _step(W);
        vm.prank(A);
        vm.expectRevert(Seat.NotArena.selector);
        s.rebalance(-800, 1200, none);
    }

    function test_mirror_onlyLeader() public {
        Seat sa = _open(A, -1000, 1000);
        Seat sb = _open(B, -2000, 2000);
        arena.crown(address(sa), none);
        assertEq(arena.leader(), A);
        assertEq(arena.leaderSeat(), address(sa));
        assertEq(arena.reignStart(), block.timestamp);
        assertEq(vault.curator(), A);
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1000);

        _step(W);
        vm.prank(B);
        uint256 g0 = gasleft();
        arena.rebalanceSeat(address(sb), -1500, 1500, none, none);
        g0 -= gasleft();
        console.log("gas rebalanceSeat without mirror", g0);
        assertEq(sb.tickLower(), -1500);
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1000);

        vm.prank(A);
        uint256 g = gasleft();
        arena.rebalanceSeat(address(sa), -800, 1200, none, none);
        g -= gasleft();
        console.log("gas rebalanceSeat with mirror", g);
        assertEq(sa.tickLower(), -800);
        assertEq(sa.tickUpper(), 1200);
        assertEq(vault.tickLower(), -800);
        assertEq(vault.tickUpper(), 1200);
        assertGt(vault.liquidity(), 0);
    }

    function test_leader_cannotCloseOrWithdraw() public {
        Seat s = _open(A, -1000, 1000);
        arena.crown(address(s), none);
        uint256 sh = s.balanceOf(A);
        vm.startPrank(A);
        vm.expectRevert(Arena.IsLeader.selector);
        arena.closeSeat(address(s));
        vm.expectRevert(Seat.IsLeader.selector);
        s.withdraw(sh, A);
        vm.expectRevert(Seat.IsLeader.selector);
        s.emergencyWithdraw(sh, A);
        vm.stopPrank();
    }

    function test_abdicate() public {
        Seat s = _open(A, -1000, 1000);
        arena.crown(address(s), none);
        Accountant acc = vault.accountant();
        uint256 n = acc.reignCount();
        vm.prank(B);
        vm.expectRevert(Arena.NotLeader.selector);
        arena.abdicate(none);
        _step(5);
        vm.prank(A);
        arena.abdicate(none);
        assertEq(arena.leader(), address(0));
        assertEq(arena.leaderSeat(), address(0));
        assertEq(vault.curator(), address(0));
        assertEq(vault.tickLower(), TickMath.minUsableTick(key.tickSpacing));
        assertEq(vault.tickUpper(), TickMath.maxUsableTick(key.tickSpacing));
        assertEq(acc.reignCount(), n + 1);
        (address c, uint32 ts,,,,,) = acc.reigns(n);
        assertEq(c, address(0));
        assertEq(ts, block.timestamp);

        vm.startPrank(A);
        arena.closeSeat(address(s));
        s.withdraw(s.balanceOf(A), A);
        vm.stopPrank();
        assertEq(arena.seatCount(), 0);
        assertEq(s.totalSupply(), 0);
    }

    function test_closeSeat() public {
        Seat sa = _open(A, -1000, 1000);
        Seat sb = _open(B, -1000, 1000);
        Seat sc = _open(A, -2000, 2000);
        vm.prank(B);
        vm.expectRevert(Arena.NotCurator.selector);
        arena.closeSeat(address(sa));
        vm.prank(A);
        arena.closeSeat(address(sa));
        assertEq(arena.seatCount(), 2);
        assertEq(arena.seats(0), address(sc));
        assertEq(arena.seats(1), address(sb));
        assertEq(arena.openedAt(address(sa)), 0);
        vm.prank(A);
        vm.expectRevert(Arena.UnknownSeat.selector);
        arena.closeSeat(address(sa));
        _open(B, -1000, 1000);
    }

    function test_openAgentSeat_links_agent() public {
        Seat s = _openAgent(A, 7, -1000, 1000);
        assertEq(arena.agentOf(address(s)), 7);
        assertEq(arena.seatOfAgent(7), address(s));
        assertEq(s.curator(), A);
    }

    function test_openAgentSeat_notOwner_reverts() public {
        identity.set(7, B, address(0));
        _fund(A, address(arena));
        vm.prank(A);
        vm.expectRevert(Arena.NotAgentOwner.selector);
        arena.openAgentSeat(7, "agent7", -1000, 1000, 1e20, 1e20, 0);
    }

    function test_openAgentSeat_alreadySeated_reverts() public {
        _openAgent(A, 7, -1000, 1000);
        _fund(A, address(arena));
        vm.prank(A);
        vm.expectRevert(Arena.AgentSeated.selector);
        arena.openAgentSeat(7, "agent7", -2000, 2000, 1e20, 1e20, 0);
    }

    function test_closeAgentSeat_frees_agent() public {
        Seat s = _openAgent(A, 7, -1000, 1000);
        vm.prank(A);
        arena.closeSeat(address(s));
        assertEq(arena.seatOfAgent(7), address(0));
        assertEq(arena.agentOf(address(s)), 7);
        Seat t = _openAgent(A, 7, -2000, 2000);
        assertEq(arena.seatOfAgent(7), address(t));
    }

    function test_initialize_once() public {
        Arena.Params memory p;
        vm.expectRevert(Arena.AlreadyInitialized.selector);
        arena.initialize(key, vault, gate, scorer, p, namer, identity, reputation);
    }

    function _three(Seat a, Seat b, Seat c) internal pure returns (Seat[] memory ss) {
        ss = new Seat[](3);
        ss[0] = a;
        ss[1] = b;
        ss[2] = c;
    }

    function _inOut() internal returns (Seat a, Seat b) {
        a = _open(A, -1000, 1000);
        b = _open(B, 5000, 7000);
        _pokeAll(_two(a, b));
    }

    function _has(address s) internal view returns (bool) {
        for (uint256 i; i < arena.seatCount(); i++) {
            if (arena.seats(i) == s) return true;
        }
        return false;
    }

    function test_claimCrown_tooYoung() public {
        (Seat a, Seat b) = _inOut();
        _slots(_two(a, b), 2, 4e19);
        vm.expectRevert(Arena.TooYoung.selector);
        arena.claimCrown(address(a), none);
        Seat c = _open(C, -1000, 1000);
        _slots(_two(a, b), 2, 4e19);
        vm.expectRevert(Arena.TooYoung.selector);
        arena.claimCrown(address(c), none);
        vm.expectRevert(Arena.UnknownSeat.selector);
        arena.claimCrown(address(0xdead), none);
    }

    function test_claimCrown_noLeader() public {
        (Seat a, Seat b) = _inOut();
        _slots(_two(a, b), 4, 6e19);
        _noise(10, 6e19);
        _align();
        vm.expectRevert(Arena.MarginNotMet.selector);
        arena.claimCrown(address(b), none);
        _noise(10, 6e19);
        _align();
        uint256 n = vault.accountant().reignCount();
        vm.expectEmit(true, true, false, false, address(arena));
        emit Arena.Crowned(address(a), A);
        uint256 g = gasleft();
        arena.claimCrown(address(a), none);
        g -= gasleft();
        console.log("gas claimCrown (no leader)", g);
        assertEq(arena.leaderSeat(), address(a));
        assertEq(arena.leader(), A);
        assertEq(vault.curator(), A);
        assertEq(arena.reignStart(), block.timestamp);
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1000);
        assertEq(vault.accountant().reignCount(), n + 1);
        (address c, uint32 ts,,,,,) = vault.accountant().reigns(n);
        assertEq(c, A);
        assertEq(ts, block.timestamp);
        vm.expectRevert(Arena.IsLeader.selector);
        arena.claimCrown(address(a), none);
    }

    function test_claimCrown_beatsLeader() public {
        (Seat a, Seat b) = _inOut();
        arena.crown(address(b), none);
        _slots(_two(a, b), 4, 4e19);
        _noise(10, 4e19);
        _align();
        uint256 g = gasleft();
        arena.claimCrown(address(a), none);
        g -= gasleft();
        console.log("gas claimCrown (vs leader)", g);
        assertEq(arena.leader(), A);
        assertEq(vault.tickLower(), -1000);
        assertEq(vault.tickUpper(), 1000);
    }

    function test_claimCrown_reignTooYoung() public {
        (Seat a, Seat b) = _inOut();
        _slots(_two(a, b), 4, 4e19);
        arena.crown(address(b), none);
        _step(R_MIN - 1);
        vm.expectRevert(Arena.ReignTooYoung.selector);
        arena.claimCrown(address(a), none);
        _step(1);
        _align();
        arena.claimCrown(address(a), none);
        assertEq(arena.leader(), A);
    }

    function test_claimCrown_marginNotMet() public {
        Seat a = _open(A, -1000, 1000);
        Seat a2 = _open(B, -1000, 1000);
        _pokeAll(_two(a, a2));
        arena.crown(address(a2), none);
        _slots(_two(a, a2), 4, 4e19);
        _align();
        (int256 sa, int256 sb,) = scorer.scoreN(address(a), address(a2));
        assertApproxEqAbs(sa, sb, 1e9);
        vm.expectRevert(Arena.MarginNotMet.selector);
        arena.claimCrown(address(a), none);
    }

    function test_claimCrown_noWindow() public {
        Seat a = _open(A, -1000, 1000);
        _noise(10, 4e19);
        _noise(10, 4e19);
        _noise(10, 4e19);
        _noise(10, 4e19);
        vm.expectRevert(Arena.NoWindow.selector);
        arena.claimCrown(address(a), none);
    }

    function test_claimCrown_emptySeat() public {
        (Seat a, Seat b) = _inOut();
        _slots(_two(a, b), 4, 4e19);
        uint256 sh = a.balanceOf(A);
        vm.prank(A);
        a.withdraw(sh, A);
        vm.expectRevert(Arena.TooYoung.selector);
        arena.claimCrown(address(a), none);
    }

    function _trio() internal returns (Seat a, Seat b, Seat c) {
        a = _open(A, -1000, 1000);
        b = _open(B, 5000, 7000);
        c = _open(C, -3000, 3000);
        _pokeAll(_three(a, b, c));
    }

    function test_evict_lowest() public {
        (Seat a, Seat b, Seat c) = _trio();
        _slots(_three(a, b, c), 4, 4e19);
        Seat d = _open(D, -1000, 1000);
        assertEq(arena.seatCount(), K);
        assertFalse(_has(address(b)));
        assertTrue(_has(address(a)) && _has(address(c)) && _has(address(d)));
        assertEq(arena.openedAt(address(b)), 0);
        uint256 sh = b.balanceOf(B);
        uint256 v = b.totalValue();
        vm.prank(B);
        (uint256 o0, uint256 o1) = b.withdraw(sh, B);
        assertApproxEqRel(o0 + o1, v, 1e15);
        assertEq(b.totalSupply(), 0);
    }

    function test_evict_neverLeader() public {
        (Seat a, Seat b, Seat c) = _trio();
        arena.crown(address(b), none);
        _slots(_three(a, b, c), 4, 4e19);
        (int256 sa,,) = scorer.scoreN(address(a), address(0));
        (int256 sc,,) = scorer.scoreN(address(c), address(0));
        assertLt(sc, sa);
        _open(D, -1000, 1000);
        assertTrue(_has(address(b)));
        assertFalse(_has(address(c)));
    }

    function test_evict_noneEligible() public {
        (Seat a, Seat b, Seat c) = _trio();
        arena.crown(address(b), none);
        _slots(_three(a, b, c), 2, 4e19);
        vm.prank(D);
        vm.expectRevert(Arena.SeatsFull.selector);
        arena.openSeat(-1000, 1000, 1e20, 1e20, 0);
    }

    function test_evict_emptyFirst() public {
        (Seat a, Seat b, Seat c) = _trio();
        _slots(_three(a, b, c), 4, 4e19);
        uint256 sh = a.balanceOf(A);
        vm.prank(A);
        a.withdraw(sh, A);
        _open(D, -1000, 1000);
        assertFalse(_has(address(a)));
        assertTrue(_has(address(b)));
    }

    function _gasEvict(uint8 k) internal {
        _deploy(k);
        Seat[] memory ss = new Seat[](k);
        for (uint256 i; i < k; i++) {
            address who = address(uint160(0x1000 + i));
            int24 h = int24(int256(1000 + 200 * i));
            ss[i] = _open(who, -h, h);
        }
        _pokeAll(ss);
        _slots(ss, 4, 4e19);
        _noise(10, 4e19);
        _fund(D, address(arena));
        vm.prank(D);
        uint256 g = gasleft();
        arena.openSeat(-1000, 1000, 1e20, 1e20, 0);
        g -= gasleft();
        console.log("gas openSeat with eviction, K =", k, g);
        assertFalse(_has(address(ss[k - 1])));
    }

    function test_gas_evict_K4() public {
        _gasEvict(4);
    }

    function test_gas_evict_K16() public {
        _gasEvict(16);
    }

    function test_e2e_twoReigns_feeSplit() public {
        Seat a = _open(A, -1000, 1000);
        Seat b = _open(B, -300, 300);
        Seat[] memory ss = _two(a, b);
        _pokeAll(ss);
        _slots(ss, 4, 6e19);
        _align();
        vm.prank(C);
        arena.claimCrown(address(a), none);
        assertEq(arena.leader(), A);
        _slots(ss, 4, 6e19);
        _align();
        vm.prank(C);
        arena.claimCrown(address(b), none);
        assertEq(arena.leader(), B);
        assertEq(vault.tickLower(), -300);
        _slots(ss, 2, 6e19);
        _align();
        uint256 sh = vault.balanceOf(ALICE);
        vm.prank(ALICE);
        vault.withdraw(sh, ALICE);
        assertGt(vault.pot0(A) + vault.pot1(A), 0, "pot A");
        assertGt(vault.pot0(B) + vault.pot1(B), 0, "pot B");
        vm.prank(B);
        (uint256 p0, uint256 p1) = vault.claimFees();
        assertGt(p0 + p1, 0);
    }
}
