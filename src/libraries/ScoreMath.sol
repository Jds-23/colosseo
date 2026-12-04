// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "v4-core/src/libraries/SafeCast.sol";

library ScoreMath {
    uint256 internal constant Q128 = 1 << 128;
    uint256 internal constant WAD = 1e18;

    function feesCf(uint256 dFee, uint256 dPerLX128, uint128 lSeat, uint128 x) internal pure returns (uint256) {
        if (dFee == 0 || dPerLX128 == 0) return 0;
        uint256 a = FullMath.mulDiv(lSeat, dPerLX128, Q128);
        uint256 y = FullMath.mulDiv(x, dPerLX128, Q128);
        return FullMath.mulDiv(dFee, a, dFee + y);
    }

    function net(uint256 fees, uint256 lvr, uint256 cost) internal pure returns (int256) {
        return SafeCast.toInt256(fees) - SafeCast.toInt256(lvr) - SafeCast.toInt256(cost);
    }

    function step(int256 netSeat, int256 netBench, uint256 value) internal pure returns (int256) {
        if (value == 0) return 0;
        int256 d = netSeat - netBench;
        if (d >= 0) return SafeCast.toInt256(FullMath.mulDiv(uint256(d), WAD, value));
        return -SafeCast.toInt256(FullMath.mulDivRoundingUp(uint256(-d), WAD, value));
    }

    function score(int256 iNow, int256 iT0) internal pure returns (int256) {
        return iNow - iT0;
    }
}
