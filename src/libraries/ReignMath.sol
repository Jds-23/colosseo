// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";

struct Reign {
    address curator;
    uint32 ts;
    uint256 idxFee;
    uint256 idxLvr;
    uint256 idxCost;
    uint256 phiFee;
    uint256 lvrGlobal;
}

library ReignMath {
    function excess(Reign memory a, Reign memory b, uint256 sh, uint256 lF) internal pure returns (int256 e) {
        uint256 q = FixedPoint128.Q128;
        unchecked {
            e = int256(FullMath.mulDiv(sh, b.idxFee - a.idxFee, q))
                - int256(FullMath.mulDivRoundingUp(sh, b.idxLvr - a.idxLvr, q))
                - int256(FullMath.mulDivRoundingUp(sh, b.idxCost - a.idxCost, q))
                - int256(FullMath.mulDivRoundingUp(lF, b.phiFee - a.phiFee, q))
                + int256(FullMath.mulDivRoundingUp(lF, b.lvrGlobal - a.lvrGlobal, q));
        }
    }

    function split(uint256 fee, int256[] memory e) internal pure returns (uint256[] memory f) {
        uint256 n = e.length;
        f = new uint256[](n);
        if (fee == 0 || n == 0) return f;
        uint256 total;
        for (uint256 i; i < n; i++) {
            if (e[i] > 0) total += uint256(e[i]);
        }
        if (total == 0) {
            f[n - 1] = fee;
            return f;
        }
        for (uint256 i; i < n; i++) {
            if (e[i] > 0) f[i] = FullMath.mulDiv(fee, uint256(e[i]), total);
        }
    }
}
