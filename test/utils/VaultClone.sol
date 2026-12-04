// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

import {Vault} from "../../src/Vault.sol";

library VaultClone {
    using PoolIdLibrary for PoolKey;

    function args(PoolKey memory key, address curator, uint16 perfBps, uint16 maxRebalCostBps, uint16 maxDriftBps)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            curator,
            key.toId(),
            Currency.unwrap(key.currency0),
            Currency.unwrap(key.currency1),
            key.fee,
            key.tickSpacing,
            perfBps,
            maxRebalCostBps,
            maxDriftBps
        );
    }

    function deploy(
        Vault impl,
        PoolKey memory key,
        address curator,
        uint16 perfBps,
        int24 tickLower,
        int24 tickUpper,
        uint16 maxRebalCostBps,
        uint16 maxDriftBps
    ) internal returns (Vault vault) {
        vault = Vault(LibClone.clone(address(impl), args(key, curator, perfBps, maxRebalCostBps, maxDriftBps)));
        vault.initialize(tickLower, tickUpper);
    }
}
