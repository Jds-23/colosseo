// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {
    IUserRegistry,
    IPermissionedResolver,
    IVerifiableFactory,
    RoleGrant,
    EACRoles
} from "./interfaces/IENSv2.sol";
import {DnsName} from "./libraries/DnsName.sol";

contract LpNamer {
    error AlreadyClaimed();
    error LabelTaken();

    event Claimed(address indexed lp, string label, address resolver);

    bytes internal constant DEFAULT = hex"00";
    string public constant APPETITE = "colosseo.appetite";

    IVerifiableFactory public immutable factory;
    address public immutable resolverImpl;
    uint64 public immutable expiry;
    IUserRegistry public immutable registry;
    bytes public parentName;

    mapping(address => address) public resolverOf;
    mapping(address => bytes) public nameOf;
    mapping(bytes32 => bool) public labelTaken;

    constructor(
        IVerifiableFactory _factory,
        address registryImpl,
        address _resolverImpl,
        uint64 _expiry,
        bytes memory _parentName
    ) {
        factory = _factory;
        resolverImpl = _resolverImpl;
        expiry = _expiry;
        parentName = _parentName;
        registry = IUserRegistry(
            _factory.deployProxy(
                registryImpl, uint256(keccak256(_parentName)), abi.encodeCall(IUserRegistry.initialize, (_grants()))
            )
        );
    }

    function claim(string calldata label) external returns (address r) {
        if (resolverOf[msg.sender] != address(0)) revert AlreadyClaimed();
        bytes32 lh = keccak256(bytes(label));
        DnsName.check(label);
        if (labelTaken[lh]) revert LabelTaken();
        labelTaken[lh] = true;
        bytes memory name = DnsName.prepend(label, parentName);
        r = factory.deployProxy(
            resolverImpl,
            uint256(uint160(msg.sender)),
            abi.encodeCall(IPermissionedResolver.initialize, (_grants(), _seed(name, msg.sender)))
        );
        registry.register(label, msg.sender, address(0), r, 0, expiry);
        IPermissionedResolver(r).grantSetterRoles(
            abi.encodeCall(IPermissionedResolver.setData, ("", APPETITE, "")), msg.sender
        );
        resolverOf[msg.sender] = r;
        nameOf[msg.sender] = name;
        emit Claimed(msg.sender, label, r);
    }

    function _grants() internal view returns (RoleGrant[] memory g) {
        g = new RoleGrant[](1);
        g[0] = RoleGrant(address(this), EACRoles.ALL);
    }

    function _seed(bytes memory name, address lp) internal pure returns (bytes[] memory calls) {
        calls = new bytes[](2);
        calls[0] = abi.encodeCall(IPermissionedResolver.setAddress, (DEFAULT, 60, abi.encodePacked(lp)));
        calls[1] = abi.encodeCall(IPermissionedResolver.linkToRecord, (name, 1));
    }
}
