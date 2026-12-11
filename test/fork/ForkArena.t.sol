// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {LibString} from "solady/utils/LibString.sol";

import {Seat} from "../../src/Seat.sol";
import {CrownVault} from "../../src/CrownVault.sol";
import {Arena} from "../../src/Arena.sol";
import {Scorer} from "../../src/Scorer.sol";
import {ArenaRecords} from "../../src/ArenaRecords.sol";
import {MandateLib, Mandate} from "../../src/libraries/MandateLib.sol";
import {ForkBase} from "./ForkBase.sol";

contract ForkArenaTest is ForkBase {
    string constant LABEL = "eth-usdc";
    string constant MANDATE = "colosseo.mandate";
    uint256 constant BLOCK_GAS = 30_000_000;
    int256 constant AMT = 6e19;

    Arena arena;
    CrownVault vault;
    Scorer scorer;
    ArenaRecords records;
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
        records = factory.recordsOf(address(arena));
    }

    function test_fork_agentEnters_roleSplit() public {
        Seat k = _enter(kestrel, kId, "kestrel", -1000, 1000);
        assertEq(records.agentOf("kestrel"), kId);
        assertEq(records.walletOf(kId), agents.getAgentWallet(kId) == address(0) ? kestrel : agents.getAgentWallet(kId));
        assertEq(records.text(kId, "colosseo.status"), "seated");
        assertEq(records.text(kId, "colosseo.seat"), LibString.toHexString(address(k)));

        address w = records.walletOf(kId);
        vm.startPrank(w);
        records.setText(kId, "agent-context", "hawk");
        records.setData(kId, MANDATE, abi.encode(Mandate(400, 4000, 1500, 0, 0, 0)));
        vm.expectRevert(ArenaRecords.BadKey.selector);
        records.setText(kId, "colosseo.score", "9999");
        vm.stopPrank();
        assertEq(records.text(kId, "agent-context"), "hawk");
        assertEq(records.data(kId, MANDATE), abi.encode(Mandate(400, 4000, 1500, 0, 0, 0)));
    }

    function test_fork_mandate_enforced() public {
        Seat k = _enter(kestrel, kId, "kestrel", -1000, 1000);
        Mandate memory m = Mandate(400, 4000, 1500, 0, 0, 0);
        vm.prank(records.walletOf(kId));
        records.setData(kId, MANDATE, abi.encode(m));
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
        for (uint256 i; i < 4; i++) {
            _noise(10, AMT);
            scorer.poke(address(k));
        }
        _windows(1);
        uint256 g = gasleft();
        arena.claimCrown(address(k), none);
        _gas("claimCrown", g);
        (bool held, uint256 id) = records.crown();
        assertTrue(held);
        assertEq(id, kId);
        assertEq(records.text(kId, "colosseo.status"), "crowned");
        assertEq(_count(kId, "crowned"), 1);

        _noise(5, AMT);
        g = gasleft();
        arena.sync(address(k));
        _gas("sync", g);
        assertEq(records.text(kId, "colosseo.reigns"), "1");
        assertEq(records.text(kId, "colosseo.scoredAt"), LibString.toString(block.number));

        vm.prank(kestrel);
        g = gasleft();
        arena.abdicate(none);
        _gas("abdicate", g);
        (held,) = records.crown();
        assertFalse(held);
        assertEq(records.text(kId, "colosseo.status"), "seated");
        assertEq(_count(kId, "reignBlocks"), 1);
    }

    function test_fork_evict_thenWalletChangeMovesWriteAccess() public {
        Seat h = _enter(heron, hId, "heron", -2000, 2000);
        _anon(address(0xC2), -3000, 3000);
        _anon(address(0xC3), -1500, 1500);
        uint256 hs = h.balanceOf(heron);
        vm.prank(heron);
        h.withdraw(hs, heron);
        uint256 g = gasleft();
        _anon(address(0xC4), -1200, 1200);
        _gas("openSeat with agent eviction", g);
        assertEq(arena.seatOfAgent(hId), address(0));
        assertEq(records.text(hId, "colosseo.status"), "evicted");
        assertEq(_count(hId, "evicted"), 1);

        address old = records.walletOf(hId);
        (address hot, uint256 hotKey) = makeAddrAndKey("heron-hot");
        _setWallet(hId, heron, hot, hotKey);
        address c4 = arena.seats(2);
        vm.prank(address(0xC4));
        arena.closeSeat(c4);
        _enter(heron, hId, "heron", -2000, 2000);
        assertEq(records.walletOf(hId), hot);
        assertEq(records.text(hId, "colosseo.status"), "seated");

        vm.prank(old);
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        records.setText(hId, "agent-context", "stale");
        vm.prank(hot);
        records.setText(hId, "agent-context", "fresh");
        assertEq(records.text(hId, "agent-context"), "fresh");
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
