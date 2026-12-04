// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

library CloneArgs {
    uint256 internal constant START = 0x2d;

    function word(uint256 offset) internal view returns (bytes32 r) {
        assembly ("memory-safe") {
            extcodecopy(address(), 0x00, add(START, offset), 0x20)
            r := mload(0x00)
        }
    }

    function addr(uint256 offset) internal view returns (address) {
        return address(bytes20(word(offset)));
    }

    function u16(uint256 offset) internal view returns (uint16) {
        return uint16(bytes2(word(offset)));
    }

    function u24(uint256 offset) internal view returns (uint24) {
        return uint24(bytes3(word(offset)));
    }

    function i24(uint256 offset) internal view returns (int24) {
        return int24(uint24(bytes3(word(offset))));
    }
}
