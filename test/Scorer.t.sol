// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";

import {Seat} from "../src/Seat.sol";
import {Scorer, IValued} from "../src/Scorer.sol";
import {ArenaBase} from "./utils/ArenaBase.sol";
import {ScorerHarness} from "./utils/ScorerHarness.sol";

contract ScorerTest is ArenaBase {
    function _alignSlot() internal {
        vm.roll(block.number + 1);
        vm.warp((block.timestamp / W + 1) * W + 10);
    }

    function _snap(Seat s, uint256 k) internal view returns (uint64 ts, int192 i) {
        (ts, i) = scorer.snaps(address(s), k % scorer.ringSize());
        assertEq(ts / W, k, "slot");
    }

    function test_initialize() public {
        assertEq(scorer.arena(), address(arena));
        assertEq(scorer.ringSize(), N / W + 2);
        vm.expectRevert(Scorer.AlreadyInitialized.selector);
        scorer.initialize(address(this), key, IValued(address(vault)), S, W, N);
        vm.expectRevert(Scorer.AlreadyInitialized.selector);
        scorerImpl.initialize(address(this), key, IValued(address(vault)), S, W, N);
    }

    function test_resync_onlyArena() public {
        Seat s = _openFunded(A, -1000, 1000);
        vm.expectRevert(Scorer.NotArena.selector);
        scorer.resync(address(s));
    }

    function test_poke_unfunded_noop() public {
        Seat s = _open(A, -1000, 1000);
        scorer.poke(address(s));
        (, uint64 ts,,,,,,,) = scorer.books(address(s));
        assertEq(ts, 0);
    }

    function test_poke_startsLazily() public {
        Seat s = _openFunded(A, -1000, 1000);
        _step(5);
        scorer.poke(address(s));
        (int256 i, uint64 ts,,,,,,,) = scorer.books(address(s));
        assertEq(i, 0);
        assertEq(ts, block.timestamp);
        (uint64 sts,) = _snap(s, block.timestamp / W);
        assertEq(sts, block.timestamp);
    }

    function test_fullRange_scoresZero() public {
        int24 ts = key.tickSpacing;
        Seat full = _openFunded(A, TickMath.minUsableTick(ts), TickMath.maxUsableTick(ts));
        Seat out = _openFunded(B, 5000, 7000);
        Seat[] memory ss = _two(full, out);
        _pokeAll(ss);
        _slots(ss, 4, 6e19);
        for (uint256 i; i < 4; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + W);
            swap(key, i % 2 == 0, -1e20, "");
            _pokeAll(ss);
        }
        assertGt(_i(out) > 0 ? _i(out) : -_i(out), 1e13, "bench moved");
        assertApproxEqAbs(_i(full), 0, 1e9);
    }

    function test_inRange_beats_outOfRange() public {
        Seat inr = _openFunded(A, -1000, 1000);
        Seat out = _openFunded(B, 5000, 7000);
        Seat[] memory ss = _two(inr, out);
        _pokeAll(ss);
        _slots(ss, 4, 4e19);
        assertGt(_i(inr), 1e15);
        assertLt(_i(out), 0);
        (int256 a, int256 b, bool ok) = scorer.scoreN(address(inr), address(out));
        assertTrue(ok);
        assertGt(a, b);
        assertGt(a, 0);
    }

    function test_lvrHeavy_narrowLoses() public {
        Seat narrow = _openFunded(A, -100, 100);
        Seat wide = _openFunded(B, -3000, 3000);
        Seat[] memory ss = _two(narrow, wide);
        _pokeAll(ss);
        for (uint256 i; i < 6; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + W);
            swap(key, i % 2 == 0, -1.5e20, "");
            _pokeAll(ss);
        }
        assertLt(_i(narrow), 0);
        assertLt(_i(narrow), _i(wide));
    }

    function test_rebalance_cost_charged() public {
        Seat s = _openFunded(A, -1000, 1000);
        Seat t = _openFunded(B, -1000, 1000);
        Seat[] memory ss = _two(s, t);
        _pokeAll(ss);
        _step(W);
        _align();
        vm.prank(A);
        arena.rebalanceSeat(address(s), -800, 1200, _swapParams(true, -1e19), none);
        (,, uint256 fee, uint256 perL, uint256 lvr,,,,) = scorer.books(address(s));
        assertEq(fee, hook.rawFeeInside(id, -800, 1200));
        assertEq(perL, hook.rawFeePerLInside(id, -800, 1200));
        (uint256 lvrIn,) = hook.lvrGrowthInside(id, -800, 1200);
        assertEq(lvr, lvrIn);
        _step(5);
        _pokeAll(ss);
        assertLt(_i(s), _i(t));
    }

    function test_scoreN_noWindow() public {
        Seat s = _openFunded(A, -1000, 1000);
        scorer.poke(address(s));
        (,, bool ok) = scorer.scoreN(address(s), address(0));
        assertFalse(ok);
        _slots(_one(s), 2, 4e19);
        (,, ok) = scorer.scoreN(address(s), address(0));
        assertFalse(ok);
    }

    function _history(Seat a, Seat b, uint256 slots, uint256 skipB) internal returns (uint256 k0) {
        _alignSlot();
        k0 = block.timestamp / W;
        for (uint256 j; j < slots; j++) {
            if (j > 0) {
                _alignSlot();
                swap(key, true, -4e19, "");
                swap(key, false, 4e19, "");
            }
            scorer.poke(address(a));
            if (j != skipB) scorer.poke(address(b));
        }
    }

    function test_scoreN_commonSlot() public {
        Seat a = _openFunded(A, -1000, 1000);
        Seat b = _openFunded(B, 5000, 7000);
        uint256 k0 = _history(a, b, 5, type(uint256).max);
        uint256 k = (block.timestamp - N) / W;
        assertEq(k, k0 + 1);
        (, int192 ia) = _snap(a, k);
        (, int192 ib) = _snap(b, k);
        (int256 sa, int256 sb, bool ok) = scorer.scoreN(address(a), address(b));
        assertTrue(ok);
        assertEq(sa, _i(a) - ia);
        assertEq(sb, _i(b) - ib);
        (int256 s0, int256 z, bool ok0) = scorer.scoreN(address(a), address(0));
        assertTrue(ok0);
        assertEq(s0, sa);
        assertEq(z, 0);
    }

    function test_scoreN_missingSlot_longerWindow() public {
        Seat a = _openFunded(A, -1000, 1000);
        Seat b = _openFunded(B, 5000, 7000);
        uint256 k0 = _history(a, b, 5, 1);
        (, int192 ia) = _snap(a, k0);
        (, int192 ib) = _snap(b, k0);
        (int256 sa, int256 sb, bool ok) = scorer.scoreN(address(a), address(b));
        assertTrue(ok);
        assertEq(sa, _i(a) - ia);
        assertEq(sb, _i(b) - ib);
        (, int192 ia1) = _snap(a, k0 + 1);
        assertTrue(ia1 != ia);
        (int256 s0,,) = scorer.scoreN(address(a), address(0));
        assertEq(s0, _i(a) - ia1);
    }

    function test_scoreN_lateSnapInSlot_usesEarlier() public {
        Seat a = _openFunded(A, -1000, 1000);
        _alignSlot();
        uint256 k0 = block.timestamp / W;
        scorer.poke(address(a));
        vm.warp(block.timestamp + W + 100);
        _noise(5, 4e19);
        scorer.poke(address(a));
        _noise(5, 4e19);
        vm.warp((k0 + 4) * W + 50);
        scorer.poke(address(a));
        (, int192 i0) = _snap(a, k0);
        (int256 s,, bool ok) = scorer.scoreN(address(a), address(0));
        assertTrue(ok);
        assertEq(s, _i(a) - i0);
    }

    function test_cut_overlap() public {
        ScorerHarness h = new ScorerHarness(hook);
        uint128 lV = 1e21;
        assertEq(h.cut(lV, -1000, 1000, -1000, 1000), lV);
        assertEq(h.cut(lV, -1000, 1000, 5000, 7000), 0);
        assertEq(h.cut(lV, -1000, 1000, 1000, 3000), 0);
        assertEq(h.cut(lV, -1000, 1000, -500, 1500), lV * 3 / 4);
        assertEq(h.cut(lV, -1000, 1000, -500, 500), lV);
        assertEq(h.cut(lV, -1000, 1000, -4000, 4000), lV / 4);
    }

    function _vaultAt(Seat crowned, Seat[] memory ss) internal returns (int256[] memory r) {
        uint256 snap = vm.snapshotState();
        arena.crown(address(crowned), none);
        _slots(ss, 4, 4e19);
        r = new int256[](ss.length);
        for (uint256 i; i < ss.length; i++) {
            r[i] = _i(ss[i]);
        }
        vm.revertToState(snap);
    }

    function test_leader_notDoubleDiluted() public {
        Seat a = _openFunded(A, -1000, 1000);
        Seat p = _openFunded(B, -500, 1500);
        Seat out = _openFunded(C, 5000, 7000);
        Seat[] memory ss = new Seat[](3);
        ss[0] = a;
        ss[1] = p;
        ss[2] = out;
        _pokeAll(ss);
        int256[] memory inR = _vaultAt(a, ss);
        int256[] memory away = _vaultAt(out, ss);
        int256 lead = inR[0] - inR[2];
        int256 ref = away[0] - away[2];
        assertGt(ref, 1e15);
        assertApproxEqRel(lead, ref, 0.005e18, "leader");
        int256 part = inR[1] - inR[2];
        int256 partRef = away[1] - away[2];
        assertLt(part, partRef, "partial");
        assertGt(part, partRef * 90 / 100, "partial bound");
    }

    function test_fullRange_scoresZero_vaultNarrow() public {
        int24 ts = key.tickSpacing;
        Seat full = _openFunded(A, TickMath.minUsableTick(ts), TickMath.maxUsableTick(ts));
        Seat a = _openFunded(B, -1000, 1000);
        Seat[] memory ss = _two(full, a);
        _pokeAll(ss);
        arena.crown(address(a), none);
        _slots(ss, 4, 6e19);
        assertGt(_i(a), 1e15);
        assertApproxEqAbs(_i(full), 0, 1e9);
    }

    function test_gas_poke() public {
        Seat a = _openFunded(A, -1000, 1000);
        scorer.poke(address(a));
        _slots(_one(a), 6, 4e19);
        _noise(1, 4e19);
        uint256 g = gasleft();
        scorer.poke(address(a));
        g -= gasleft();
        console.log("gas poke (new slot)", g);
        _noise(10, 4e19);
        g = gasleft();
        scorer.poke(address(a));
        g -= gasleft();
        console.log("gas poke (same slot)", g);
    }
}
