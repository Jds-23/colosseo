// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IArenaRecords} from "../../src/interfaces/IArenaRecords.sol";

contract MockRecords is IArenaRecords {
    mapping(uint256 => mapping(string => bytes)) internal store;

    function setData(uint256 agentId, string calldata key, bytes calldata value) external {
        store[agentId][key] = value;
    }

    function data(uint256 agentId, string calldata key) external view returns (bytes memory) {
        return store[agentId][key];
    }

    function enter(uint256, string calldata, address, address) external {}
    function crowned(uint256) external {}
    function abdicated(uint256) external {}
    function left(uint256, string calldata) external {}
    function snapshot(uint256, int256, uint256, uint256) external {}
}
