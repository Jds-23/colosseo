// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "v4-core/src/libraries/SqrtPriceMath.sol";
import {LvrMath} from "./LvrMath.sol";

library VaultMath {
    uint256 internal constant Q96 = 1 << 96;

    function value0(uint256 x, uint160 sX96, bool roundUp) internal pure returns (uint256) {
        if (roundUp) return FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(x, sX96, Q96), sX96, Q96);
        return FullMath.mulDiv(FullMath.mulDiv(x, sX96, Q96), sX96, Q96);
    }

    function fullRangeLiquidity(uint256 v, uint160 sX96) internal pure returns (uint128) {
        uint256 l = FullMath.mulDivRoundingUp(v, Q96, 2 * uint256(sX96));
        return l > type(uint128).max ? type(uint128).max : uint128(l);
    }

    function stubPerL(int24 lastTick, int40 lastMeanQ8, uint256 tau, uint256 W, uint96 rateX32, uint160 sMeanX96)
        internal
        pure
        returns (uint256)
    {
        int256 d = int256(lastTick) * 256 - int256(lastMeanQ8);
        uint256 dm = uint256(d * d);
        uint256 partialX64 = FullMath.mulDivRoundingUp(dm * 3 * (2 * tau + W), 1 << 48, 2 * (3 * tau + W));
        uint256 rateSpanX64 = uint256(rateX32) * (2 * tau + W) << 31;
        uint256 m = partialX64 > rateSpanX64 ? partialX64 : rateSpanX64;
        if (m == 0) return 0;
        int24 t = lastTick < TickMath.MAX_TICK ? lastTick + 1 : lastTick;
        uint256 sAvg = (uint256(sMeanX96) + uint256(TickMath.getSqrtPriceAtTick(t)) + 1) >> 1;
        return FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(m, LvrMath.K_X128, 1 << 64), sAvg, Q96);
    }

    function expectedPerL(uint96 rateX32, uint256 secs, uint160 sX96) internal pure returns (uint256) {
        uint256 x = uint256(rateX32) * secs;
        if (x == 0) return 0;
        return FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(x, LvrMath.K_X128, 1 << 32), sX96, Q96);
    }

    function positionValue(uint128 l, int24 lo, int24 hi, uint160 sX96) internal pure returns (uint256) {
        uint160 sLo = TickMath.getSqrtPriceAtTick(lo);
        uint160 sHi = TickMath.getSqrtPriceAtTick(hi);
        uint256 a0;
        uint256 a1;
        if (sX96 <= sLo) {
            a0 = SqrtPriceMath.getAmount0Delta(sLo, sHi, l, false);
        } else if (sX96 < sHi) {
            a0 = SqrtPriceMath.getAmount0Delta(sX96, sHi, l, false);
            a1 = SqrtPriceMath.getAmount1Delta(sLo, sX96, l, false);
        } else {
            a1 = SqrtPriceMath.getAmount1Delta(sLo, sHi, l, false);
        }
        return value0(a0, sX96, false) + a1;
    }

    function perfFee(
        int256 excess,
        int256 h,
        uint256 carry,
        uint16 perfBps,
        uint128 lRem,
        uint128 lBefore,
        uint256 dust
    ) internal pure returns (uint256 fee) {
        int256 e = excess - int256(carry);
        if (e <= 0 || h <= 0 || uint256(h) <= dust) return 0;
        uint256 m = uint256(e) < uint256(h) ? uint256(e) : uint256(h);
        fee = FullMath.mulDiv(FullMath.mulDiv(m, lRem, lBefore), perfBps, 10_000);
    }

    function splitFee(uint256 fee, uint256 w0, uint256 w1, uint160 sX96)
        internal
        pure
        returns (uint256 t0, uint256 t1)
    {
        if (fee == 0) return (0, 0);
        uint256 v = value0(w0, sX96, true) + w1;
        if (v == 0) return (0, 0);
        if (fee > v) fee = v;
        t0 = FullMath.mulDiv(w0, fee, v);
        t1 = FullMath.mulDiv(w1, fee, v);
    }
}
