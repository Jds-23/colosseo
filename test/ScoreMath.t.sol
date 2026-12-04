// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {ScoreMath} from "../src/libraries/ScoreMath.sol";

contract ScoreMathTest is Test {
    uint256 constant Q128 = 1 << 128;
    int256 constant K4_BOUND = 111111111111111111;

    function _perL(uint256 fee, uint256 l) internal pure returns (uint256) {
        return FullMath.mulDiv(fee, Q128, l);
    }

    function testFuzz_feesCf_singleDepth_matchesExact(
        uint96[8] memory fees,
        uint8 n,
        uint128 l,
        uint128 lSeat,
        uint128 x
    ) public pure {
        n = uint8(bound(n, 1, 8));
        l = uint128(bound(l, 1, type(uint128).max));
        lSeat = uint128(bound(lSeat, 1, type(uint128).max));
        x = uint128(bound(x, lSeat, type(uint128).max));
        uint256 f;
        uint256 d;
        for (uint256 i; i < n; ++i) {
            f += fees[i];
            d += _perL(fees[i], l);
        }
        uint256 exact = FullMath.mulDiv(f, lSeat, uint256(l) + x);
        uint256 got = ScoreMath.feesCf(f, d, lSeat, x);
        assertLe(got, exact + 1, "not above exact");
        assertApproxEqAbs(got, exact, n + 2, "within a few wei");
    }

    function _twoDepth(uint256 f, uint128 l1, uint128 l2, uint128 lSeat, uint128 x)
        internal
        pure
        returns (uint256 got, uint256 exact)
    {
        uint256 h = f / 2;
        got = ScoreMath.feesCf(2 * h, _perL(h, l1) + _perL(h, l2), lSeat, x);
        exact = FullMath.mulDiv(h, lSeat, uint256(l1) + x) + FullMath.mulDiv(h, lSeat, uint256(l2) + x);
    }

    function _relErrWad(uint256 got, uint256 exact) internal pure returns (int256) {
        return (int256(got) - int256(exact)) * 1e18 / int256(exact);
    }

    function test_feesCf_twoDepth_report() public pure {
        uint128 l1 = 1e18;
        uint128 lSeat = 1e17;
        uint256 f = 1e24;
        uint256[6] memory rs = [uint256(0), 25, 100, 200, 400, 1600];
        for (uint256 i; i < rs.length; ++i) {
            uint128 x = uint128(uint256(l1) * rs[i] / 100);
            (uint256 got, uint256 exact) = _twoDepth(f, l1, 4 * l1, lSeat, x);
            int256 e = _relErrWad(got, exact);
            console2.log("X/L1 x100", rs[i]);
            console2.log("  rel err x1e18", e);
            assertGe(e, int256(-1e6));
            assertLe(e, K4_BOUND + 1e6);
        }
        (uint256 g2, uint256 e2) = _twoDepth(f, l1, 4 * l1, lSeat, 2 * l1);
        assertApproxEqRel(_relErrWad(g2, e2), K4_BOUND, 1e9, "peak 1/9 at X = 2 L1");
    }

    function testFuzz_feesCf_twoDepth_bounded(uint128 l1, uint128 lSeat, uint128 x, uint96 f) public pure {
        l1 = uint128(bound(l1, 1e9, 1e30));
        lSeat = uint128(bound(lSeat, 1e9, 1e30));
        x = uint128(bound(x, lSeat, 1e32));
        f = uint96(bound(f, 1e12, type(uint96).max));
        (uint256 got, uint256 exact) = _twoDepth(f, l1, 4 * l1, lSeat, x);
        vm.assume(exact > 1e9);
        int256 e = _relErrWad(got, exact);
        assertGe(e, int256(-1e9), "harmonic form never underestimates");
        assertLe(e, K4_BOUND + 1e9, "overestimate at most ((sqrt k - 1)/(sqrt k + 1))^2 = 1/9 for k = 4");
    }

    function test_feesCf_edges() public pure {
        assertEq(ScoreMath.feesCf(0, 1 << 200, 1e18, 1e19), 0);
        assertEq(ScoreMath.feesCf(1e18, 0, 1e18, 1e19), 0);
        assertEq(ScoreMath.feesCf(0, 0, 1e18, 1e19), 0);
        assertEq(ScoreMath.feesCf(1e18, 1 << 200, 0, 1e19), 0);
        uint256 d = _perL(1e18, 3e18);
        assertApproxEqAbs(ScoreMath.feesCf(1e18, d, 1e18, 0), uint256(1e18) / 3, 1, "x = 0 gives own share");
        uint128 m = type(uint128).max;
        assertGt(ScoreMath.feesCf(1e30, type(uint256).max, m, m), 0);
        assertApproxEqAbs(ScoreMath.feesCf(m, _perL(m, 1), m, m), FullMath.mulDiv(m, m, uint256(m) + 1), 2);
        assertApproxEqAbs(ScoreMath.feesCf(1e18, _perL(1e18, 1e18), 1e18, 1e18), 5e17, 1);
    }

    function test_net() public pure {
        assertEq(ScoreMath.net(100, 30, 20), 50);
        assertEq(ScoreMath.net(10, 30, 0), -20);
        assertEq(ScoreMath.net(0, 0, 0), 0);
    }

    function test_step_signAndScale() public pure {
        assertEq(ScoreMath.step(1e16, 0, 1e18), 1e16, "1% of value is 0.01 WAD");
        assertEq(ScoreMath.step(0, 1e16, 1e18), -1e16);
        assertEq(ScoreMath.step(5, 5, 1e18), 0);
        assertEq(ScoreMath.step(-3e6, -5e6, 2e8), 1e16, "beats bench by 1%");
        assertEq(ScoreMath.step(1, 0, 3), 333333333333333333, "positive rounds down");
        assertEq(ScoreMath.step(-1, 0, 3), -333333333333333334, "negative rounds down");
        assertEq(ScoreMath.step(1, 0, 0), 0);
        assertEq(ScoreMath.step(ScoreMath.net(110, 5, 5), ScoreMath.net(100, 10, 0), 1000), 1e16);
    }

    function testFuzz_step_signMatches(int128 a, int128 b, uint128 v) public pure {
        v = uint128(bound(v, 1, type(uint128).max));
        int256 s = ScoreMath.step(a, b, v);
        if (a > b) assertGe(s, 0);
        if (a < b) assertLt(s, 0);
        if (a == b) assertEq(s, 0);
    }

    function test_score() public pure {
        assertEq(ScoreMath.score(5e16, 2e16), 3e16);
        assertEq(ScoreMath.score(-1e16, 2e16), -3e16);
    }
}
