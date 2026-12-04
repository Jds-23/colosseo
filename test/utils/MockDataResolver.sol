// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IDataResolver} from "../../src/interfaces/IDataResolver.sol";

contract MockDataResolver is IDataResolver {
    error NotWriter();

    mapping(bytes32 => mapping(string => bytes)) internal store;
    mapping(bytes32 => mapping(string => address)) public writer;

    function setWriter(bytes32 node, string calldata key, address who) external {
        address w = writer[node][key];
        if (w != address(0) && w != msg.sender) revert NotWriter();
        writer[node][key] = who;
    }

    function setData(bytes32 node, string calldata key, bytes calldata value) external onlyWriter(node, key) {
        store[node][key] = value;
    }

    function data(bytes32 node, string calldata key) external view returns (bytes memory) {
        return store[node][key];
    }

    modifier onlyWriter(bytes32 node, string calldata key) {
        address w = writer[node][key];
        if (w != address(0) && w != msg.sender) revert NotWriter();
        _;
    }
}
