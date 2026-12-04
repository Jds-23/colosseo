// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ColosseoHook} from "../../src/ColosseoHook.sol";
import {Scorer} from "../../src/Scorer.sol";

contract ScorerHarness is Scorer {
    constructor(ColosseoHook _hook) Scorer(_hook) {}

    function cut(uint128 lV, int24 vlo, int24 vhi, int24 lo, int24 hi) external pure returns (uint256) {
        return _cut(lV, vlo, vhi, lo, hi);
    }
}
