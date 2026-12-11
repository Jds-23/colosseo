// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {LpRecords} from "../src/LpRecords.sol";
import {Label} from "../src/libraries/Label.sol";

contract LpRecordsTest is Test {
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    string constant APPETITE = "colosseo.appetite";

    LpRecords lp;

    function setUp() public {
        lp = new LpRecords();
    }

    function _claim(address who, string memory label) internal {
        vm.prank(who);
        lp.claim(label);
    }

    function test_claim_mapsBothWays() public {
        vm.expectEmit(true, false, false, true, address(lp));
        emit LpRecords.Claimed(ALICE, "alice");
        _claim(ALICE, "alice");
        assertEq(lp.labelOf(ALICE), "alice");
        assertEq(lp.lpOf("alice"), ALICE);
        assertEq(lp.lpOf("bob"), address(0));
    }

    function test_lp_setsOwnAppetite() public {
        vm.expectEmit(true, false, false, true, address(lp));
        emit LpRecords.DataChanged(ALICE, APPETITE);
        vm.prank(ALICE);
        lp.setData(APPETITE, hex"beef");
        assertEq(lp.data(ALICE, APPETITE), hex"beef");
        assertEq(lp.data(BOB, APPETITE), "");
    }

    function test_lp_cannotSetOtherKeys_orOtherLp() public {
        vm.prank(ALICE);
        lp.setData(APPETITE, hex"01");
        vm.prank(BOB);
        lp.setData(APPETITE, hex"02");
        assertEq(lp.data(ALICE, APPETITE), hex"01");
        vm.prank(ALICE);
        vm.expectRevert(LpRecords.BadKey.selector);
        lp.setData("colosseo.mandate", hex"01");
    }

    function test_claim_revertsTwicePerLp() public {
        _claim(ALICE, "alice");
        vm.expectRevert(LpRecords.AlreadyClaimed.selector);
        vm.prank(ALICE);
        lp.claim("alice2");
    }

    function test_claim_revertsTakenLabel() public {
        _claim(ALICE, "alice");
        vm.expectRevert(LpRecords.LabelTaken.selector);
        vm.prank(BOB);
        lp.claim("alice");
    }

    function test_claim_revertsBadLabel() public {
        vm.expectRevert(Label.BadLabel.selector);
        vm.prank(ALICE);
        lp.claim("Alice.eth");
    }
}
