// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IArenaRecords {
    function data(uint256 agentId, string calldata key) external view returns (bytes memory);
    function enter(uint256 agentId, string calldata label, address wallet, address seat) external;
    function crowned(uint256 agentId) external;
    function abdicated(uint256 agentId) external;
    function left(uint256 agentId, string calldata status) external;
    function snapshot(uint256 agentId, int256 score, uint256 reigns, uint256 reignBlocks) external;
}
