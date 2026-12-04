// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {LvrMath} from "../src/libraries/LvrMath.sol";

contract LvrMathTest is Test {
    int40 constant MAX_Q8 = int40(887272) * 256;

    function test_zeroMove_isZero() public pure {
        assertEq(LvrMath.windowIncrement(1234, 1234, 1 << 96, 1 << 96), 0);
    }

    function testFuzz_floorDiv(int256 a, int256 b) public pure {
        a = bound(a, -1e30, 1e30);
        b = bound(b, 1, 1e12);
        int256 q = LvrMath.floorDiv(a, b);
        assertLe(q * b, a);
        assertGt((q + 1) * b, a);
    }

    function testFuzz_floorTick(int40 q) public pure {
        q = int40(bound(q, -MAX_Q8, MAX_Q8));
        int24 t = LvrMath.floorTick(q);
        assertLe(int256(t) * 256, int256(q));
        assertGt((int256(t) + 1) * 256, int256(q));
    }
}
