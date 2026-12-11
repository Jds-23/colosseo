// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

library Label {
    error BadLabel();

    function check(string memory label) internal pure {
        bytes memory b = bytes(label);
        uint256 n = b.length;
        if (n == 0 || n > 63) revert BadLabel();
        for (uint256 i; i < n; ++i) {
            bytes1 c = b[i];
            if (!((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "-")) revert BadLabel();
        }
    }
}
