// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Accountant} from "./Accountant.sol";
import {CrownVault} from "./CrownVault.sol";
import {Seat} from "./Seat.sol";
import {CloneArgs} from "./libraries/CloneArgs.sol";

interface IFollowArena {
    function seatOfAgent(uint256 agentId) external view returns (address);
}

contract FollowVault is CrownVault {
    error UseSync();
    error InSync();

    event Synced(address indexed curator, int24 tickLower, int24 tickUpper, uint256 cost);

    uint256 internal constant ARG_TARGET = 104;
    uint256 public constant SILENCE_WINDOWS = 3;

    address public steerer;

    constructor(IPoolManager _poolManager, ColosseoHook _hook, Accountant _accountantImpl)
        CrownVault(_poolManager, _hook, _accountantImpl)
    {}

    function initialize(int24 _tickLower, int24 _tickUpper) public override {
        super.initialize(_tickLower, _tickUpper);
        accountant().checkpoint(address(0));
    }

    function target() public view returns (uint256) {
        return uint256(CloneArgs.word(ARG_TARGET));
    }

    function seat() public view returns (address) {
        return IFollowArena(arena()).seatOfAgent(target());
    }

    function curator() public view override returns (address) {
        address s = seat();
        return s == address(0) ? address(0) : Seat(s).curator();
    }

    function silence() public view returns (uint256) {
        return SILENCE_WINDOWS * hook.getMeter(id()).window;
    }

    function course() public view returns (address c, int24 lo, int24 hi) {
        address s = seat();
        if (s != address(0)) {
            uint256 last = Seat(s).lastRebalance();
            uint256 funded = Seat(s).fundedAt();
            if (funded > last) last = funded;
            if (block.timestamp <= last + silence()) {
                return (Seat(s).curator(), Seat(s).tickLower(), Seat(s).tickUpper());
            }
        }
        int24 ts = CloneArgs.i24(ARG_TICK_SPACING);
        return (address(0), TickMath.minUsableTick(ts), TickMath.maxUsableTick(ts));
    }

    function sync(SwapParams calldata swap) external returns (uint256 cost) {
        (address c, int24 lo, int24 hi) = course();
        bool moved = lo != tickLower || hi != tickUpper;
        if (c == steerer && !moved) revert InSync();
        _requireNoDrift(_sHat());
        if (c != steerer) {
            steerer = c;
            poolManager.unlock(abi.encode(CHECKPOINT, abi.encode(c)));
        }
        if (moved) cost = abi.decode(poolManager.unlock(abi.encode(REBALANCE, abi.encode(lo, hi, swap))), (uint256));
        emit Synced(c, lo, hi, cost);
    }

    function checkpoint(address) external pure override {
        revert UseSync();
    }

    function rebalance(int24, int24, SwapParams calldata) public pure override returns (uint256) {
        revert UseSync();
    }
}
