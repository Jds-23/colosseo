// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";

import {Accountant, IVaultState} from "../../src/Accountant.sol";

contract MockVault is IVaultState {
    Accountant public immutable accountant;
    uint16 public immutable perfBps;

    uint128 public liquidity;
    int24 public tickLower;
    int24 public tickUpper;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    bytes32 public positionKey;
    uint256 public lvrInsideSnapX128;
    uint64 public secondsInsideSnap;
    uint256 public totalValue;
    address public curator;

    constructor(Accountant impl, PoolId id, uint16 perf) {
        perfBps = perf;
        accountant = Accountant(LibClone.clone(address(impl), abi.encodePacked(address(this), id, perf)));
    }

    function idx() external pure returns (uint256, uint256, uint256, uint256) {}

    function deposit(address lp, uint256 x0, uint256 y0, uint160 s, uint256 shares) external returns (uint128 lF) {
        uint256 shOld = balanceOf[lp];
        balanceOf[lp] += shares;
        totalSupply += shares;
        lF = accountant.onDeposit(lp, x0, y0, s, shOld);
    }
}
