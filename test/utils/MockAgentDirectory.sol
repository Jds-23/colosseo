// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IArenaNamer} from "../../src/interfaces/IArenaNamer.sol";

contract MockAgentDirectory is IArenaNamer {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public resolverOf;
    mapping(uint256 => bytes32) public nodeOf;
    mapping(uint256 => bytes) public nameOf;

    function set(uint256 agentId, address owner, address resolver, bytes calldata name) external {
        ownerOf[agentId] = owner;
        resolverOf[agentId] = resolver;
        nodeOf[agentId] = keccak256(name);
        nameOf[agentId] = name;
    }

    function enter(uint256, string calldata, address, address) external {}
    function crowned(uint256) external {}
    function abdicated(uint256) external {}
    function left(uint256, string calldata) external {}
    function snapshot(uint256, int256, uint256, uint256) external {}
}
