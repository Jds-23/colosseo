// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Accountant} from "./Accountant.sol";
import {Vault} from "./Vault.sol";

interface ISeatArena {
    function seatSize() external view returns (uint256);
    function leaderSeat() external view returns (address);
}

contract Seat is Vault {
    error PerfNotZero();
    error AlreadyFunded();
    error SeatTooNarrow();
    error SeatTooSmall(uint256 value, uint256 size);
    error RebalanceTooSoon(uint256 next);
    error NotArena();
    error IsLeader();

    int24 public constant MIN_HALF_WIDTH = 100;
    uint8 internal constant FUND = 4;

    uint64 public lastRebalance;
    uint64 public fundedAt;
    address public arena;

    constructor(IPoolManager _poolManager, ColosseoHook _hook, Accountant _accountantImpl)
        Vault(_poolManager, _hook, _accountantImpl)
    {}

    function initialize(int24 _tickLower, int24 _tickUpper) public override {
        if (perfBps() != 0) revert PerfNotZero();
        _requireWidth(_tickLower, _tickUpper);
        super.initialize(_tickLower, _tickUpper);
        arena = msg.sender;
    }

    function deposit(uint256, uint256, uint256) public pure override returns (uint256) {
        revert NotArena();
    }

    function fund(uint256 amount0Max, uint256 amount1Max, uint256 minShares) external returns (uint256 shares) {
        if (msg.sender != arena) revert NotArena();
        if (fundedAt != 0) revert AlreadyFunded();
        idle0 += amount0Max;
        idle1 += amount1Max;
        shares =
            abi.decode(poolManager.unlock(abi.encode(FUND, abi.encode(amount0Max, amount1Max, minShares))), (uint256));
        uint256 size = ISeatArena(arena).seatSize();
        if (shares < size) revert SeatTooSmall(shares, size);
        fundedAt = uint64(block.timestamp);
        _send(idle0, idle1, curator());
        idle0 = 0;
        idle1 = 0;
    }

    function migrate(uint256, Vault, uint256) public pure override returns (uint256) {
        revert NotArena();
    }

    function migrateIn(address, uint256, uint256, uint256) external pure override returns (uint256) {
        revert NotArena();
    }

    function withdraw(uint256 shares, address to) public override returns (uint256, uint256) {
        _requireNotLeader();
        return super.withdraw(shares, to);
    }

    function emergencyWithdraw(uint256 shares, address to) public override returns (uint256, uint256) {
        _requireNotLeader();
        return super.emergencyWithdraw(shares, to);
    }

    function rebalance(int24 lo, int24 hi, SwapParams calldata swap) public override returns (uint256 cost) {
        _requireWidth(lo, hi);
        uint256 next = uint256(lastRebalance) + hook.getMeter(id()).window;
        if (block.timestamp < next) revert RebalanceTooSoon(next);
        lastRebalance = uint64(block.timestamp);
        cost = super.rebalance(lo, hi, swap);
    }

    function _unlockOther(uint8 action, bytes memory args) internal override returns (bytes memory) {
        if (action != FUND) revert();
        (uint256 a0, uint256 a1, uint256 minShares) = abi.decode(args, (uint256, uint256, uint256));
        return abi.encode(_deposit(curator(), address(this), a0, a1, minShares));
    }

    function _authRebalance() internal view override {
        if (msg.sender != arena) revert NotArena();
    }

    function _requireNotLeader() internal view {
        if (ISeatArena(arena).leaderSeat() == address(this)) revert IsLeader();
    }

    function _requireWidth(int24 lo, int24 hi) internal pure {
        if (hi - lo < 2 * MIN_HALF_WIDTH) revert SeatTooNarrow();
    }
}
