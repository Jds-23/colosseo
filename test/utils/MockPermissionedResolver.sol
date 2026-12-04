// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPermissionedResolver, RoleGrant, ResolverRoles, EACRoles} from "../../src/interfaces/IENSv2.sol";
import {DnsName} from "../../src/libraries/DnsName.sol";

contract MockPermissionedResolver is IPermissionedResolver {
    error EACUnauthorizedAccountRoles(uint256 resource, uint256 roleBitmap, address account);
    error AlreadyInitialized();
    error EACInvalidRoleBitmap(uint256 roleBitmap);
    error UnsupportedSetter();
    error UnsupportedProfile();
    error InvalidRecord();

    bool public initialized;
    bool internal seeding;
    uint256 public recordCount;
    mapping(address => uint256) public rootRoles;
    mapping(uint256 => mapping(address => uint256)) public roles;
    mapping(bytes32 => uint256) public recordOf;
    mapping(uint256 => mapping(string => string)) internal texts;
    mapping(uint256 => mapping(string => bytes)) internal datas;
    mapping(uint256 => mapping(uint256 => bytes)) internal addrs;

    function initialize(RoleGrant[] calldata grants, bytes[] calldata calls) external {
        if (initialized) revert AlreadyInitialized();
        initialized = true;
        for (uint256 i; i < grants.length; ++i) {
            _checkBitmap(grants[i].roleBitmap);
            rootRoles[grants[i].account] |= grants[i].roleBitmap;
        }
        seeding = true;
        for (uint256 i; i < calls.length; ++i) {
            (bool ok, bytes memory r) = address(this).call(calls[i]);
            if (!ok) {
                assembly {
                    revert(add(r, 32), mload(r))
                }
            }
        }
        seeding = false;
    }

    function setText(bytes calldata name, string calldata key, string calldata value) external {
        _auth(uint256(keccak256(bytes(key))), ResolverRoles.SET_TEXT);
        texts[_record(name)][key] = value;
    }

    function setAddress(bytes calldata name, uint256 coinType, bytes calldata addr) external {
        _auth(uint256(keccak256(abi.encodePacked(coinType))), ResolverRoles.SET_ADDRESS);
        addrs[_record(name)][coinType] = addr;
    }

    function setData(bytes calldata name, string calldata key, bytes calldata value) external {
        _auth(uint256(keccak256(bytes(key))), ResolverRoles.SET_DATA);
        datas[_record(name)][key] = value;
    }

    function linkToRecord(bytes calldata name, uint256 recordId) external {
        _auth(0, ResolverRoles.LINK);
        if (recordId == 0 || recordId > recordCount) revert InvalidRecord();
        recordOf[DnsName.namehash(name)] = recordId;
    }

    function grantSetterRoles(bytes calldata setter, address account) external returns (bool) {
        (uint256 resource, uint256 role) = _decodeSetter(setter);
        _auth(resource, role << 128);
        roles[resource][account] |= role;
        return true;
    }

    function grantRootRoles(uint256 roleBitmap, address account) external returns (bool) {
        _checkBitmap(roleBitmap);
        _authRoot(roleBitmap << 128);
        rootRoles[account] |= roleBitmap;
        return true;
    }

    function revokeRoles(uint256 resource, uint256 roleBitmap, address account) external returns (bool) {
        _checkBitmap(roleBitmap);
        _auth(resource, roleBitmap << 128);
        roles[resource][account] &= ~roleBitmap;
        return true;
    }

    function resolve(bytes calldata name, bytes calldata call) external view returns (bytes memory) {
        uint256 id = recordOf[DnsName.namehash(name)];
        if (id == 0) id = recordOf[bytes32(0)];
        bytes4 sel = bytes4(call[:4]);
        if (sel == bytes4(keccak256("text(bytes32,string)"))) {
            (, string memory key) = abi.decode(call[4:], (bytes32, string));
            return abi.encode(texts[id][key]);
        }
        if (sel == bytes4(keccak256("data(bytes32,string)"))) {
            (, string memory key) = abi.decode(call[4:], (bytes32, string));
            return abi.encode(datas[id][key]);
        }
        if (sel == bytes4(keccak256("addr(bytes32)"))) {
            return abi.encode(address(bytes20(addrs[id][60])));
        }
        if (sel == bytes4(keccak256("addr(bytes32,uint256)"))) {
            (, uint256 coinType) = abi.decode(call[4:], (bytes32, uint256));
            return abi.encode(addrs[id][coinType]);
        }
        revert UnsupportedProfile();
    }

    function hasRoles(uint256 resource, uint256 roleBitmap, address account) public view returns (bool) {
        return (rootRoles[account] | roles[resource][account]) & roleBitmap == roleBitmap;
    }

    function _record(bytes calldata name) internal returns (uint256 id) {
        bytes32 node = DnsName.namehash(name);
        id = recordOf[node];
        if (id == 0) {
            id = ++recordCount;
            recordOf[node] = id;
        }
    }

    function _decodeSetter(bytes calldata setter) internal pure returns (uint256 resource, uint256 role) {
        bytes4 sel = bytes4(setter[:4]);
        if (sel == this.setText.selector) {
            (, string memory key,) = abi.decode(setter[4:], (bytes, string, string));
            return (uint256(keccak256(bytes(key))), ResolverRoles.SET_TEXT);
        }
        if (sel == this.setData.selector) {
            (, string memory key,) = abi.decode(setter[4:], (bytes, string, bytes));
            return (uint256(keccak256(bytes(key))), ResolverRoles.SET_DATA);
        }
        if (sel == this.setAddress.selector) {
            (, uint256 coinType,) = abi.decode(setter[4:], (bytes, uint256, bytes));
            return (uint256(keccak256(abi.encodePacked(coinType))), ResolverRoles.SET_ADDRESS);
        }
        revert UnsupportedSetter();
    }

    function _auth(uint256 resource, uint256 roleBitmap) internal view {
        if (seeding && msg.sender == address(this)) return;
        if (!hasRoles(resource, roleBitmap, msg.sender)) {
            revert EACUnauthorizedAccountRoles(resource, roleBitmap, msg.sender);
        }
    }

    function _authRoot(uint256 roleBitmap) internal view {
        if (rootRoles[msg.sender] & roleBitmap != roleBitmap) {
            revert EACUnauthorizedAccountRoles(0, roleBitmap, msg.sender);
        }
    }

    function _checkBitmap(uint256 roleBitmap) internal pure {
        if (roleBitmap & ~EACRoles.ALL != 0) revert EACInvalidRoleBitmap(roleBitmap);
    }
}
