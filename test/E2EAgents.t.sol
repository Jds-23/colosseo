// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {Seat} from "../src/Seat.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {FollowVault} from "../src/FollowVault.sol";
import {Arena} from "../src/Arena.sol";
import {Scorer} from "../src/Scorer.sol";
import {MandateLib, Mandate} from "../src/libraries/MandateLib.sol";
import {ArenaRecords} from "../src/ArenaRecords.sol";
import {FactoryBase} from "./utils/FactoryBase.sol";

contract E2EAgentsTest is FactoryBase {
    address constant KESTREL = address(0xC1);
    address constant HERON = address(0xC2);
    address constant C3 = address(0xC3);
    address constant C4 = address(0xC4);
    address constant ALICE = address(0xA11CE);
    uint256 constant K_ID = 0;
    uint256 constant H_ID = 1;
    string constant KEY = "colosseo.mandate";
    int256 constant AMT = 6e19;

    Arena arena;
    CrownVault vault;
    Scorer scorer;
    ArenaRecords records;
    SwapParams none;

    function setUp() public override {
        super.setUp();
        identity.set(K_ID, KESTREL, address(0));
        identity.set(H_ID, HERON, address(0));
        (arena, vault, scorer) = _create();
        records = factory.recordsOf(address(arena));
        assertEq(address(arena.records()), address(records));
        assertEq(records.arena(), address(arena));
        _assertVacant();
    }

    function test_e2e_agents() public {
        FollowVault fv = factory.createFollowVault(id, K_ID);
        _fund(ALICE, address(fv));
        vm.prank(ALICE);
        fv.deposit(1e19, 1e19, 0);

        Seat k = _openAgent(KESTREL, K_ID, "kestrel", -1000, 1000);
        Seat h = _openAgent(HERON, H_ID, "heron", -2000, 2000);
        assertEq(arena.seatOfAgent(K_ID), address(k));
        assertEq(arena.seatOfAgent(H_ID), address(h));
        assertEq(_status(K_ID, "kestrel"), "seated");
        assertEq(_status(H_ID, "heron"), "seated");
        assertEq(records.walletOf(K_ID), KESTREL);
        assertEq(records.walletOf(H_ID), HERON);

        _mandate(Mandate(400, 4000, 1500, 0, 0, 0));
        arena.adoptMandate(K_ID);

        fv.sync(none);
        assertEq(fv.curator(), KESTREL);
        _assertRange(fv, -1000, 1000);

        for (uint256 i; i < 4; i++) {
            _noise(10, AMT);
            scorer.poke(address(k));
            scorer.poke(address(h));
        }
        _noise(10, AMT);
        _align();
        arena.claimCrown(address(k), none);
        assertEq(arena.leaderSeat(), address(k));
        _assertCrown(K_ID);
        assertEq(_status(K_ID, "kestrel"), "crowned");

        _windows(3);
        vm.prank(KESTREL);
        vm.expectRevert(MandateLib.WidthTooLarge.selector);
        arena.rebalanceSeat(address(k), -3000, 3000, none, none);

        vm.prank(KESTREL);
        arena.rebalanceSeat(address(k), -800, 1200, none, none);
        fv.sync(none);
        _assertRange(fv, -800, 1200);

        vm.prank(HERON);
        arena.rebalanceSeat(address(h), -9000, 9000, none, none);

        _mandate(Mandate(0, 0, 0, 0, 0, 0));
        _windows(1);
        vm.prank(KESTREL);
        vm.expectRevert(Arena.MandateChanged.selector);
        arena.rebalanceSeat(address(k), -900, 1100, none, none);

        arena.adoptMandate(K_ID);
        vm.prank(KESTREL);
        vm.expectRevert(Arena.MandateNotActive.selector);
        arena.rebalanceSeat(address(k), -900, 1100, none, none);

        _windows(3);
        vm.prank(KESTREL);
        arena.rebalanceSeat(address(k), -6000, 6000, none, none);
        fv.sync(none);
        _assertRange(fv, -6000, 6000);

        uint256 hs = h.balanceOf(HERON);
        vm.prank(HERON);
        h.withdraw(hs, HERON);
        _openAnon(C3, -3000, 3000);
        _openAnon(C4, -1500, 1500);
        assertEq(arena.openedAt(address(h)), 0);
        assertEq(arena.seatOfAgent(H_ID), address(0));
        assertEq(_status(H_ID, "heron"), "evicted");
        _assertCrown(K_ID);

        vm.startPrank(KESTREL);
        arena.abdicate(none);
        _assertVacant();
        assertEq(_status(K_ID, "kestrel"), "seated");
        arena.closeSeat(address(k));
        vm.stopPrank();
        assertEq(arena.seatOfAgent(K_ID), address(0));
        assertEq(fv.curator(), address(0));
        assertEq(_status(K_ID, "kestrel"), "closed");
        fv.sync(none);
        _assertRange(fv, TickMath.minUsableTick(key.tickSpacing), TickMath.maxUsableTick(key.tickSpacing));

        uint256 v = fv.totalValue();
        uint256 sh = fv.balanceOf(ALICE);
        vm.prank(ALICE);
        (uint256 o0, uint256 o1) = fv.withdraw(sh, ALICE);
        assertApproxEqRel(o0 + o1, v, 2e16);
        assertEq(fv.totalSupply(), 0);
    }

    function _openAgent(address who, uint256 agentId, string memory label, int24 lo, int24 hi)
        internal
        returns (Seat s)
    {
        _fund(who, address(arena));
        vm.prank(who);
        s = Seat(arena.openAgentSeat(agentId, label, lo, hi, 1e19, 1e19, 0));
    }

    function _mandate(Mandate memory m) internal {
        vm.prank(KESTREL);
        records.setData(K_ID, KEY, abi.encode(m));
    }

    function _openAnon(address who, int24 lo, int24 hi) internal {
        _fund(who, address(arena));
        vm.prank(who);
        arena.openSeat(lo, hi, 1e19, 1e19, 0);
    }

    function _status(uint256 agentId, string memory) internal view returns (string memory) {
        return records.text(agentId, "colosseo.status");
    }

    function _assertCrown(uint256 agentId) internal view {
        (bool held, uint256 a) = records.crown();
        assertTrue(held);
        assertEq(a, agentId);
    }

    function _assertVacant() internal view {
        (bool held,) = records.crown();
        assertFalse(held);
    }

    function _windows(uint256 n) internal {
        for (uint256 i; i < n; i++) {
            _noise(10, AMT);
        }
        _align();
    }

    function _assertRange(FollowVault fv, int24 lo, int24 hi) internal view {
        assertEq(fv.tickLower(), lo);
        assertEq(fv.tickUpper(), hi);
    }
}
