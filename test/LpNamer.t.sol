// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {LpNamer} from "../src/LpNamer.sol";
import {IVerifiableFactory, ResolverRoles} from "../src/interfaces/IENSv2.sol";
import {IExtendedResolver} from "../src/interfaces/IExtendedResolver.sol";
import {DnsName} from "../src/libraries/DnsName.sol";
import {MockPermissionedResolver} from "./utils/MockPermissionedResolver.sol";
import {MockRegistry} from "./utils/MockRegistry.sol";
import {MockVerifiableFactory} from "./utils/MockVerifiableFactory.sol";

contract LpNamerTest is Test {
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    string constant APPETITE = "colosseo.appetite";

    LpNamer namer;
    MockRegistry reg;
    bytes parent;

    function setUp() public {
        parent = DnsName.prepend("lp", DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00")));
        namer = new LpNamer(
            IVerifiableFactory(address(new MockVerifiableFactory())),
            address(new MockRegistry()),
            address(new MockPermissionedResolver()),
            uint64(block.timestamp + 365 days),
            parent
        );
        reg = MockRegistry(address(namer.registry()));
    }

    function _claim(address who, string memory label) internal returns (MockPermissionedResolver) {
        vm.prank(who);
        return MockPermissionedResolver(namer.claim(label));
    }

    function _resolve(address r, bytes memory name, bytes memory call) internal view returns (bytes memory) {
        return IExtendedResolver(r).resolve(name, call);
    }

    function test_claim_registersNameOwnedByLp() public {
        MockPermissionedResolver r = _claim(ALICE, "alice");
        bytes memory name = DnsName.prepend("alice", parent);
        assertEq(reg.findOwner("alice"), ALICE);
        assertEq(reg.getResolver("alice"), address(r));
        assertEq(namer.resolverOf(ALICE), address(r));
        assertEq(namer.nameOf(ALICE), name);
        assertEq(abi.decode(_resolve(address(r), name, abi.encodeWithSignature("addr(bytes32)", bytes32(0))), (address)), ALICE);
    }

    function test_lp_setsOwnAppetite() public {
        MockPermissionedResolver r = _claim(ALICE, "alice");
        bytes memory name = DnsName.prepend("alice", parent);
        vm.prank(ALICE);
        r.setData(name, APPETITE, hex"beef");
        bytes memory got = abi.decode(
            _resolve(address(r), name, abi.encodeWithSignature("data(bytes32,string)", bytes32(0), APPETITE)), (bytes)
        );
        assertEq(got, hex"beef");
    }

    function test_lp_cannotSetOtherKeysOrOtherLp() public {
        MockPermissionedResolver a = _claim(ALICE, "alice");
        _claim(BOB, "bob");
        bytes memory name = DnsName.prepend("alice", parent);
        uint256 res = uint256(keccak256(bytes(APPETITE)));
        vm.expectRevert(
            abi.encodeWithSelector(MockPermissionedResolver.EACUnauthorizedAccountRoles.selector, res, ResolverRoles.SET_DATA, BOB)
        );
        vm.prank(BOB);
        a.setData(name, APPETITE, hex"01");
        res = uint256(keccak256(abi.encodePacked(uint256(60))));
        vm.expectRevert(
            abi.encodeWithSelector(MockPermissionedResolver.EACUnauthorizedAccountRoles.selector, res, ResolverRoles.SET_ADDRESS, ALICE)
        );
        vm.prank(ALICE);
        a.setAddress(name, 60, abi.encodePacked(BOB));
    }

    function test_claim_revertsTwicePerLp() public {
        _claim(ALICE, "alice");
        vm.expectRevert(LpNamer.AlreadyClaimed.selector);
        vm.prank(ALICE);
        namer.claim("alice2");
    }

    function test_claim_revertsTakenLabel() public {
        _claim(ALICE, "alice");
        vm.expectRevert(LpNamer.LabelTaken.selector);
        vm.prank(BOB);
        namer.claim("alice");
    }

    function test_claim_revertsBadLabel() public {
        vm.expectRevert();
        vm.prank(ALICE);
        namer.claim("Alice.eth");
    }
}
