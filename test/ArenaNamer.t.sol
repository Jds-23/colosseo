// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ArenaNamer} from "../src/ArenaNamer.sol";
import {RoleGrant, ResolverRoles, IUserRegistry, IVerifiableFactory, EACRoles} from "../src/interfaces/IENSv2.sol";
import {IIdentityRegistry} from "../src/interfaces/IERC8004.sol";
import {IExtendedResolver} from "../src/interfaces/IExtendedResolver.sol";
import {IDataResolver} from "../src/interfaces/IDataResolver.sol";
import {DnsName} from "../src/libraries/DnsName.sol";
import {Mandate} from "../src/libraries/MandateLib.sol";
import {MockPermissionedResolver} from "./utils/MockPermissionedResolver.sol";
import {MockRegistry} from "./utils/MockRegistry.sol";
import {MockVerifiableFactory} from "./utils/MockVerifiableFactory.sol";
import {MockIdentity} from "./utils/MockERC8004.sol";

contract ArenaNamerTest is Test {
    uint256 constant ALL = EACRoles.ALL;
    address constant ARENA = address(0xA7E4A);
    address constant OWNER = address(0x0E);
    address constant WALLET = address(0xB0B);
    address constant SEAT = address(0x5EA7);
    address constant ID8004 = 0x8004A818BFB912233c491871b3d84c89A494BD9e;
    uint256 constant K = 7;
    uint256 constant H = 8;

    MockVerifiableFactory factory = new MockVerifiableFactory();
    address resolverImpl = address(new MockPermissionedResolver());
    address registryImpl = address(new MockRegistry());
    address namerImpl = address(new ArenaNamer());
    MockPermissionedResolver vacant = new MockPermissionedResolver();
    MockIdentity identity = new MockIdentity();
    uint64 expiry;
    bytes parent;
    bytes crown;
    bytes kestrel;
    ArenaNamer namer;
    MockRegistry reg;

    function setUp() public {
        expiry = uint64(block.timestamp + 365 days);
        parent = DnsName.prepend("eth-usdc", DnsName.prepend("colosseo", DnsName.prepend("eth", hex"00")));
        crown = DnsName.prepend("crown", parent);
        kestrel = DnsName.prepend("kestrel", parent);
        identity.set(K, OWNER, WALLET);
        identity.set(H, OWNER, address(0xBEEF));
        identity.set(0, OWNER, WALLET);
        (namer, reg) = _deploy(IIdentityRegistry(address(identity)), 1);
    }

    function _deploy(IIdentityRegistry id, uint256 salt) internal returns (ArenaNamer n, MockRegistry r) {
        n = ArenaNamer(LibClone.clone(namerImpl));
        RoleGrant[] memory g = new RoleGrant[](1);
        g[0] = RoleGrant(address(n), ALL);
        r = MockRegistry(factory.deployProxy(registryImpl, salt, abi.encodeCall(MockRegistry.initialize, (g))));
        n.initialize(
            ARENA,
            IUserRegistry(address(r)),
            IVerifiableFactory(address(factory)),
            resolverImpl,
            address(vacant),
            id,
            parent,
            expiry
        );
    }

    function _enter(uint256 id, string memory label, address wallet, address seat) internal {
        vm.prank(ARENA);
        namer.enter(id, label, wallet, seat);
    }

    function _res(uint256 id) internal view returns (MockPermissionedResolver) {
        return MockPermissionedResolver(namer.resolverOf(id));
    }

    function _text(address r, bytes memory name, string memory key) internal view returns (string memory) {
        return abi.decode(
            IExtendedResolver(r).resolve(name, abi.encodeWithSignature("text(bytes32,string)", bytes32(0), key)),
            (string)
        );
    }

    function _addr(address r, bytes memory name) internal view returns (address) {
        return
            abi.decode(
                IExtendedResolver(r).resolve(name, abi.encodeWithSignature("addr(bytes32)", bytes32(0))), (address)
            );
    }

    function _ensip25(uint256 id) internal view returns (string memory) {
        return string.concat(namer.keyPrefix(), vm.toString(id), "]");
    }

    function test_initialize_registersVacantCrown_onceOnly() public {
        assertEq(reg.getResolver("crown"), address(vacant));
        assertEq(reg.findOwner("crown"), address(namer));
        assertEq(namer.crownResolver(), address(vacant));
        vm.expectRevert(ArenaNamer.AlreadyInitialized.selector);
        namer.initialize(
            ARENA,
            IUserRegistry(address(reg)),
            IVerifiableFactory(address(factory)),
            resolverImpl,
            address(vacant),
            identity,
            parent,
            expiry
        );
        vm.expectRevert(ArenaNamer.AlreadyInitialized.selector);
        ArenaNamer(namerImpl)
            .initialize(
                ARENA,
                IUserRegistry(address(reg)),
                IVerifiableFactory(address(factory)),
                resolverImpl,
                address(vacant),
                identity,
                parent,
                expiry
            );
    }

    function test_enter_writesRecords() public {
        _enter(K, "kestrel", WALLET, SEAT);
        address r = namer.resolverOf(K);
        assertEq(reg.getResolver("kestrel"), r);
        assertEq(reg.findOwner("kestrel"), OWNER);
        assertEq(_text(r, kestrel, "colosseo.status"), "seated");
        assertEq(_text(r, kestrel, "colosseo.seat"), vm.toLowercase(vm.toString(SEAT)));
        assertEq(_text(r, kestrel, "colosseo.arena"), vm.toLowercase(vm.toString(ARENA)));
        assertEq(_text(r, kestrel, _ensip25(K)), "1");
        assertEq(_addr(r, kestrel), WALLET);
        assertEq(MockPermissionedResolver(r).recordCount(), 1);
        assertEq(namer.walletOf(K), WALLET);
    }

    function test_enter_gas() public {
        vm.prank(ARENA);
        uint256 g = gasleft();
        namer.enter(K, "kestrel", WALLET, SEAT);
        emit log_named_uint("first enter gas", g - gasleft());
    }

    function test_views() public {
        _enter(K, "kestrel", WALLET, SEAT);
        assertEq(namer.nameOf(K), DnsName.prepend("kestrel", parent));
        assertEq(namer.nodeOf(K), DnsName.namehash(namer.nameOf(K)));
        assertEq(namer.nodeOf(K), vm.ensNamehash("kestrel.eth-usdc.colosseo.eth"));
        assertEq(namer.ownerOf(K), OWNER);
        assertEq(namer.resolverOf(H), address(0));
    }

    function test_wallet_writesOwnKeys_notArenaKeys() public {
        _enter(K, "kestrel", WALLET, SEAT);
        MockPermissionedResolver r = _res(K);
        vm.startPrank(WALLET);
        r.setText(kestrel, "agent-context", "hawk");
        r.setText(kestrel, "agent-endpoint[mcp]", "https://k");
        r.setText(kestrel, "avatar", "a");
        r.setText(kestrel, "description", "d");
        r.setData(kestrel, "colosseo.mandate", hex"01");
        assertEq(_text(address(r), kestrel, "agent-context"), "hawk");
        assertEq(r.recordCount(), 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                MockPermissionedResolver.EACUnauthorizedAccountRoles.selector,
                uint256(keccak256("colosseo.score")),
                ResolverRoles.SET_TEXT,
                WALLET
            )
        );
        r.setText(kestrel, "colosseo.score", "9999");
        vm.stopPrank();
    }

    function test_mandate_readPath() public {
        _enter(K, "kestrel", WALLET, SEAT);
        bytes memory m = abi.encode(Mandate(400, 4000, 600, 3, 60, 3600));
        MockPermissionedResolver res = _res(K);
        vm.prank(WALLET);
        res.setData(kestrel, "colosseo.mandate", m);
        bytes memory got = abi.decode(
            IExtendedResolver(namer.resolverOf(K))
                .resolve(namer.nameOf(K), abi.encodeCall(IDataResolver.data, (namer.nodeOf(K), "colosseo.mandate"))),
            (bytes)
        );
        assertEq(got, m);
    }

    function test_crown_abdicate() public {
        _enter(K, "kestrel", WALLET, SEAT);
        MockPermissionedResolver res = _res(K);
        vm.prank(WALLET);
        res.setText(kestrel, "agent-context", "hawk");
        vm.prank(ARENA);
        namer.crowned(K);
        address r = reg.getResolver("crown");
        assertEq(r, namer.resolverOf(K));
        assertEq(_text(r, crown, "agent-context"), "hawk");
        assertEq(_text(r, crown, "colosseo.status"), "crowned");
        vm.prank(ARENA);
        namer.abdicated(K);
        assertEq(reg.getResolver("crown"), address(vacant));
        assertEq(_text(namer.resolverOf(K), kestrel, "colosseo.status"), "seated");
    }

    function test_crown_passes_prevHolderSeated() public {
        _enter(K, "kestrel", WALLET, SEAT);
        _enter(H, "heron", address(0xBEEF), address(0x5EA8));
        vm.startPrank(ARENA);
        namer.crowned(K);
        namer.crowned(H);
        vm.stopPrank();
        assertEq(reg.getResolver("crown"), namer.resolverOf(H));
        assertEq(_text(namer.resolverOf(K), kestrel, "colosseo.status"), "seated");
        assertEq(_text(namer.resolverOf(H), crown, "colosseo.status"), "crowned");
    }

    function test_left_byCrownHolder_vacatesCrown_keepsRoles() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.startPrank(ARENA);
        namer.crowned(K);
        namer.left(K, "evicted");
        vm.stopPrank();
        assertEq(reg.getResolver("crown"), address(vacant));
        assertEq(namer.crownResolver(), address(vacant));
        assertEq(_text(namer.resolverOf(K), kestrel, "colosseo.status"), "evicted");
        MockPermissionedResolver res = _res(K);
        vm.prank(WALLET);
        res.setText(kestrel, "agent-context", "still here");
    }

    function test_left_nonHolder_keepsCrown() public {
        _enter(K, "kestrel", WALLET, SEAT);
        _enter(H, "heron", address(0xBEEF), address(0x5EA8));
        vm.startPrank(ARENA);
        namer.crowned(K);
        namer.left(H, "closed");
        vm.stopPrank();
        assertEq(reg.getResolver("crown"), namer.resolverOf(K));
        assertEq(_text(namer.resolverOf(H), DnsName.prepend("heron", parent), "colosseo.status"), "closed");
    }

    function test_snapshot() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.roll(1234);
        vm.prank(ARENA);
        namer.snapshot(K, 512, 3, 1840);
        address r = namer.resolverOf(K);
        assertEq(_text(r, kestrel, "colosseo.score"), "512");
        assertEq(_text(r, kestrel, "colosseo.reigns"), "3");
        assertEq(_text(r, kestrel, "colosseo.reignBlocks"), "1840");
        assertEq(_text(r, kestrel, "colosseo.scoredAt"), "1234");
    }

    function test_reenter_keepsName_updatesSeat() public {
        _enter(K, "kestrel", WALLET, SEAT);
        address r = namer.resolverOf(K);
        vm.prank(ARENA);
        namer.left(K, "evicted");
        _enter(K, "kestrel", WALLET, address(0x5EA9));
        assertEq(namer.resolverOf(K), r);
        assertEq(namer.nameOf(K), kestrel);
        assertEq(_text(r, kestrel, "colosseo.status"), "seated");
        assertEq(_text(r, kestrel, "colosseo.seat"), vm.toLowercase(vm.toString(address(0x5EA9))));
    }

    function test_reenter_otherLabel_reverts() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.prank(ARENA);
        vm.expectRevert(ArenaNamer.LabelMismatch.selector);
        namer.enter(K, "falcon", WALLET, SEAT);
    }

    function test_reenter_newWallet_movesGrants() public {
        _enter(K, "kestrel", WALLET, SEAT);
        address w2 = address(0xCAFE);
        _enter(K, "kestrel", w2, SEAT);
        MockPermissionedResolver r = _res(K);
        assertEq(_addr(address(r), kestrel), w2);
        assertEq(namer.walletOf(K), w2);
        vm.startPrank(w2);
        r.setText(kestrel, "agent-context", "new");
        r.setData(kestrel, "colosseo.mandate", hex"02");
        vm.stopPrank();
        vm.startPrank(WALLET);
        vm.expectPartialRevert(MockPermissionedResolver.EACUnauthorizedAccountRoles.selector);
        r.setText(kestrel, "agent-context", "old");
        vm.expectPartialRevert(MockPermissionedResolver.EACUnauthorizedAccountRoles.selector);
        r.setData(kestrel, "colosseo.mandate", hex"01");
        vm.stopPrank();
    }

    function test_label_validation() public {
        string[6] memory bad = ["Kestrel", "kes.trel", "", "crown", "kes_trel", string(new bytes(64))];
        bytes memory long = bytes(bad[5]);
        for (uint256 i; i < 64; ++i) {
            long[i] = "a";
        }
        for (uint256 i; i < bad.length; ++i) {
            vm.prank(ARENA);
            vm.expectRevert(ArenaNamer.BadLabel.selector);
            namer.enter(K, bad[i], WALLET, SEAT);
        }
        _enter(K, "a-0", WALLET, SEAT);
        assertEq(namer.nameOf(K), DnsName.prepend("a-0", parent));
    }

    function test_label_63chars_ok() public {
        bytes memory l = new bytes(63);
        for (uint256 i; i < 63; ++i) {
            l[i] = "z";
        }
        _enter(K, string(l), WALLET, SEAT);
        assertEq(namer.nameOf(K), DnsName.prepend(string(l), parent));
    }

    function test_label_duplicate_reverts() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.prank(ARENA);
        vm.expectRevert(ArenaNamer.LabelTaken.selector);
        namer.enter(H, "kestrel", WALLET, SEAT);
    }

    function test_onlyArena() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.expectRevert(ArenaNamer.NotArena.selector);
        namer.enter(H, "heron", WALLET, SEAT);
        vm.expectRevert(ArenaNamer.NotArena.selector);
        namer.crowned(K);
        vm.expectRevert(ArenaNamer.NotArena.selector);
        namer.abdicated(K);
        vm.expectRevert(ArenaNamer.NotArena.selector);
        namer.left(K, "evicted");
        vm.expectRevert(ArenaNamer.NotArena.selector);
        namer.snapshot(K, 1, 1, 1);
    }

    function test_notEntered_reverts() public {
        vm.startPrank(ARENA);
        vm.expectRevert(ArenaNamer.NotEntered.selector);
        namer.crowned(K);
        vm.expectRevert(ArenaNamer.NotEntered.selector);
        namer.snapshot(K, 1, 1, 1);
        vm.stopPrank();
    }

    function test_agentZero() public {
        _enter(0, "zero", WALLET, SEAT);
        bytes memory name = DnsName.prepend("zero", parent);
        address r = namer.resolverOf(0);
        assertTrue(r != address(0));
        assertEq(_text(r, name, _ensip25(0)), "1");
        vm.prank(ARENA);
        namer.crowned(0);
        assertEq(reg.getResolver("crown"), r);
        _enter(0, "zero", WALLET, address(0x5EA9));
        assertEq(namer.resolverOf(0), r);
    }

    function test_ensip25_sepoliaKey() public {
        vm.chainId(11155111);
        vm.etch(ID8004, address(identity).code);
        MockIdentity(ID8004).set(11640, OWNER, WALLET);
        (namer, reg) = _deploy(IIdentityRegistry(ID8004), 2);
        string memory key = "agent-registration[0x0001000003aa36a7148004a818bfb912233c491871b3d84c89a494bd9e][11640]";
        assertEq(_ensip25(11640), key);
        _enter(11640, "kestrel", WALLET, SEAT);
        assertEq(_text(namer.resolverOf(11640), kestrel, key), "1");
    }
}
