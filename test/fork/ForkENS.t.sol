// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {LibString} from "solady/utils/LibString.sol";

import {Seat} from "../../src/Seat.sol";
import {CrownVault} from "../../src/CrownVault.sol";
import {Arena} from "../../src/Arena.sol";
import {Scorer} from "../../src/Scorer.sol";
import {ArenaNamer} from "../../src/ArenaNamer.sol";
import {IPermissionedResolver, ResolverRoles} from "../../src/interfaces/IENSv2.sol";
import {MandateLib, Mandate} from "../../src/libraries/MandateLib.sol";
import {DnsName} from "../../src/libraries/DnsName.sol";
import {MockPermissionedResolver} from "../utils/MockPermissionedResolver.sol";
import {ForkBase, IForkRegistry, IForkResolver} from "./ForkBase.sol";

contract ForkENSTest is ForkBase {
    string constant LABEL = "eth-usdc";
    string constant MANDATE = "colosseo.mandate";
    uint256 constant BLOCK_GAS = 30_000_000;
    int256 constant AMT = 6e19;

    Arena arena;
    CrownVault vault;
    Scorer scorer;
    ArenaNamer namer;
    IForkRegistry reg;
    SwapParams none;
    address kestrel;
    address heron;
    uint256 kId;
    uint256 hId;

    function setUp() public override {
        super.setUp();
        kestrel = makeAddr("kestrel");
        heron = makeAddr("heron");
        vm.prank(kestrel);
        kId = agents.register("data:,kestrel");
        vm.prank(heron);
        hId = agents.register("data:,heron");
        uint256 g = gasleft();
        (arena, vault, scorer) = _create(LABEL);
        _gas("createArena", g);
        namer = factory.namerOf(address(arena));
        reg = IForkRegistry(address(namer.registry()));
    }

    function test_fork_createArena_resolvesVacant() public view {
        bytes memory n = DnsName.prepend(LABEL, colosseoName);
        assertEq(parent.findOwner(LABEL), address(arena));
        assertEq(parent.getSubregistry(LABEL), address(reg));
        assertEq(parent.findExpiry(LABEL), parentExpiry);
        assertEq(_urResolver(n), namer.vacantResolver());
        assertEq(_urAddr(n), address(vault));
        assertEq(_urText(n, "colosseo.status"), "");
        assertEq(_urText(n, "colosseo.arena"), LibString.toHexString(address(arena)));

        bytes memory c = _name("crown", LABEL);
        assertEq(reg.findOwner("crown"), address(namer));
        assertEq(_urResolver(c), namer.vacantResolver());
        assertEq(_urText(c, "colosseo.status"), "");
        assertEq(_urAddr(c), address(vault));
    }

    function test_fork_agentEnters_roleSplit() public {
        Seat k = _enter(kestrel, kId, "kestrel", -1000, 1000);
        bytes memory n = _name("kestrel", LABEL);
        address r = namer.resolverOf(kId);
        assertEq(reg.findOwner("kestrel"), kestrel);
        assertEq(_urResolver(n), r);
        assertEq(_urText(n, "colosseo.status"), "seated");
        assertEq(_urText(n, "colosseo.seat"), LibString.toHexString(address(k)));
        assertEq(_urAddr(n), kestrel);
        assertEq(_urText(n, string.concat(namer.keyPrefix(), LibString.toString(kId), "]")), "1");

        vm.startPrank(kestrel);
        IPermissionedResolver(r).setText(n, "agent-context", "hawk");
        IPermissionedResolver(r).setData(n, MANDATE, abi.encode(Mandate(400, 4000, 1500, 0, 0, 0)));
        uint256 res = uint256(keccak256("colosseo.score"));
        vm.expectRevert(
            abi.encodeWithSelector(
                MockPermissionedResolver.EACUnauthorizedAccountRoles.selector, res, ResolverRoles.SET_TEXT, kestrel
            )
        );
        IPermissionedResolver(r).setText(n, "colosseo.score", "9999");
        vm.stopPrank();
        assertEq(_urText(n, "agent-context"), "hawk");
        assertEq(_urData(n, MANDATE), abi.encode(Mandate(400, 4000, 1500, 0, 0, 0)));
    }

    function test_fork_mandate_readThroughRealResolver() public {
        Seat k = _enter(kestrel, kId, "kestrel", -1000, 1000);
        Mandate memory m = Mandate(400, 4000, 1500, 0, 0, 0);
        IPermissionedResolver r = IPermissionedResolver(namer.resolverOf(kId));
        vm.prank(kestrel);
        r.setData(_name("kestrel", LABEL), MANDATE, abi.encode(m));
        arena.adoptMandate(kId);
        (bytes32 h,) = arena.mandateOf(kId);
        assertEq(h, keccak256(abi.encode(m)));

        _windows(3);
        vm.prank(kestrel);
        vm.expectRevert(MandateLib.WidthTooLarge.selector);
        arena.rebalanceSeat(address(k), -3000, 3000, none, none);
        vm.prank(kestrel);
        arena.rebalanceSeat(address(k), -800, 1200, none, none);
        assertEq(k.tickLower(), -800);
    }

    function test_fork_crown_followsAgent_andFeedback() public {
        Seat k = _enter(kestrel, kId, "kestrel", -1000, 1000);
        IPermissionedResolver r = IPermissionedResolver(namer.resolverOf(kId));
        vm.prank(kestrel);
        r.setText(_name("kestrel", LABEL), "agent-context", "hawk");
        for (uint256 i; i < 4; i++) {
            _noise(10, AMT);
            scorer.poke(address(k));
        }
        _windows(1);
        uint256 g = gasleft();
        arena.claimCrown(address(k), none);
        _gas("claimCrown", g);
        bytes memory c = _name("crown", LABEL);
        assertEq(_urResolver(c), namer.resolverOf(kId));
        assertEq(_urText(c, "colosseo.status"), "crowned");
        assertEq(_urText(c, "agent-context"), "hawk");
        assertEq(_urAddr(c), kestrel);
        assertEq(_urText(_name("kestrel", LABEL), "colosseo.status"), "crowned");
        assertEq(_count(kId, "crowned"), 1);

        _noise(5, AMT);
        g = gasleft();
        arena.sync(address(k));
        _gas("sync", g);
        assertEq(_urText(c, "colosseo.reigns"), "1");
        assertEq(_urText(c, "colosseo.scoredAt"), LibString.toString(block.number));

        vm.prank(kestrel);
        g = gasleft();
        arena.abdicate(none);
        _gas("abdicate", g);
        assertEq(_urResolver(c), namer.vacantResolver());
        assertEq(_urText(c, "colosseo.status"), "");
        assertEq(_urAddr(c), address(vault));
        assertEq(_urText(_name("kestrel", LABEL), "colosseo.status"), "seated");
        assertEq(_count(kId, "reignBlocks"), 1);
    }

    function test_fork_evict_thenWalletChangeRevokesOldRoles() public {
        Seat h = _enter(heron, hId, "heron", -2000, 2000);
        _anon(address(0xC2), -3000, 3000);
        _anon(address(0xC3), -1500, 1500);
        uint256 hs = h.balanceOf(heron);
        vm.prank(heron);
        h.withdraw(hs, heron);
        uint256 g = gasleft();
        _anon(address(0xC4), -1200, 1200);
        _gas("openSeat with agent eviction", g);
        bytes memory n = _name("heron", LABEL);
        assertEq(arena.seatOfAgent(hId), address(0));
        assertEq(_urText(n, "colosseo.status"), "evicted");
        address[] memory cl = new address[](1);
        cl[0] = address(arena);
        (uint64 cnt, int128 v,) = rep.getSummary(hId, cl, "evicted", "");
        assertEq(cnt, 1);
        assertEq(v, -1);

        (address hot, uint256 hotKey) = makeAddrAndKey("heron-hot");
        _setWallet(hId, heron, hot, hotKey);
        address c4 = arena.seats(2);
        vm.prank(address(0xC4));
        arena.closeSeat(c4);
        _enter(heron, hId, "heron", -2000, 2000);
        assertEq(_urAddr(n), hot);
        assertEq(_urText(n, "colosseo.status"), "seated");

        address r = namer.resolverOf(hId);
        uint256 ctx = uint256(keccak256("agent-context"));
        uint256 mnd = uint256(keccak256(bytes(MANDATE)));
        assertFalse(IForkResolver(r).hasRoles(ctx, ResolverRoles.SET_TEXT, heron));
        assertFalse(IForkResolver(r).hasRoles(mnd, ResolverRoles.SET_DATA, heron));
        assertTrue(IForkResolver(r).hasRoles(ctx, ResolverRoles.SET_TEXT, hot));
        assertTrue(IForkResolver(r).hasRoles(mnd, ResolverRoles.SET_DATA, hot));
        vm.prank(heron);
        vm.expectRevert(
            abi.encodeWithSelector(
                MockPermissionedResolver.EACUnauthorizedAccountRoles.selector, ctx, ResolverRoles.SET_TEXT, heron
            )
        );
        IPermissionedResolver(r).setText(n, "agent-context", "stale");
        vm.prank(hot);
        IPermissionedResolver(r).setText(n, "agent-context", "fresh");
        assertEq(_urText(n, "agent-context"), "fresh");
    }

    function test_fork_duplicateArenaLabel_reverts() public {
        factory.setFeeWindow(3000, uint16(W));
        (PoolKey memory k2,) = initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
        vm.expectRevert(abi.encodeWithSignature("LabelAlreadyRegistered(string)", LABEL));
        factory.createArena(k2, _params(), W, 50, 50, LABEL);
    }

    function test_fork_childExpiryBeyondParent_acceptedButDiesWithParent() public {
        address probe = makeAddr("probe");
        uint64 far = parentExpiry + 365 days;
        address vacant = namer.vacantResolver();
        vm.prank(parentOwner);
        parent.register("expiry-probe", probe, address(0), vacant, 0, far);
        assertEq(parent.findExpiry("expiry-probe"), far);
        bytes memory n = DnsName.prepend("expiry-probe", colosseoName);
        assertEq(_urText(n, "colosseo.arena"), LibString.toHexString(address(arena)));

        vm.warp(parentExpiry);
        assertEq(ethRegistry.getSubregistry("colosseo"), address(0));
        assertEq(parent.findOwner("expiry-probe"), probe);
        vm.expectRevert();
        this.urText(n, "colosseo.arena");
    }

    function urText(bytes memory name, string memory k) external view returns (string memory) {
        return _urText(name, k);
    }

    function _enter(address who, uint256 agentId, string memory label, int24 lo, int24 hi) internal returns (Seat s) {
        _fund(who, address(arena));
        vm.prank(who);
        uint256 g = gasleft();
        s = Seat(arena.openAgentSeat(agentId, label, lo, hi, 1e19, 1e19, 0));
        _gas("openAgentSeat", g);
    }

    function _anon(address who, int24 lo, int24 hi) internal {
        _fund(who, address(arena));
        vm.prank(who);
        arena.openSeat(lo, hi, 1e19, 1e19, 0);
    }

    function _setWallet(uint256 agentId, address owner, address wallet, uint256 walletKey) internal {
        uint256 deadline = block.timestamp + 60;
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("ERC8004IdentityRegistry"),
                keccak256("1"),
                block.chainid,
                address(agents)
            )
        );
        bytes32 st = keccak256(
            abi.encode(
                keccak256("AgentWalletSet(uint256 agentId,address newWallet,address owner,uint256 deadline)"),
                agentId,
                wallet,
                owner,
                deadline
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(walletKey, keccak256(abi.encodePacked("\x19\x01", domain, st)));
        vm.prank(owner);
        agents.setAgentWallet(agentId, wallet, deadline, abi.encodePacked(r, s, v));
        assertEq(agents.getAgentWallet(agentId), wallet);
    }

    function _count(uint256 agentId, string memory tag) internal view returns (uint64 cnt) {
        address[] memory cl = new address[](1);
        cl[0] = address(arena);
        (cnt,,) = rep.getSummary(agentId, cl, tag, "");
    }

    function _windows(uint256 n) internal {
        for (uint256 i; i < n; i++) {
            _noise(10, AMT);
        }
        _align();
    }

    function _gas(string memory what, uint256 start) internal view {
        uint256 used = start - gasleft();
        console.log(what, used);
        assertLt(used, BLOCK_GAS);
    }
}
