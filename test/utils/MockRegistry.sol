// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IUserRegistry, RoleGrant, RegistryRoles, EACRoles} from "../../src/interfaces/IENSv2.sol";

interface IERC1155Receiver {
    function onERC1155Received(address operator, address from, uint256 id, uint256 value, bytes calldata data)
        external
        returns (bytes4);
}

contract MockRegistry is IUserRegistry {
    error EACUnauthorizedAccountRoles(uint256 resource, uint256 roleBitmap, address account);
    error AlreadyInitialized();
    error EACInvalidRoleBitmap(uint256 roleBitmap);
    error LabelAlreadyRegistered(string label);
    error CannotSetPastExpiry(uint64 expiry);
    error LabelExpired(uint256 tokenId);
    error ERC1155InvalidReceiver(address receiver);
    error Broken();

    struct Entry {
        address owner;
        address subregistry;
        address resolver;
        uint64 expiry;
    }

    bool public initialized;
    bool public broken;
    mapping(uint256 => Entry) public entries;
    mapping(address => uint256) public rootRoles;
    mapping(uint256 => mapping(address => uint256)) public roles;

    event LabelRegistered(uint256 indexed tokenId, string label, address owner, uint64 expiry);

    function initialize(RoleGrant[] calldata grants) external {
        if (initialized) revert AlreadyInitialized();
        initialized = true;
        for (uint256 i; i < grants.length; ++i) {
            _checkBitmap(grants[i].roleBitmap);
            rootRoles[grants[i].account] |= grants[i].roleBitmap;
        }
    }

    function setBroken(bool b) external {
        broken = b;
    }

    function register(
        string calldata label,
        address owner,
        address registry,
        address resolver,
        uint256 roleBitmap,
        uint64 expiry
    ) external returns (uint256 id) {
        _auth(0, RegistryRoles.REGISTRAR);
        _checkBitmap(roleBitmap);
        id = _key(uint256(keccak256(bytes(label))));
        if (entries[id].expiry > block.timestamp) revert LabelAlreadyRegistered(label);
        if (expiry <= block.timestamp) revert CannotSetPastExpiry(expiry);
        entries[id] = Entry(owner, registry, resolver, expiry);
        roles[id][owner] = roleBitmap;
        emit LabelRegistered(id, label, owner, expiry);
        _accept(owner, id);
    }

    function setSubregistry(uint256 anyId, address registry) external {
        uint256 id = _live(anyId);
        _auth(id, RegistryRoles.SET_SUBREGISTRY);
        entries[id].subregistry = registry;
    }

    function setResolver(uint256 anyId, address resolver) external {
        uint256 id = _live(anyId);
        _auth(id, RegistryRoles.SET_RESOLVER);
        entries[id].resolver = resolver;
    }

    function getSubregistry(string calldata label) external view returns (address) {
        Entry storage e = entries[_key(uint256(keccak256(bytes(label))))];
        return e.expiry > block.timestamp ? e.subregistry : address(0);
    }

    function getResolver(string calldata label) external view returns (address) {
        Entry storage e = entries[_key(uint256(keccak256(bytes(label))))];
        return e.expiry > block.timestamp ? e.resolver : address(0);
    }

    function findOwner(string calldata label) external view returns (address) {
        Entry storage e = entries[_key(uint256(keccak256(bytes(label))))];
        return e.expiry > block.timestamp ? e.owner : address(0);
    }

    function grantRootRoles(uint256 roleBitmap, address account) external returns (bool) {
        _checkBitmap(roleBitmap);
        _auth(0, roleBitmap << 128);
        rootRoles[account] |= roleBitmap;
        return true;
    }

    function hasRoles(uint256 anyId, uint256 roleBitmap, address account) public view returns (bool) {
        return (rootRoles[account] | roles[_key(anyId)][account]) & roleBitmap == roleBitmap;
    }

    function _key(uint256 anyId) internal pure returns (uint256) {
        return anyId & ~uint256(type(uint32).max);
    }

    function _live(uint256 anyId) internal view returns (uint256 id) {
        id = _key(anyId);
        if (entries[id].expiry <= block.timestamp) revert LabelExpired(anyId);
    }

    function _accept(address owner, uint256 id) internal {
        if (owner.code.length == 0) return;
        try IERC1155Receiver(owner).onERC1155Received(msg.sender, address(0), id, 1, "") returns (bytes4 r) {
            if (r == IERC1155Receiver.onERC1155Received.selector) return;
        } catch {}
        revert ERC1155InvalidReceiver(owner);
    }

    function _auth(uint256 id, uint256 roleBitmap) internal view {
        if (broken) revert Broken();
        if (!hasRoles(id, roleBitmap, msg.sender)) revert EACUnauthorizedAccountRoles(id, roleBitmap, msg.sender);
    }

    function _checkBitmap(uint256 roleBitmap) internal pure {
        if (roleBitmap & ~EACRoles.ALL != 0) revert EACInvalidRoleBitmap(roleBitmap);
    }
}
