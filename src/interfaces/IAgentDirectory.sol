// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IAgentDirectory {
    function ownerOf(uint256 agentId) external view returns (address);
    function resolverOf(uint256 agentId) external view returns (address);
    function nodeOf(uint256 agentId) external view returns (bytes32);
    function nameOf(uint256 agentId) external view returns (bytes memory);
}
