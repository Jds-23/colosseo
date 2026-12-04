// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";
import {Reign, ReignMath} from "../src/libraries/ReignMath.sol";

contract ReignMathTest is Test {
    uint256 constant Q = FixedPoint128.Q128;

    function _e3(int256 a, int256 b, int256 c) internal pure returns (int256[] memory e) {
        e = new int256[](3);
        (e[0], e[1], e[2]) = (a, b, c);
    }

    function test_split_workedExample() public pure {
        uint256[] memory f = ReignMath.split(8e18, _e3(30e18, -10e18, 20e18));
        assertEq(f[0], 4.8e18, "Alice");
        assertEq(f[1], 0, "Bob");
        assertEq(f[2], 3.2e18, "Carol");
    }

    function test_split_zeroFee_paysNobody() public pure {
        uint256[] memory f = ReignMath.split(0, _e3(30, -10, 20));
        assertEq(f[0] + f[1] + f[2], 0);
    }

    function test_split_allNonPositive_goesToCurrentReign() public pure {
        uint256[] memory f = ReignMath.split(7, _e3(-3, 0, -1));
        assertEq(f[0], 0);
        assertEq(f[1], 0);
        assertEq(f[2], 7, "open reign takes it all");
    }

    function test_split_single() public pure {
        int256[] memory e = new int256[](1);
        e[0] = -5;
        assertEq(ReignMath.split(9, e)[0], 9);
        e[0] = 5;
        assertEq(ReignMath.split(9, e)[0], 9);
    }

    function testFuzz_split_neverOverpays_dustBounded(uint256 fee, int128[8] memory raw, uint8 len) public pure {
        fee = bound(fee, 0, type(uint128).max);
        uint256 n = bound(len, 1, 8);
        int256[] memory e = new int256[](n);
        uint256 pos;
        for (uint256 i; i < n; i++) {
            e[i] = raw[i];
            if (raw[i] > 0) pos++;
        }
        uint256[] memory f = ReignMath.split(fee, e);
        uint256 sum;
        for (uint256 i; i < n; i++) {
            if (e[i] <= 0 && !(pos == 0 && i == n - 1)) assertEq(f[i], 0, "losing reign paid");
            sum += f[i];
        }
        assertLe(sum, fee, "overpaid");
        if (fee > 0) assertLt(fee - sum, pos == 0 ? 1 : pos, "dust above one wei per paid reign");
    }

    function test_excess_matchesFormula() public pure {
        Reign memory a = Reign(address(1), 0, 1, 2, 3, 4, 5);
        Reign memory b = Reign(address(2), 0, 1 + 10 * Q, 2 + 3 * Q, 3 + 1 * Q, 4 + 5 * Q, 5 + 2 * Q);
        assertEq(ReignMath.excess(a, b, 2, 3), 2 * (10 - 3 - 1) - 3 * (5 - 2));
        assertEq(ReignMath.excess(b, b, 2, 3), 0);
    }

    function test_excess_wrappingIndices() public pure {
        Reign memory a = Reign(address(0), 0, type(uint256).max, 0, 0, type(uint256).max - Q + 1, 0);
        Reign memory b = Reign(address(0), 0, Q - 1, 0, 0, Q, 0);
        assertEq(ReignMath.excess(a, b, 1, 1), 1 - 2);
    }

    function test_excess_roundsAgainstCurator() public pure {
        Reign memory a = Reign(address(0), 0, 0, 0, 0, 0, 0);
        Reign memory b = Reign(address(0), 0, Q / 2, Q / 2, 0, 0, 0);
        assertEq(ReignMath.excess(a, b, 1, 0), -1, "fee floors, lvr ceils");
    }
}
