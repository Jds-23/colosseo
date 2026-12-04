// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAgentDirectory} from "../../src/interfaces/IAgentDirectory.sol";

contract MockAgentDirectory is IAgentDirectory {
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
}
