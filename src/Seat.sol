// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Accountant} from "./Accountant.sol";
import {Vault} from "./Vault.sol";

contract Seat is Vault {
    error PerfNotZero();
    error AlreadyFunded();
    error SeatTooNarrow();
    error RebalanceTooSoon(uint256 next);

    int24 public constant MIN_HALF_WIDTH = 100;

    uint64 public lastRebalance;

    constructor(IPoolManager _poolManager, ColosseoHook _hook, Accountant _accountantImpl)
        Vault(_poolManager, _hook, _accountantImpl)
    {}

    function initialize(int24 _tickLower, int24 _tickUpper) public override {
        if (perfBps() != 0) revert PerfNotZero();
        _requireWidth(_tickLower, _tickUpper);
        super.initialize(_tickLower, _tickUpper);
    }

    function deposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares)
        public
        override
        returns (uint256 shares)
    {
        if (msg.sender != curator()) revert NotCurator();
        if (totalSupply != 0) revert AlreadyFunded();
        shares = super.deposit(amount0Max, amount1Max, minShares);
    }

    function rebalance(int24 lo, int24 hi, SwapParams calldata swap) public override returns (uint256 cost) {
        _requireWidth(lo, hi);
        uint256 next = uint256(lastRebalance) + hook.getMeter(id()).window;
        if (block.timestamp < next) revert RebalanceTooSoon(next);
        lastRebalance = uint64(block.timestamp);
        cost = super.rebalance(lo, hi, swap);
    }

    function _requireWidth(int24 lo, int24 hi) internal pure {
        if (hi - lo < 2 * MIN_HALF_WIDTH) revert SeatTooNarrow();
    }
}
