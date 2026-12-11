// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LibString} from "solady/utils/LibString.sol";

import {IArenaRecords} from "./interfaces/IArenaRecords.sol";
import {Label} from "./libraries/Label.sol";

contract ArenaRecords is IArenaRecords {
    error AlreadyInitialized();
    error NotArena();
    error NotWallet();
    error NotEntered();
    error UnknownLabel();
    error LabelTaken();
    error LabelMismatch();
    error BadKey();

    event Entered(uint256 indexed agentId, string label, address wallet);
    event TextChanged(uint256 indexed agentId, string key, string value);
    event DataChanged(uint256 indexed agentId, string key);
    event CrownMoved(uint256 indexed agentId, bool crowned);

    struct Agent {
        address wallet;
        string label;
    }

    string public constant STATUS = "colosseo.status";
    string public constant SEAT = "colosseo.seat";
    string public constant MANDATE = "colosseo.mandate";

    address public arena;

    mapping(uint256 => Agent) internal agents;
    mapping(string => uint256) internal byLabel;
    mapping(uint256 => mapping(string => string)) internal texts;
    mapping(uint256 => mapping(string => bytes)) internal datas;
    uint256[] internal entered;
    uint256 internal crownSlot;

    constructor() {
        arena = address(this);
    }

    function initialize(address _arena) external {
        if (arena != address(0)) revert AlreadyInitialized();
        arena = _arena;
    }

    function text(uint256 agentId, string calldata key) external view returns (string memory) {
        return texts[agentId][key];
    }

    function data(uint256 agentId, string calldata key) external view returns (bytes memory) {
        return datas[agentId][key];
    }

    function labelOf(uint256 agentId) external view returns (string memory) {
        return agents[agentId].label;
    }

    function walletOf(uint256 agentId) external view returns (address) {
        return agents[agentId].wallet;
    }

    function agentOf(string calldata label) external view returns (uint256) {
        uint256 s = byLabel[label];
        if (s == 0) revert UnknownLabel();
        return s - 1;
    }

    function crown() external view returns (bool crowned_, uint256 agentId) {
        uint256 s = crownSlot;
        return s == 0 ? (false, 0) : (true, s - 1);
    }

    function agentCount() external view returns (uint256) {
        return entered.length;
    }

    function agentAt(uint256 i) external view returns (uint256) {
        return entered[i];
    }

    function setText(uint256 agentId, string calldata key, string calldata value) external {
        _onlyWallet(agentId);
        bytes32 k = keccak256(bytes(key));
        if (
            k != keccak256("agent-context") && k != keccak256("agent-endpoint[mcp]") && k != keccak256("avatar")
                && k != keccak256("description")
        ) revert BadKey();
        _text(agentId, key, value);
    }

    function setData(uint256 agentId, string calldata key, bytes calldata value) external {
        _onlyWallet(agentId);
        if (keccak256(bytes(key)) != keccak256(bytes(MANDATE))) revert BadKey();
        datas[agentId][key] = value;
        emit DataChanged(agentId, key);
    }

    function enter(uint256 agentId, string calldata label, address wallet, address seat) external {
        _onlyArena();
        Agent storage a = agents[agentId];
        if (bytes(a.label).length == 0) {
            Label.check(label);
            if (keccak256(bytes(label)) == keccak256("crown")) revert Label.BadLabel();
            if (byLabel[label] != 0) revert LabelTaken();
            byLabel[label] = agentId + 1;
            a.label = label;
            entered.push(agentId);
        } else if (keccak256(bytes(label)) != keccak256(bytes(a.label))) {
            revert LabelMismatch();
        }
        a.wallet = wallet;
        _text(agentId, STATUS, "seated");
        _text(agentId, SEAT, LibString.toHexString(seat));
        emit Entered(agentId, label, wallet);
    }

    function crowned(uint256 agentId) external {
        _onlyArena();
        _entered(agentId);
        uint256 prev = crownSlot;
        if (prev == agentId + 1) return;
        if (prev != 0) {
            _text(prev - 1, STATUS, "seated");
            emit CrownMoved(prev - 1, false);
        }
        crownSlot = agentId + 1;
        _text(agentId, STATUS, "crowned");
        emit CrownMoved(agentId, true);
    }

    function abdicated(uint256 agentId) external {
        _onlyArena();
        _entered(agentId);
        _vacate(agentId);
        _text(agentId, STATUS, "seated");
    }

    function left(uint256 agentId, string calldata status) external {
        _onlyArena();
        _entered(agentId);
        _vacate(agentId);
        _text(agentId, STATUS, status);
    }

    function snapshot(uint256 agentId, int256 score, uint256 reigns, uint256 reignBlocks) external {
        _onlyArena();
        _entered(agentId);
        _text(agentId, "colosseo.score", LibString.toString(score));
        _text(agentId, "colosseo.reigns", LibString.toString(reigns));
        _text(agentId, "colosseo.reignBlocks", LibString.toString(reignBlocks));
        _text(agentId, "colosseo.scoredAt", LibString.toString(block.number));
    }

    function _vacate(uint256 agentId) internal {
        if (crownSlot != agentId + 1) return;
        crownSlot = 0;
        emit CrownMoved(agentId, false);
    }

    function _text(uint256 agentId, string memory key, string memory value) internal {
        texts[agentId][key] = value;
        emit TextChanged(agentId, key, value);
    }

    function _entered(uint256 agentId) internal view {
        if (bytes(agents[agentId].label).length == 0) revert NotEntered();
    }

    function _onlyWallet(uint256 agentId) internal view {
        if (msg.sender != agents[agentId].wallet) revert NotWallet();
    }

    function _onlyArena() internal view {
        if (msg.sender != arena) revert NotArena();
    }
}
