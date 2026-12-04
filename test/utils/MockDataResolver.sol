// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IDataResolver} from "../../src/interfaces/IDataResolver.sol";
import {IExtendedResolver} from "../../src/interfaces/IExtendedResolver.sol";

contract MockDataResolver is IDataResolver, IExtendedResolver {
    error NotWriter();
    error NameMismatch();
    error UnsupportedProfile();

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

    function resolve(bytes calldata name, bytes calldata call) external view returns (bytes memory) {
        if (bytes4(call[:4]) != IDataResolver.data.selector) revert UnsupportedProfile();
        (bytes32 node, string memory key) = abi.decode(call[4:], (bytes32, string));
        if (node != keccak256(name)) revert NameMismatch();
        return abi.encode(store[node][key]);
    }

    modifier onlyWriter(bytes32 node, string calldata key) {
        address w = writer[node][key];
        if (w != address(0) && w != msg.sender) revert NotWriter();
        _;
    }
}
