// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IExtendedResolver} from "./IExtendedResolver.sol";

struct RoleGrant {
    address account;
    uint256 roleBitmap;
}

library EACRoles {
    uint256 internal constant ALL = 0x1111111111111111111111111111111111111111111111111111111111111111;
}

library RegistryRoles {
    uint256 internal constant REGISTRAR = 1 << 0;
    uint256 internal constant UNREGISTER = 1 << 12;
    uint256 internal constant SET_SUBREGISTRY = 1 << 20;
    uint256 internal constant SET_RESOLVER = 1 << 24;
}

library ResolverRoles {
    uint256 internal constant SET_ADDRESS = 1 << 0;
    uint256 internal constant SET_TEXT = 1 << 4;
    uint256 internal constant SET_DATA = 1 << 24;
    uint256 internal constant LINK = 1 << 28;
}

interface IPermissionedRegistry {
    function register(
        string calldata label,
        address owner,
        address registry,
        address resolver,
        uint256 roleBitmap,
        uint64 expiry
    ) external returns (uint256 tokenId);
    function setSubregistry(uint256 anyId, address registry) external;
    function setResolver(uint256 anyId, address resolver) external;
    function getSubregistry(string calldata label) external view returns (address);
    function getResolver(string calldata label) external view returns (address);
    function grantRootRoles(uint256 roleBitmap, address account) external returns (bool);
}

interface IUserRegistry is IPermissionedRegistry {
    function initialize(RoleGrant[] calldata grants) external;
}

interface IPermissionedResolver is IExtendedResolver {
    function initialize(RoleGrant[] calldata grants, bytes[] calldata calls) external;
    function setText(bytes calldata name, string calldata key, string calldata value) external;
    function setAddress(bytes calldata name, uint256 coinType, bytes calldata addr) external;
    function setData(bytes calldata name, string calldata key, bytes calldata value) external;
    function linkToRecord(bytes calldata name, uint256 recordId) external;
    function grantSetterRoles(bytes calldata setterCalldata, address account) external returns (bool);
    function grantRootRoles(uint256 roleBitmap, address account) external returns (bool);
    function revokeRoles(uint256 resource, uint256 roleBitmap, address account) external returns (bool);
}

interface IVerifiableFactory {
    function deployProxy(address implementation, uint256 salt, bytes calldata data) external returns (address);
}
