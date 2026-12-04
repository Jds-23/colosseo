// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";

library BenchMath {
    uint256 internal constant Q96 = 1 << 96;

    function phiFeeIncrement(uint256 dFG0X128, uint256 dFG1X128, uint160 sX96) internal pure returns (uint256 inc) {
        uint256 lim = sX96 > Q96 ? FullMath.mulDiv(type(uint256).max, Q96, sX96) : type(uint256).max;
        uint256 b;
        if (dFG0X128 >= lim) {
            b = type(uint256).max;
        } else {
            uint256 a = FullMath.mulDivRoundingUp(dFG0X128, sX96, Q96);
            b = a >= lim ? type(uint256).max : FullMath.mulDivRoundingUp(a, sX96, Q96);
        }
        unchecked {
            inc = b + dFG1X128;
        }
    }
}
