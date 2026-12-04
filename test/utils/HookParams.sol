// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";

library HookParams {
    uint32 internal constant WINDOW_LOW = 600;
    uint32 internal constant WINDOW_HIGH = 3600;
    uint32 internal constant MIN_HOLD_FLOOR = 3600;
    address internal constant ADMIN = address(0xAD);
    uint160 internal constant FLAGS =
        uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG);

    function args(IPoolManager manager) internal pure returns (bytes memory) {
        return abi.encode(manager, WINDOW_LOW, WINDOW_HIGH, MIN_HOLD_FLOOR, ADMIN);
    }

    function args(IPoolManager manager, address admin) internal pure returns (bytes memory) {
        return abi.encode(manager, WINDOW_LOW, WINDOW_HIGH, MIN_HOLD_FLOOR, admin);
    }

    function args(IPoolManager manager, uint32 windowLow, uint32 windowHigh, uint32 minHoldFloor)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encode(manager, windowLow, windowHigh, minHoldFloor, ADMIN);
    }
}
