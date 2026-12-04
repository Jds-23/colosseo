// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IIdentityRegistry, IReputationRegistry} from "../../src/interfaces/IERC8004.sol";

contract MockIdentity is IIdentityRegistry {
    error ERC721NonexistentToken(uint256 agentId);

    mapping(uint256 => address) internal owners;
    mapping(uint256 => address) public getAgentWallet;
    mapping(uint256 => mapping(address => bool)) public isOperator;

    function set(uint256 agentId, address owner, address wallet) external {
        owners[agentId] = owner;
        getAgentWallet[agentId] = wallet;
    }

    function setOperator(uint256 agentId, address who, bool ok) external {
        isOperator[agentId][who] = ok;
    }

    function ownerOf(uint256 agentId) public view returns (address o) {
        o = owners[agentId];
        if (o == address(0)) revert ERC721NonexistentToken(agentId);
    }

    function isAuthorizedOrOwner(address who, uint256 agentId) external view returns (bool) {
        return ownerOf(agentId) == who || isOperator[agentId][who];
    }
}

contract MockReputation is IReputationRegistry {
    error SelfFeedback();
    error ClientsRequired();
    error Broken();

    struct Feedback {
        address client;
        int128 value;
        string tag1;
        string tag2;
    }

    MockIdentity public immutable identity;
    bool public broken;
    mapping(uint256 => Feedback[]) internal feedback;

    constructor(MockIdentity id) {
        identity = id;
    }

    function setBroken(bool b) external {
        broken = b;
    }

    function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8,
        string calldata tag1,
        string calldata tag2,
        string calldata,
        string calldata,
        bytes32
    ) external {
        if (broken) revert Broken();
        if (identity.isAuthorizedOrOwner(msg.sender, agentId)) revert SelfFeedback();
        feedback[agentId].push(Feedback(msg.sender, value, tag1, tag2));
    }

    function getSummary(uint256 agentId, address[] calldata clients, string calldata tag1, string calldata tag2)
        external
        view
        returns (uint64 count, int128 summaryValue, uint8)
    {
        if (clients.length == 0) revert ClientsRequired();
        Feedback[] storage fs = feedback[agentId];
        int256 sum;
        for (uint256 i; i < fs.length; ++i) {
            if (!_match(fs[i], clients, tag1, tag2)) continue;
            ++count;
            sum += fs[i].value;
        }
        if (count > 0) summaryValue = int128(sum / int256(uint256(count)));
    }

    function _match(Feedback storage f, address[] calldata clients, string calldata tag1, string calldata tag2)
        internal
        view
        returns (bool)
    {
        if (bytes(tag1).length != 0 && keccak256(bytes(f.tag1)) != keccak256(bytes(tag1))) return false;
        if (bytes(tag2).length != 0 && keccak256(bytes(f.tag2)) != keccak256(bytes(tag2))) return false;
        for (uint256 i; i < clients.length; ++i) {
            if (clients[i] == f.client) return true;
        }
        return false;
    }
}
