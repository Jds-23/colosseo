// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";

struct Idx {
    uint256 fee;
    uint256 lvr;
    uint256 lsec;
    uint256 cost;
}

library VaultIdx {
    uint256 internal constant Q64 = 1 << 64;

    function accrue(Idx memory x, uint256 feeValue, uint256 dLvr, uint64 dSec, uint128 l, uint256 supply)
        internal
        pure
    {
        if (supply == 0) return;
        unchecked {
            x.fee += FullMath.mulDiv(feeValue, FixedPoint128.Q128, supply);
            uint256 lvr = FullMath.mulDivRoundingUp(l, dLvr, FixedPoint128.Q128);
            x.lvr += FullMath.mulDivRoundingUp(lvr, FixedPoint128.Q128, supply);
            uint256 ls = uint256(l) * dSec;
            x.lsec += FullMath.mulDivRoundingUp(ls, Q64, supply);
        }
    }
}
