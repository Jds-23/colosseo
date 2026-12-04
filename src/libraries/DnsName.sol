// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

library DnsName {
    error BadLabel();

    function prepend(string memory label, bytes memory parent) internal pure returns (bytes memory) {
        uint256 n = bytes(label).length;
        if (n == 0 || n > 255) revert BadLabel();
        return abi.encodePacked(uint8(n), label, parent);
    }

    function namehash(bytes memory name) internal pure returns (bytes32) {
        return _namehash(name, 0);
    }

    function _namehash(bytes memory name, uint256 off) private pure returns (bytes32 h) {
        uint256 n = uint8(name[off]);
        if (n == 0) return bytes32(0);
        bytes32 lh;
        assembly {
            lh := keccak256(add(add(name, 33), off), n)
        }
        h = keccak256(abi.encode(_namehash(name, off + 1 + n), lh));
    }
}
