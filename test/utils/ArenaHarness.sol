// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {ColosseoHook} from "../../src/ColosseoHook.sol";
import {Arena} from "../../src/Arena.sol";
import {Seat} from "../../src/Seat.sol";
import {IIdentityRegistry, IReputationRegistry} from "../../src/interfaces/IERC8004.sol";

contract ArenaHarness is Arena {
    constructor(
        IPoolManager _poolManager,
        ColosseoHook _hook,
        Seat _seatImpl,
        IIdentityRegistry _identity,
        IReputationRegistry _reputation
    ) Arena(_poolManager, _hook, _seatImpl, _identity, _reputation) {}

    function crown(address seat, SwapParams calldata vaultSwap) external {
        _crown(seat, vaultSwap);
    }
}
