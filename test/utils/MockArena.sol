// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {CrownVault} from "../../src/CrownVault.sol";

contract MockArena {
    address public leader;

    function setLeader(address l) external {
        leader = l;
    }

    function rebalance(CrownVault v, int24 lo, int24 hi, SwapParams calldata swap) external returns (uint256) {
        return v.rebalance(lo, hi, swap);
    }

    function checkpoint(CrownVault v, address c) external {
        v.checkpoint(c);
    }
}
