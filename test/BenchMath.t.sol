// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {BenchMath} from "../src/libraries/BenchMath.sol";

contract BenchMathTest is Test {
    uint256 constant Q96 = 1 << 96;

    function testFuzz_phiFee_roundsUp(uint128 dFG0, uint128 dFG1, int24 tick) public pure {
        tick = int24(bound(tick, TickMath.MIN_TICK, TickMath.MAX_TICK));
        uint160 s = TickMath.getSqrtPriceAtTick(tick);
        uint256 exactFloor = FullMath.mulDiv(FullMath.mulDiv(dFG0, s, Q96), s, Q96);
        uint256 inc = BenchMath.phiFeeIncrement(dFG0, dFG1, s);
        uint256 feePart = inc - dFG1;
        assertGe(feePart, exactFloor);
        assertLe(feePart, exactFloor + s / Q96 + 3);
    }

    function test_phiFee_saturatesInsteadOfReverting() public pure {
        uint160 s = TickMath.MAX_SQRT_PRICE - 1;
        assertEq(BenchMath.phiFeeIncrement(type(uint256).max / 2, 0, s), type(uint256).max);
        assertEq(BenchMath.phiFeeIncrement(type(uint256).max, 0, s), type(uint256).max);
    }

    function test_phiFee_token1Only_exact() public pure {
        assertEq(BenchMath.phiFeeIncrement(0, 12345, TickMath.getSqrtPriceAtTick(777)), 12345);
    }
}
