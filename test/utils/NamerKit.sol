// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ArenaNamer} from "../../src/ArenaNamer.sol";
import {RoleGrant, EACRoles, IUserRegistry, IVerifiableFactory} from "../../src/interfaces/IENSv2.sol";
import {IIdentityRegistry} from "../../src/interfaces/IERC8004.sol";
import {IExtendedResolver} from "../../src/interfaces/IExtendedResolver.sol";
import {DnsName} from "../../src/libraries/DnsName.sol";
import {MockPermissionedResolver} from "./MockPermissionedResolver.sol";
import {MockRegistry} from "./MockRegistry.sol";
import {MockVerifiableFactory} from "./MockVerifiableFactory.sol";

abstract contract NamerKit is Test {
    MockRegistry ensRegistry;
    MockPermissionedResolver vacant;
    bytes parentName;

    function _deployNamer(address deployer, IIdentityRegistry id) internal returns (ArenaNamer n) {
        MockVerifiableFactory f = new MockVerifiableFactory();
        address resolverImpl = address(new MockPermissionedResolver());
        vacant = new MockPermissionedResolver();
        n = ArenaNamer(LibClone.clone(address(new ArenaNamer())));
        RoleGrant[] memory g = new RoleGrant[](1);
        g[0] = RoleGrant(address(n), EACRoles.ALL);
        ensRegistry =
            MockRegistry(f.deployProxy(address(new MockRegistry()), 1, abi.encodeCall(MockRegistry.initialize, (g))));
        parentName = DnsName.prepend("eth-usdc", DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00")));
        address arena = vm.computeCreateAddress(deployer, vm.getNonce(deployer));
        vm.prank(address(0xDE9));
        n.initialize(
            arena,
            IUserRegistry(address(ensRegistry)),
            IVerifiableFactory(address(f)),
            resolverImpl,
            address(vacant),
            id,
            parentName,
            uint64(block.timestamp + 365 days)
        );
    }

    function _ensName(string memory label) internal view returns (bytes memory) {
        return DnsName.prepend(label, parentName);
    }

    function _ensText(address r, string memory label, string memory key) internal view returns (string memory) {
        return abi.decode(
            IExtendedResolver(r)
                .resolve(_ensName(label), abi.encodeWithSignature("text(bytes32,string)", bytes32(0), key)),
            (string)
        );
    }
}
