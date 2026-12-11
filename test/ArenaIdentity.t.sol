// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {LibString} from "solady/utils/LibString.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";

import {Seat} from "../src/Seat.sol";
import {Arena} from "../src/Arena.sol";
import {ArenaRecords} from "../src/ArenaRecords.sol";
import {FollowVault} from "../src/FollowVault.sol";
import {IArenaRecords} from "../src/interfaces/IArenaRecords.sol";
import {MandateLib, Mandate} from "../src/libraries/MandateLib.sol";
import {ArenaBase} from "./utils/ArenaBase.sol";
import {VaultClone} from "./utils/VaultClone.sol";
import {MockIdentity} from "./utils/MockERC8004.sol";

contract GasBurner {
    fallback() external {
        while (true) {}
    }
}

contract ArenaIdentityTest is ArenaBase {
    uint256 constant KID = 0;
    uint256 constant HID = 1;
    address constant WALLET = address(0xB0B);
    address constant STRANGER = address(0x5757);

    ArenaRecords real;

    function setUp() public override {
        super.setUp();
        real = ArenaRecords(LibClone.clone(address(new ArenaRecords())));
        address next = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.prank(address(0xDE9));
        real.initialize(next);
        records = real;
        _deploy(K);
        assertEq(real.arena(), address(arena));
        identity.set(KID, A, address(0));
        identity.set(HID, B, address(0));
    }

    function _enter(address who, uint256 agentId, string memory label, int24 lo, int24 hi) internal returns (Seat s) {
        _fund(who, address(arena));
        vm.prank(who);
        s = Seat(arena.openAgentSeat(agentId, label, lo, hi, 1e20, 1e20, 0));
    }

    function _status(uint256 agentId, string memory) internal view returns (string memory) {
        return real.text(agentId, "colosseo.status");
    }

    function _crowned(uint256 agentId) internal view {
        (bool held, uint256 id) = real.crown();
        assertTrue(held);
        assertEq(id, agentId);
    }

    function _vacant() internal view {
        (bool held,) = real.crown();
        assertFalse(held);
    }

    function _summary(uint256 agentId, string memory tag) internal view returns (uint64 n, int128 v) {
        address[] memory clients = new address[](1);
        clients[0] = address(arena);
        (n, v,) = reputation.getSummary(agentId, clients, tag, "");
    }

    function _empty(Seat s, address who) internal {
        uint256 sh = s.balanceOf(who);
        vm.prank(who);
        s.withdraw(sh, who);
    }

    function _fill() internal returns (Seat k) {
        k = _enter(A, KID, "kestrel", -1000, 1000);
        _open(C, -2000, 2000);
        _open(D, -3000, 3000);
        _empty(k, A);
    }

    function _crownable() internal returns (Seat a) {
        a = _enter(A, KID, "kestrel", -1000, 1000);
        Seat b = _open(B, 5000, 7000);
        _pokeAll(_two(a, b));
        _slots(_two(a, b), 4, 6e19);
        _noise(10, 6e19);
        _align();
        _noise(10, 6e19);
        _align();
    }

    function test_owner_opens() public {
        uint256 g = gasleft();
        Seat s = _enter(A, KID, "kestrel", -1000, 1000);
        console.log("gas openAgentSeat with first entry", g - gasleft());
        assertEq(arena.agentOf(address(s)), KID);
        assertTrue(arena.isAgentSeat(address(s)));
        assertEq(arena.seatOfAgent(KID), address(s));
        assertEq(real.walletOf(KID), A);
        assertEq(real.agentOf("kestrel"), KID);
        assertEq(_status(KID, "kestrel"), "seated");
        assertEq(real.text(KID, "colosseo.seat"), LibString.toHexString(address(s)));
    }

    function test_agentWallet_opens() public {
        identity.set(KID, A, WALLET);
        Seat s = _enter(WALLET, KID, "kestrel", -1000, 1000);
        assertEq(s.curator(), WALLET);
        assertEq(real.walletOf(KID), WALLET);
    }

    function test_owner_opens_walletRecorded() public {
        identity.set(KID, A, WALLET);
        Seat s = _enter(A, KID, "kestrel", -1000, 1000);
        assertEq(s.curator(), A);
        assertEq(real.walletOf(KID), WALLET);
    }

    function test_stranger_reverts() public {
        identity.set(KID, A, WALLET);
        _fund(STRANGER, address(arena));
        vm.prank(STRANGER);
        vm.expectRevert(Arena.NotAgentOwner.selector);
        arena.openAgentSeat(KID, "kestrel", -1000, 1000, 1e20, 1e20, 0);
        vm.prank(STRANGER);
        vm.expectRevert(abi.encodeWithSelector(MockIdentity.ERC721NonexistentToken.selector, 99));
        arena.openAgentSeat(99, "nobody", -1000, 1000, 1e20, 1e20, 0);
    }

    function test_agentZero_mandate_and_follow() public {
        FollowVault impl = new FollowVault(manager, hook, acc);
        FollowVault fv = FollowVault(
            LibClone.clone(address(impl), abi.encodePacked(VaultClone.args(key, address(arena), 2000, 50, 50), KID))
        );
        fv.initialize(TickMath.minUsableTick(key.tickSpacing), TickMath.maxUsableTick(key.tickSpacing));
        gate.setRegistrar(address(fv), true);
        _fund(ALICE, address(fv));
        vm.prank(ALICE);
        fv.deposit(1e20, 1e20, 0);

        Seat s = _enter(A, KID, "kestrel", -1000, 1000);
        vm.prank(A);
        real.setData(KID, "colosseo.mandate", abi.encode(Mandate(2400, 0, 0, 0, 0, 0)));
        arena.adoptMandate(KID);
        _step(N);
        vm.prank(A);
        vm.expectRevert(MandateLib.WidthTooSmall.selector);
        arena.rebalanceSeat(address(s), -1000, 1000, none, none);
        vm.prank(A);
        arena.rebalanceSeat(address(s), -1200, 1200, none, none);

        assertEq(fv.seat(), address(s));
        assertEq(fv.curator(), A);
        fv.sync(none);
        assertEq(fv.tickLower(), -1200);
        assertEq(fv.tickUpper(), 1200);
    }

    function test_crown_pointsAtAgent_feedback() public {
        Seat a = _crownable();
        arena.claimCrown(address(a), none);
        assertEq(arena.leaderSeat(), address(a));
        _crowned(KID);
        assertEq(_status(KID, "kestrel"), "crowned");
        (uint64 n, int128 v) = _summary(KID, "crowned");
        assertEq(n, 1);
        assertEq(v, 1);
        (uint128 reigns,) = arena.tallyOf(KID);
        assertEq(reigns, 1);
    }

    function test_abdicate_vacatesCrown_reignBlocks() public {
        Seat a = _crownable();
        arena.claimCrown(address(a), none);
        vm.roll(block.number + 25);
        vm.prank(A);
        arena.abdicate(none);
        _vacant();
        assertEq(_status(KID, "kestrel"), "seated");
        (uint64 n, int128 v) = _summary(KID, "reignBlocks");
        assertEq(n, 1);
        assertEq(v, 25);
        (, uint128 blocks) = arena.tallyOf(KID);
        assertEq(blocks, 25);
    }

    function test_anonymousCrown_vacatesAgentCrown() public {
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        Seat c = _open(C, -2000, 2000);
        arena.crown(address(k), none);
        _crowned(KID);
        vm.roll(block.number + 7);
        arena.crown(address(c), none);
        _vacant();
        assertEq(_status(KID, "kestrel"), "seated");
        (uint64 n, int128 v) = _summary(KID, "reignBlocks");
        assertEq(n, 1);
        assertEq(v, 7);
    }

    function test_agentCrown_passes_toAgent() public {
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        Seat h = _enter(B, HID, "heron", -2000, 2000);
        arena.crown(address(k), none);
        arena.crown(address(h), none);
        _crowned(HID);
        assertEq(_status(KID, "kestrel"), "seated");
        assertEq(_status(HID, "heron"), "crowned");
    }

    function test_evict_status_feedback() public {
        Seat k = _fill();
        Seat e = _open(B, -1500, 1500);
        assertEq(arena.openedAt(address(k)), 0);
        assertTrue(arena.openedAt(address(e)) != 0);
        assertEq(arena.seatOfAgent(KID), address(0));
        assertEq(_status(KID, "kestrel"), "evicted");
        (uint64 n, int128 v) = _summary(KID, "evicted");
        assertEq(n, 1);
        assertEq(v, -1);
    }

    function test_close_status() public {
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        vm.prank(A);
        arena.closeSeat(address(k));
        assertEq(_status(KID, "kestrel"), "closed");
    }

    function test_broken_records_and_reputation_doNotBlock() public {
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        reputation.setBroken(true);
        vm.mockCallRevert(address(real), abi.encodeWithSelector(IArenaRecords.crowned.selector), "dead");
        vm.mockCallRevert(address(real), abi.encodeWithSelector(IArenaRecords.left.selector), "dead");
        vm.mockCallRevert(address(real), abi.encodeWithSelector(IArenaRecords.abdicated.selector), "dead");
        arena.crown(address(k), none);
        assertEq(arena.leaderSeat(), address(k));
        _vacant();
        vm.startPrank(A);
        arena.abdicate(none);
        arena.closeSeat(address(k));
        vm.stopPrank();
        assertEq(arena.leaderSeat(), address(0));
        assertEq(arena.seatOfAgent(KID), address(0));
        assertEq(_status(KID, "kestrel"), "seated");

        Seat k2 = _enter(A, KID, "kestrel", -1000, 1000);
        _open(C, -2000, 2000);
        _open(D, -3000, 3000);
        _empty(k2, A);
        _open(B, -1500, 1500);
        assertEq(arena.openedAt(address(k2)), 0);
        assertEq(_status(KID, "kestrel"), "seated");
        (uint64 n,) = _summary(KID, "evicted");
        assertEq(n, 0);
    }

    function test_wallet_rotation_movesWriteAccess() public {
        identity.set(KID, A, WALLET);
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        vm.prank(WALLET);
        real.setText(KID, "agent-context", "hawk");
        vm.prank(A);
        arena.closeSeat(address(k));
        address hot = address(0x407);
        identity.set(KID, A, hot);
        _enter(A, KID, "kestrel", -1000, 1000);
        assertEq(real.walletOf(KID), hot);
        vm.prank(WALLET);
        vm.expectRevert(ArenaRecords.NotWallet.selector);
        real.setText(KID, "agent-context", "stale");
        vm.prank(hot);
        real.setText(KID, "agent-context", "fresh");
        assertEq(real.text(KID, "agent-context"), "fresh");
    }

    function test_gasGriefingReputation_cannotBlockClaimCrown() public {
        Seat a = _crownable();
        vm.etch(address(reputation), address(new GasBurner()).code);
        uint256 g = gasleft();
        arena.claimCrown(address(a), none);
        console.log("gas claimCrown with gas-burning reputation", g - gasleft());
        assertEq(arena.leaderSeat(), address(a));
        _crowned(KID);
    }

    function test_gasGriefingRecords_cannotBlockAbdicate() public {
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        arena.crown(address(k), none);
        vm.etch(address(real), address(new GasBurner()).code);
        vm.prank(A);
        arena.abdicate(none);
        assertEq(arena.leaderSeat(), address(0));
    }

    function test_starvedCall_reverts() public {
        Seat a = _crownable();
        vm.expectRevert(Arena.LowGas.selector);
        arena.claimCrown{gas: 1_500_000}(address(a), none);
    }

    function test_sync_writesScore() public {
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        _slots(_one(k), 4, 4e19);
        arena.crown(address(k), none);
        vm.roll(block.number + 9);
        vm.prank(STRANGER);
        arena.sync(address(k));
        (int256 sc,, bool ok) = scorer.scoreN(address(k), address(0));
        assertTrue(ok);
        assertEq(real.text(KID, "colosseo.score"), LibString.toString(sc / 1e14));
        assertEq(real.text(KID, "colosseo.reigns"), "1");
        assertEq(real.text(KID, "colosseo.reignBlocks"), "9");
        assertEq(real.text(KID, "colosseo.scoredAt"), LibString.toString(block.number));
    }

    function test_sync_anonymous_noop_unknown_reverts() public {
        Seat c = _open(C, -1000, 1000);
        vm.expectCall(address(real), abi.encodeWithSelector(IArenaRecords.snapshot.selector), 0);
        arena.sync(address(c));
        vm.expectRevert(Arena.UnknownSeat.selector);
        arena.sync(address(0xdead));
    }

    function test_reentry_reusesLabel() public {
        Seat k = _enter(A, KID, "kestrel", -1000, 1000);
        vm.prank(A);
        arena.closeSeat(address(k));
        _fund(A, address(arena));
        vm.prank(A);
        vm.expectRevert(ArenaRecords.LabelMismatch.selector);
        arena.openAgentSeat(KID, "falcon", -1000, 1000, 1e20, 1e20, 0);
        Seat k2 = _enter(A, KID, "kestrel", -2000, 2000);
        assertEq(real.labelOf(KID), "kestrel");
        assertEq(_status(KID, "kestrel"), "seated");
        assertEq(real.text(KID, "colosseo.seat"), LibString.toHexString(address(k2)));
    }

    function test_secondAgent_ownLabel() public {
        _enter(A, KID, "kestrel", -1000, 1000);
        _fund(B, address(arena));
        vm.prank(B);
        vm.expectRevert(ArenaRecords.LabelTaken.selector);
        arena.openAgentSeat(HID, "kestrel", -2000, 2000, 1e20, 1e20, 0);
        _enter(B, HID, "heron", -2000, 2000);
        assertEq(real.agentOf("heron"), HID);
        assertEq(real.agentCount(), 2);
        assertEq(_status(HID, "heron"), "seated");
    }
}
