// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {RoleGrant, RegistryRoles, ResolverRoles, EACRoles} from "../src/interfaces/IENSv2.sol";
import {DnsName} from "../src/libraries/DnsName.sol";
import {MockPermissionedResolver} from "./utils/MockPermissionedResolver.sol";
import {MockRegistry} from "./utils/MockRegistry.sol";
import {MockVerifiableFactory} from "./utils/MockVerifiableFactory.sol";
import {MockIdentity, MockReputation} from "./utils/MockERC8004.sol";

contract MockENSTest is Test {
    uint256 constant ALL = EACRoles.ALL;
    address constant NAMER = address(0xA11CE);
    address constant AGENT = address(0xB0B);

    MockVerifiableFactory factory = new MockVerifiableFactory();
    address resolverImpl = address(new MockPermissionedResolver());
    address registryImpl = address(new MockRegistry());
    MockPermissionedResolver res;
    MockRegistry reg;
    bytes kestrel;
    bytes crown;

    function setUp() public {
        bytes memory arena = DnsName.prepend("eth-usdc", DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00")));
        kestrel = DnsName.prepend("kestrel", arena);
        crown = DnsName.prepend("crown", arena);
        RoleGrant[] memory g = new RoleGrant[](1);
        g[0] = RoleGrant(NAMER, ALL);
        vm.startPrank(NAMER);
        reg = MockRegistry(factory.deployProxy(registryImpl, 1, abi.encodeCall(MockRegistry.initialize, (g))));
        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeCall(MockPermissionedResolver.setText, (hex"00", "colosseo.status", "seated"));
        calls[1] = abi.encodeCall(MockPermissionedResolver.linkToRecord, (kestrel, 1));
        calls[2] = abi.encodeCall(MockPermissionedResolver.linkToRecord, (crown, 1));
        res = MockPermissionedResolver(
            factory.deployProxy(resolverImpl, 7, abi.encodeCall(MockPermissionedResolver.initialize, (g, calls)))
        );
        res.grantSetterRoles(abi.encodeCall(MockPermissionedResolver.setText, ("", "agent-context", "")), AGENT);
        vm.stopPrank();
    }

    function _text(bytes memory name, string memory key) internal view returns (string memory) {
        return abi.decode(
            res.resolve(name, abi.encodeWithSignature("text(bytes32,string)", DnsName.namehash(name), key)), (string)
        );
    }

    function test_factory_saltPerSender_reuseReverts() public {
        vm.prank(NAMER);
        vm.expectRevert();
        factory.deployProxy(resolverImpl, 7, "");
        vm.prank(AGENT);
        factory.deployProxy(
            resolverImpl, 7, abi.encodeCall(MockPermissionedResolver.initialize, (new RoleGrant[](0), new bytes[](0)))
        );
    }

    function test_initialize_seedsDefaultRecord_andLinks() public view {
        assertEq(_text(kestrel, "colosseo.status"), "seated");
        assertEq(_text(crown, "colosseo.status"), "seated");
        assertEq(res.recordCount(), 1);
    }

    function test_agent_writesOwnKey_sharedByLinkedNames() public {
        vm.prank(AGENT);
        res.setText(kestrel, "agent-context", "hawk");
        assertEq(_text(crown, "agent-context"), "hawk");
        assertEq(res.recordCount(), 1);
    }

    function test_agent_cannotForgeArenaKey() public {
        uint256 resource = uint256(keccak256("colosseo.score"));
        vm.prank(AGENT);
        vm.expectRevert(
            abi.encodeWithSelector(
                MockPermissionedResolver.EACUnauthorizedAccountRoles.selector, resource, ResolverRoles.SET_TEXT, AGENT
            )
        );
        res.setText(kestrel, "colosseo.score", "9999");
    }

    function test_agentGrant_spansAllNames_splitsUnlinkedRecord() public {
        bytes memory other = DnsName.prepend("other", hex"00");
        vm.prank(AGENT);
        res.setText(other, "agent-context", "x");
        assertEq(res.recordCount(), 2);
        assertEq(_text(other, "colosseo.status"), "");
    }

    function test_revoke_stopsAgent() public {
        vm.prank(NAMER);
        res.revokeRoles(uint256(keccak256("agent-context")), ResolverRoles.SET_TEXT, AGENT);
        vm.prank(AGENT);
        vm.expectPartialRevert(MockPermissionedResolver.EACUnauthorizedAccountRoles.selector);
        res.setText(kestrel, "agent-context", "x");
    }

    function test_registry_rootRepointsLockedName() public {
        vm.startPrank(NAMER);
        uint256 id = reg.register("kestrel", AGENT, address(0), address(res), 0, uint64(block.timestamp + 365 days));
        reg.register("crown", AGENT, address(0), address(0), 0, uint64(block.timestamp + 365 days));
        reg.setResolver(uint256(keccak256("crown")), address(res));
        vm.stopPrank();
        assertEq(reg.getResolver("crown"), address(res));
        vm.prank(AGENT);
        vm.expectPartialRevert(MockRegistry.EACUnauthorizedAccountRoles.selector);
        reg.setResolver(id, address(0xdead));
        assertEq(reg.findOwner("kestrel"), AGENT);
    }

    function test_registry_contractOwnerMustAcceptToken() public {
        uint64 exp = uint64(block.timestamp + 365 days);
        vm.startPrank(NAMER);
        vm.expectRevert(abi.encodeWithSelector(MockRegistry.ERC1155InvalidReceiver.selector, address(res)));
        reg.register("kestrel", address(res), address(0), address(0), 0, exp);
        reg.register("kestrel", address(this), address(0), address(0), 0, exp);
        vm.stopPrank();
        assertEq(reg.findOwner("kestrel"), address(this));
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC1155Received.selector;
    }

    function test_invalidRoleBitmap_reverts() public {
        RoleGrant[] memory g = new RoleGrant[](1);
        g[0] = RoleGrant(NAMER, type(uint256).max);
        vm.expectRevert(
            abi.encodeWithSelector(MockPermissionedResolver.EACInvalidRoleBitmap.selector, type(uint256).max)
        );
        factory.deployProxy(resolverImpl, 9, abi.encodeCall(MockPermissionedResolver.initialize, (g, new bytes[](0))));
    }

    function test_registry_broken_reverts() public {
        reg.setBroken(true);
        vm.prank(NAMER);
        vm.expectRevert(MockRegistry.Broken.selector);
        reg.register("kestrel", AGENT, address(0), address(res), 0, uint64(block.timestamp + 1));
    }

    function test_reputation_selfFeedbackBanned_summaryCounts() public {
        MockIdentity id = new MockIdentity();
        MockReputation rep = new MockReputation(id);
        id.set(0, AGENT, AGENT);
        vm.prank(AGENT);
        vm.expectRevert(MockReputation.SelfFeedback.selector);
        rep.giveFeedback(0, 1, 0, "crowned", "", "", "", 0);
        vm.prank(NAMER);
        rep.giveFeedback(0, 1, 0, "crowned", "", "", "", 0);
        address[] memory c = new address[](1);
        c[0] = NAMER;
        (uint64 n, int128 v,) = rep.getSummary(0, c, "crowned", "");
        assertEq(n, 1);
        assertEq(v, 1);
        vm.expectRevert(abi.encodeWithSelector(MockIdentity.ERC721NonexistentToken.selector, 1));
        rep.giveFeedback(1, 1, 0, "crowned", "", "", "", 0);
    }
}
