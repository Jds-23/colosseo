// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Seat} from "../src/Seat.sol";
import {Arena} from "../src/Arena.sol";
import {IDataResolver} from "../src/interfaces/IDataResolver.sol";
import {IExtendedResolver} from "../src/interfaces/IExtendedResolver.sol";
import {MandateLib, Mandate} from "../src/libraries/MandateLib.sol";
import {ArenaBase} from "./utils/ArenaBase.sol";
import {MockDataResolver} from "./utils/MockDataResolver.sol";

contract MandateTest is ArenaBase {
    uint256 constant AG = 7;
    bytes constant NAME = "agent7.colosseo.eth";
    bytes32 constant NODE = keccak256(NAME);
    string constant KEY = "colosseo.mandate";

    MockDataResolver res;

    function setUp() public override {
        super.setUp();
        res = new MockDataResolver();
        directory.set(AG, A, address(res), NAME);
    }

    function _m(int24 minW, int24 maxW, int24 shift, uint8 maxN, uint32 interval, uint32 epoch)
        internal
        pure
        returns (Mandate memory)
    {
        return Mandate(minW, maxW, shift, maxN, interval, epoch);
    }

    function _publish(Mandate memory m) internal {
        res.setData(NODE, KEY, abi.encode(m));
    }

    function _adopt() internal {
        arena.adoptMandate(AG);
        _step(N);
    }

    function _seat(Mandate memory m) internal returns (Seat s) {
        _publish(m);
        _adopt();
        s = _openAgent(A, AG, -1000, 1000);
    }

    function _reb(Seat s, int24 lo, int24 hi) internal {
        vm.prank(A);
        arena.rebalanceSeat(address(s), lo, hi, none, none);
    }

    function _rebReverts(Seat s, int24 lo, int24 hi, bytes4 err) internal {
        vm.prank(A);
        vm.expectRevert(err);
        arena.rebalanceSeat(address(s), lo, hi, none, none);
    }

    function test_decode() public pure {
        Mandate memory d = MandateLib.decode(abi.encode(_m(400, 6000, 500, 3, 120, 3600)));
        assertEq(d.minWidth, 400);
        assertEq(d.maxWidth, 6000);
        assertEq(d.maxTickShift, 500);
        assertEq(d.maxRebalancesPerEpoch, 3);
        assertEq(d.minRebalanceInterval, 120);
        assertEq(d.epochLength, 3600);
    }

    function test_adopt_pinsHash() public {
        Mandate memory m = _m(400, 6000, 500, 3, 0, 0);
        _publish(m);
        uint64 at = uint64(block.timestamp + N);
        vm.expectEmit(true, false, false, true, address(arena));
        emit Arena.MandateAdopted(AG, keccak256(abi.encode(m)), at);
        arena.adoptMandate(AG);
        (bytes32 h, uint64 a) = arena.mandateOf(AG);
        assertEq(h, keccak256(abi.encode(m)));
        assertEq(a, at);
    }

    function test_adopt_sameHash_noop() public {
        _publish(_m(400, 0, 0, 0, 0, 0));
        arena.adoptMandate(AG);
        (, uint64 a0) = arena.mandateOf(AG);
        _step(W);
        vm.recordLogs();
        vm.prank(B);
        arena.adoptMandate(AG);
        assertEq(vm.getRecordedLogs().length, 0);
        (, uint64 a1) = arena.mandateOf(AG);
        assertEq(a1, a0);
    }

    function test_widthTooSmall() public {
        Seat s = _seat(_m(2400, 0, 0, 0, 0, 0));
        _rebReverts(s, -1000, 1000, MandateLib.WidthTooSmall.selector);
        _reb(s, -1200, 1200);
    }

    function test_widthTooLarge() public {
        Seat s = _seat(_m(0, 1500, 0, 0, 0, 0));
        _rebReverts(s, -800, 800, MandateLib.WidthTooLarge.selector);
        _reb(s, -700, 700);
    }

    function test_shiftTooFar() public {
        Seat s = _seat(_m(0, 0, 200, 0, 0, 0));
        _rebReverts(s, -700, 1300, MandateLib.ShiftTooFar.selector);
        _rebReverts(s, -1300, 700, MandateLib.ShiftTooFar.selector);
        _reb(s, -800, 1200);
        _step(W);
        _reb(s, -600, 1400);
    }

    function test_tooManyRebalances() public {
        Seat s = _seat(_m(0, 0, 0, 2, 0, 10 * W));
        _reb(s, -800, 1200);
        _step(W);
        _reb(s, -1000, 1000);
        _step(W);
        _rebReverts(s, -800, 1200, MandateLib.TooManyRebalances.selector);
        _step(8 * W);
        _reb(s, -800, 1200);
        (,, uint32 n) = arena.usageOf(address(s));
        assertEq(n, 1);
    }

    function test_mandateTooSoon() public {
        Seat s = _seat(_m(0, 0, 0, 0, 2 * W, 0));
        _reb(s, -800, 1200);
        _step(W);
        _rebReverts(s, -1000, 1000, MandateLib.MandateTooSoon.selector);
        _step(W);
        _reb(s, -1000, 1000);
    }

    function test_passingRebalance() public {
        Seat s = _seat(_m(400, 6000, 500, 3, W, 10 * W));
        _reb(s, -900, 1300);
        assertEq(s.tickLower(), -900);
        assertEq(s.tickUpper(), 1300);
        (uint64 start, uint64 last, uint32 n) = arena.usageOf(address(s));
        assertEq(start, block.timestamp);
        assertEq(last, block.timestamp);
        assertEq(n, 1);
    }

    function test_delay_notActive() public {
        _publish(_m(400, 0, 0, 0, 0, 0));
        Seat s = _openAgent(A, AG, -1000, 1000);
        arena.adoptMandate(AG);
        _step(W);
        _rebReverts(s, -800, 1200, Arena.MandateNotActive.selector);
        _step(N - W - 1);
        _rebReverts(s, -800, 1200, Arena.MandateNotActive.selector);
        _step(1);
        _reb(s, -800, 1200);
    }

    function test_editWithoutReadopt_locks() public {
        Seat s = _seat(_m(400, 0, 0, 0, 0, 0));
        _publish(_m(3000, 0, 0, 0, 0, 0));
        _rebReverts(s, -2000, 2000, Arena.MandateChanged.selector);
        arena.adoptMandate(AG);
        _rebReverts(s, -2000, 2000, Arena.MandateNotActive.selector);
        _step(N);
        _rebReverts(s, -1000, 1000, MandateLib.WidthTooSmall.selector);
        _reb(s, -2000, 2000);
    }

    function test_nonWriter_cannotEdit() public {
        vm.prank(A);
        res.setWriter(NODE, KEY, A);
        vm.prank(B);
        vm.expectRevert(MockDataResolver.NotWriter.selector);
        res.setData(NODE, KEY, abi.encode(_m(0, 0, 0, 0, 0, 0)));
        vm.prank(A);
        res.setData(NODE, KEY, abi.encode(_m(400, 0, 0, 0, 0, 0)));
        assertEq(res.data(NODE, KEY), abi.encode(_m(400, 0, 0, 0, 0, 0)));
    }

    function test_readsMandate_throughResolve() public {
        Seat s = _seat(_m(400, 0, 0, 0, 0, 0));
        bytes memory call = abi.encodeCall(IDataResolver.data, (NODE, KEY));
        vm.expectCall(address(res), abi.encodeCall(IExtendedResolver.resolve, (NAME, call)), 1);
        _reb(s, -800, 1200);
    }

    function test_noMandate_noCall() public {
        _publish(_m(5000, 0, 0, 0, 0, 0));
        Seat s = _openAgent(A, AG, -1000, 1000);
        _step(W);
        vm.expectCall(address(res), abi.encodeWithSelector(IExtendedResolver.resolve.selector), 0);
        _reb(s, -800, 1200);
        assertEq(s.tickLower(), -800);
    }

    function test_emptyMandate_noLimits() public {
        arena.adoptMandate(AG);
        (bytes32 h,) = arena.mandateOf(AG);
        assertEq(h, keccak256(""));
        _step(N);
        Seat s = _openAgent(A, AG, -1000, 1000);
        _reb(s, 3000, 9000);
        (,, uint32 n) = arena.usageOf(address(s));
        assertEq(n, 0);
        _publish(_m(400, 0, 0, 0, 0, 0));
        _step(W);
        _rebReverts(s, 3000, 9000, Arena.MandateChanged.selector);
    }

    function test_anonymousSeat_unaffected() public {
        _seat(_m(5000, 6000, 10, 1, 10 * W, 0));
        Seat s = _open(A, -1000, 1000);
        _step(W);
        vm.expectCall(address(res), abi.encodeWithSelector(IExtendedResolver.resolve.selector), 0);
        _reb(s, 3000, 3300);
        assertEq(s.tickLower(), 3000);
    }

    function test_followsAgent_toNewSeat() public {
        Seat s = _seat(_m(0, 0, 200, 0, 0, 0));
        vm.prank(A);
        arena.closeSeat(address(s));
        Seat t = _openAgent(A, AG, -3000, 3000);
        _step(W);
        _rebReverts(t, -2000, 4000, MandateLib.ShiftTooFar.selector);
        _reb(t, -2800, 3200);
    }

    function test_cannotLoosenSeat() public {
        Seat s = _seat(_m(1, 0, 0, 0, 1, 0));
        _rebReverts(s, -40, 40, Seat.SeatTooNarrow.selector);
        _reb(s, -800, 1200);
        _step(1);
        vm.prank(A);
        vm.expectPartialRevert(Seat.RebalanceTooSoon.selector);
        arena.rebalanceSeat(address(s), -1000, 1000, none, none);
    }

    function test_crownCloseWithdraw_ignoreResolver() public {
        Seat s = _seat(_m(400, 0, 0, 0, 0, 0));
        _publish(_m(3000, 0, 0, 0, 0, 0));
        vm.expectCall(address(res), abi.encodeWithSelector(IExtendedResolver.resolve.selector), 0);
        arena.crown(address(s), none);
        vm.startPrank(A);
        arena.abdicate(none);
        arena.closeSeat(address(s));
        s.withdraw(s.balanceOf(A), A);
        vm.stopPrank();
        assertEq(s.totalSupply(), 0);
    }
}
