// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {DnsName} from "../src/libraries/DnsName.sol";

contract DnsNameHarness {
    function prepend(string memory label, bytes memory parent) external pure returns (bytes memory) {
        return DnsName.prepend(label, parent);
    }
}

contract DnsNameTest is Test {
    DnsNameHarness h = new DnsNameHarness();

    function test_prepend_encodes() public view {
        bytes memory eth = h.prepend("eth", hex"00");
        bytes memory name = h.prepend("kestrel", h.prepend("colosseo", eth));
        assertEq(name, abi.encodePacked(uint8(7), "kestrel", uint8(8), "colosseo", uint8(3), "eth", uint8(0)));
    }

    function test_namehash_matchesEns() public view {
        bytes memory name =
            h.prepend("kestrel", h.prepend("eth-usdc", h.prepend("colosseo", h.prepend("eth", hex"00"))));
        assertEq(DnsName.namehash(name), vm.ensNamehash("kestrel.eth-usdc.colosseo.eth"));
        assertEq(DnsName.namehash(hex"00"), bytes32(0));
    }

    function test_prepend_rejectsEmpty() public {
        vm.expectRevert(DnsName.BadLabel.selector);
        h.prepend("", hex"00");
    }
}
