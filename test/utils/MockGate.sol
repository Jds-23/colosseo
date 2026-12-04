// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ColosseoHook} from "../../src/ColosseoHook.sol";
import {IRegistrarGate} from "../../src/Arena.sol";

contract MockGate is IRegistrarGate {
    ColosseoHook public immutable hook;

    constructor(ColosseoHook _hook) {
        hook = _hook;
    }

    function setRegistrar(address who, bool allowed) external {
        hook.setRegistrar(who, allowed);
    }
}
