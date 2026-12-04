// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";

library LvrMath {
    uint256 internal constant K_X128 = 850620854508044642458543378811;
    uint256 internal constant K15_X128 = 1275931281762066963687815068216;
    uint256 internal constant Q112 = 1 << 112;

    function windowIncrement(int40 prevQ8, int40 newQ8, uint160 sPrevX96, uint160 sNewX96)
        internal
        pure
        returns (uint256 inc)
    {
        int256 d = int256(newQ8) - int256(prevQ8);
        if (d == 0) return 0;
        uint256 dm = uint256(d * d);
        uint256 sAvg = (uint256(sPrevX96) + uint256(sNewX96) + 1) >> 1;
        inc = FullMath.mulDivRoundingUp(dm * K15_X128, sAvg, Q112);
    }

    function sqrtAtMeanUp(int40 meanQ8) internal pure returns (uint160) {
        int24 t = floorTick(meanQ8);
        if (t < TickMath.MAX_TICK) t += 1;
        return TickMath.getSqrtPriceAtTick(t);
    }

    function floorTick(int40 meanQ8) internal pure returns (int24) {
        return int24(meanQ8 >> 8);
    }

    function floorDiv(int256 a, int256 b) internal pure returns (int256 q) {
        q = a / b;
        if (a % b != 0 && a < 0) q -= 1;
    }
}
