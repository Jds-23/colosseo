// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {stdJson} from "forge-std/StdJson.sol";

import {LpNamer} from "../../src/LpNamer.sol";
import {IPermissionedResolver, IVerifiableFactory, RegistryRoles} from "../../src/interfaces/IENSv2.sol";
import {DnsName} from "../../src/libraries/DnsName.sol";
import {ForkBase} from "./ForkBase.sol";

contract ForkLpNamerTest is ForkBase {
    using stdJson for string;

    string constant APPETITE = "colosseo.appetite";

    LpNamer lp;
    address alice;
    address bob;

    function setUp() public override {
        super.setUp();
        alice = makeAddr("colosseo-lp-alice");
        bob = makeAddr("colosseo-lp-bob");
        string memory j = vm.readFile(string.concat(vm.projectRoot(), "/deployments/sepolia.json"));
        lp = new LpNamer(
            IVerifiableFactory(j.readAddress(".ens.verifiableFactory")),
            j.readAddress(".ens.userRegistryImpl"),
            j.readAddress(".ens.permissionedResolverImpl"),
            parentExpiry,
            DnsName.prepend("lp", colosseoName)
        );
        vm.startPrank(parentOwner);
        parent.grantRootRoles(RegistryRoles.REGISTRAR, parentOwner);
        parent.register("lp", parentOwner, address(lp.registry()), address(0), 0, parentExpiry);
        vm.stopPrank();
    }

    function test_fork_claim_setAppetite_resolves() public {
        vm.prank(alice);
        address r = lp.claim("alice");
        bytes memory name = lp.nameOf(alice);
        assertEq(name, DnsName.prepend("alice", DnsName.prepend("lp", colosseoName)));
        assertEq(_urResolver(name), r);
        assertEq(_urAddr(name), alice);
        vm.prank(alice);
        IPermissionedResolver(r).setData(name, APPETITE, hex"c0ffee");
        assertEq(_urData(name, APPETITE), hex"c0ffee");
    }

    function test_fork_otherLp_cannotSetAppetite() public {
        vm.prank(alice);
        address r = lp.claim("alice");
        vm.prank(bob);
        lp.claim("bob");
        bytes memory name = lp.nameOf(alice);
        vm.expectRevert();
        vm.prank(bob);
        IPermissionedResolver(r).setData(name, APPETITE, hex"01");
    }
}
