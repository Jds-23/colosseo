// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IDataResolver {
    function data(bytes32 node, string calldata key) external view returns (bytes memory);
}
