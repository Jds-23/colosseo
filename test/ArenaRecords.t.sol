// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ArenaRecords} from "../src/ArenaRecords.sol";
import {Label} from "../src/libraries/Label.sol";
import {Mandate} from "../src/libraries/MandateLib.sol";

contract ArenaRecordsTest is Test {
    address constant ARENA = address(0xA7E4A);
    address constant WALLET = address(0xB0B);
    address constant SEAT = address(0x5EA7);
    uint256 constant K = 7;
    uint256 constant H = 8;

    ArenaRecords impl;
    ArenaRecords records;

    function setUp() public {
        impl = new ArenaRecords();
        records = ArenaRecords(LibClone.clone(address(impl)));
        records.initialize(ARENA);
    }

    function _enter(uint256 id, string memory label, address wallet, address seat) internal {
        vm.prank(ARENA);
        records.enter(id, label, wallet, seat);
    }

    function _status(uint256 id) internal view returns (string memory) {
        return records.text(id, "colosseo.status");
    }

    function _crown() internal view returns (bool held, uint256 id) {
        return records.crown();
    }

    function test_initialize_onceOnly() public {
        assertEq(records.arena(), ARENA);
        assertEq(impl.arena(), address(impl));
        vm.expectRevert(ArenaRecords.AlreadyInitialized.selector);
        records.initialize(address(this));
        vm.expectRevert(ArenaRecords.AlreadyInitialized.selector);
        impl.initialize(address(this));
        (bool held,) = _crown();
        assertFalse(held);
    }

    function test_enter_writesRecords() public {
        vm.expectEmit(true, false, false, true, address(records));
        emit ArenaRecords.Entered(K, "kestrel", WALLET);
        _enter(K, "kestrel", WALLET, SEAT);
        assertEq(_status(K), "seated");
        assertEq(records.text(K, "colosseo.seat"), vm.toLowercase(vm.toString(SEAT)));
        assertEq(records.walletOf(K), WALLET);
        assertEq(records.labelOf(K), "kestrel");
        assertEq(records.agentOf("kestrel"), K);
        assertEq(records.agentCount(), 1);
        assertEq(records.agentAt(0), K);
    }

    function test_enter_gas() public {
        vm.prank(ARENA);
        uint256 g = gasleft();
        records.enter(K, "kestrel", WALLET, SEAT);
        emit log_named_uint("first enter gas", g - gasleft());
    }

    function test_agentOf_unknown_reverts() public {
        vm.expectRevert(ArenaRecords.UnknownLabel.selector);
        records.agentOf("nobody");
    }

    function test_wallet_writesOwnKeys_notArenaKeys() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.startPrank(WALLET);
        records.setText(K, "agent-context", "hawk");
        records.setText(K, "agent-endpoint[mcp]", "https://k");
        records.setText(K, "avatar", "a");
        records.setText(K, "description", "d");
        records.setData(K, "colosseo.mandate", hex"01");
        vm.expectRevert(ArenaRecords.BadKey.selector);
        records.setText(K, "colosseo.score", "9999");
        vm.expectRevert(ArenaRecords.BadKey.selector);
        records.setText(K, "colosseo.status", "crowned");
        vm.expectRevert(ArenaRecords.BadKey.selector);
        records.setData(K, "colosseo.appetite", hex"01");
        vm.stopPrank();
        assertEq(records.text(K, "agent-context"), "hawk");
        assertEq(records.text(K, "agent-endpoint[mcp]"), "https://k");
        assertEq(records.text(K, "avatar"), "a");
        assertEq(records.text(K, "description"), "d");
        assertEq(records.data(K, "colosseo.mandate"), hex"01");
        assertEq(_status(K), "seated");
    }

    function test_strangers_cannotWrite() public {
        _enter(K, "kestrel", WALLET, SEAT);
        _enter(H, "heron", address(0xBEEF), address(0x5EA8));
        vm.startPrank(address(0xBEEF));
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        records.setText(K, "agent-context", "x");
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        records.setData(K, "colosseo.mandate", hex"01");
        vm.stopPrank();
        vm.prank(ARENA);
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        records.setData(K, "colosseo.mandate", hex"01");
        vm.prank(WALLET);
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        records.setText(99, "agent-context", "x");
    }

    function test_mandate_roundTrip() public {
        _enter(K, "kestrel", WALLET, SEAT);
        bytes memory m = abi.encode(Mandate(400, 4000, 600, 3, 60, 3600));
        vm.expectEmit(true, false, false, true, address(records));
        emit ArenaRecords.DataChanged(K, "colosseo.mandate");
        vm.prank(WALLET);
        records.setData(K, "colosseo.mandate", m);
        assertEq(records.data(K, "colosseo.mandate"), m);
    }

    function test_crown_abdicate() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.expectEmit(true, false, false, true, address(records));
        emit ArenaRecords.CrownMoved(K, true);
        vm.prank(ARENA);
        records.crowned(K);
        (bool held, uint256 id) = _crown();
        assertTrue(held);
        assertEq(id, K);
        assertEq(_status(K), "crowned");
        vm.prank(ARENA);
        records.abdicated(K);
        (held,) = _crown();
        assertFalse(held);
        assertEq(_status(K), "seated");
    }

    function test_crown_passes_prevHolderSeated() public {
        _enter(K, "kestrel", WALLET, SEAT);
        _enter(H, "heron", address(0xBEEF), address(0x5EA8));
        vm.startPrank(ARENA);
        records.crowned(K);
        records.crowned(H);
        vm.stopPrank();
        (, uint256 id) = _crown();
        assertEq(id, H);
        assertEq(_status(K), "seated");
        assertEq(_status(H), "crowned");
    }

    function test_left_byCrownHolder_vacatesCrown_keepsWallet() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.startPrank(ARENA);
        records.crowned(K);
        records.left(K, "evicted");
        vm.stopPrank();
        (bool held,) = _crown();
        assertFalse(held);
        assertEq(_status(K), "evicted");
        vm.prank(WALLET);
        records.setText(K, "agent-context", "still here");
    }

    function test_left_nonHolder_keepsCrown() public {
        _enter(K, "kestrel", WALLET, SEAT);
        _enter(H, "heron", address(0xBEEF), address(0x5EA8));
        vm.startPrank(ARENA);
        records.crowned(K);
        records.left(H, "closed");
        records.abdicated(H);
        vm.stopPrank();
        (bool held, uint256 id) = _crown();
        assertTrue(held);
        assertEq(id, K);
        assertEq(_status(H), "seated");
    }

    function test_snapshot() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.roll(1234);
        vm.prank(ARENA);
        records.snapshot(K, -512, 3, 1840);
        assertEq(records.text(K, "colosseo.score"), "-512");
        assertEq(records.text(K, "colosseo.reigns"), "3");
        assertEq(records.text(K, "colosseo.reignBlocks"), "1840");
        assertEq(records.text(K, "colosseo.scoredAt"), "1234");
    }

    function test_reenter_keepsLabel_updatesSeat() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.prank(ARENA);
        records.left(K, "evicted");
        _enter(K, "kestrel", WALLET, address(0x5EA9));
        assertEq(records.labelOf(K), "kestrel");
        assertEq(records.agentCount(), 1);
        assertEq(_status(K), "seated");
        assertEq(records.text(K, "colosseo.seat"), vm.toLowercase(vm.toString(address(0x5EA9))));
    }

    function test_reenter_otherLabel_reverts() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.prank(ARENA);
        vm.expectRevert(ArenaRecords.LabelMismatch.selector);
        records.enter(K, "falcon", WALLET, SEAT);
    }

    function test_reenter_newWallet_movesWriteAccess() public {
        _enter(K, "kestrel", WALLET, SEAT);
        address w2 = address(0xCAFE);
        _enter(K, "kestrel", w2, SEAT);
        assertEq(records.walletOf(K), w2);
        vm.startPrank(w2);
        records.setText(K, "agent-context", "new");
        records.setData(K, "colosseo.mandate", hex"02");
        vm.stopPrank();
        vm.startPrank(WALLET);
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        records.setText(K, "agent-context", "old");
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        records.setData(K, "colosseo.mandate", hex"01");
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
            vm.expectRevert(Label.BadLabel.selector);
            records.enter(K, bad[i], WALLET, SEAT);
        }
        _enter(K, "a-0", WALLET, SEAT);
        assertEq(records.labelOf(K), "a-0");
    }

    function test_label_63chars_ok() public {
        bytes memory l = new bytes(63);
        for (uint256 i; i < 63; ++i) {
            l[i] = "z";
        }
        _enter(K, string(l), WALLET, SEAT);
        assertEq(records.labelOf(K), string(l));
    }

    function test_label_duplicate_reverts() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.prank(ARENA);
        vm.expectRevert(ArenaRecords.LabelTaken.selector);
        records.enter(H, "kestrel", WALLET, SEAT);
    }

    function test_onlyArena() public {
        _enter(K, "kestrel", WALLET, SEAT);
        vm.expectRevert(ArenaRecords.NotArena.selector);
        records.enter(H, "heron", WALLET, SEAT);
        vm.expectRevert(ArenaRecords.NotArena.selector);
        records.crowned(K);
        vm.expectRevert(ArenaRecords.NotArena.selector);
        records.abdicated(K);
        vm.expectRevert(ArenaRecords.NotArena.selector);
        records.left(K, "evicted");
        vm.expectRevert(ArenaRecords.NotArena.selector);
        records.snapshot(K, 1, 1, 1);
    }

    function test_notEntered_reverts() public {
        vm.startPrank(ARENA);
        vm.expectRevert(ArenaRecords.NotEntered.selector);
        records.crowned(K);
        vm.expectRevert(ArenaRecords.NotEntered.selector);
        records.snapshot(K, 1, 1, 1);
        vm.expectRevert(ArenaRecords.NotEntered.selector);
        records.left(K, "closed");
        vm.stopPrank();
    }

    function test_agentZero() public {
        _enter(0, "zero", WALLET, SEAT);
        assertEq(records.agentOf("zero"), 0);
        vm.prank(ARENA);
        records.crowned(0);
        (bool held, uint256 id) = _crown();
        assertTrue(held);
        assertEq(id, 0);
        _enter(0, "zero", WALLET, address(0x5EA9));
        assertEq(records.agentCount(), 1);
        vm.prank(ARENA);
        records.abdicated(0);
        (held,) = _crown();
        assertFalse(held);
    }
}
