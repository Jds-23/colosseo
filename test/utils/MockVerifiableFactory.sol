// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {IVerifiableFactory} from "../../src/interfaces/IENSv2.sol";

contract MockVerifiableFactory is IVerifiableFactory {
    event ProxyDeployed(address indexed sender, address indexed proxyAddress, uint256 salt, address implementation);

    function deployProxy(address implementation, uint256 salt, bytes calldata data) external returns (address proxy) {
        proxy = LibClone.cloneDeterministic(implementation, keccak256(abi.encode(msg.sender, salt)));
        (bool ok, bytes memory r) = proxy.call(data);
        if (!ok) {
            assembly {
                revert(add(r, 32), mload(r))
            }
        }
        emit ProxyDeployed(msg.sender, proxy, salt, implementation);
    }
}
