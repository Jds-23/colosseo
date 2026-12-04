// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Accountant} from "./Accountant.sol";
import {Vault} from "./Vault.sol";
import {VaultMath} from "./libraries/VaultMath.sol";
import {CloneArgs} from "./libraries/CloneArgs.sol";

interface IArena {
    function leader() external view returns (address);
}

contract CrownVault is Vault {
    error NotArena();

    event FeesClaimed(address indexed curator, uint256 amount0, uint256 amount1);

    uint8 internal constant CHECKPOINT = 4;

    mapping(address => uint256) public pot0;
    mapping(address => uint256) public pot1;

    constructor(IPoolManager _poolManager, ColosseoHook _hook, Accountant _accountantImpl)
        Vault(_poolManager, _hook, _accountantImpl)
    {}

    function arena() public view returns (address) {
        return CloneArgs.addr(ARG_CURATOR);
    }

    function curator() public view virtual override returns (address) {
        return IArena(arena()).leader();
    }

    function checkpoint(address leader) external virtual {
        if (msg.sender != arena()) revert NotArena();
        poolManager.unlock(abi.encode(CHECKPOINT, abi.encode(leader)));
    }

    function claimFees() external returns (uint256 amount0, uint256 amount1) {
        amount0 = pot0[msg.sender];
        amount1 = pot1[msg.sender];
        pot0[msg.sender] = 0;
        pot1[msg.sender] = 0;
        _send(amount0, amount1, msg.sender);
        emit FeesClaimed(msg.sender, amount0, amount1);
    }

    function _authRebalance() internal view override {
        if (msg.sender != arena()) revert NotArena();
    }

    function _unlockOther(uint8 action, bytes memory args) internal override returns (bytes memory) {
        if (action != CHECKPOINT) revert();
        accountant().checkpoint(abi.decode(args, (address)));
        return "";
    }

    function _settleExit(
        address lp,
        uint256 shares,
        address to,
        uint160 sqrtPriceHat,
        uint256 exitFee,
        int256 excess,
        int256 hodlPnl,
        Accountant.Cut[] memory cuts
    ) internal override returns (uint256 out0, uint256 out1) {
        (out0, out1) = _redeem(shares);
        _burn(lp, shares);
        (uint256 fee0, uint256 fee1) = VaultMath.splitFee(exitFee, out0, out1, sqrtPriceHat);
        (fee0, fee1) = _credit(fee0, fee1, cuts);
        out0 -= fee0;
        out1 -= fee1;
        _send(out0, out1, to);
        emit ExitFee(lp, fee0, fee1, excess, hodlPnl);
        emit Withdrawn(lp, shares, out0, out1);
    }

    function _credit(uint256 fee0, uint256 fee1, Accountant.Cut[] memory cuts)
        internal
        returns (uint256 paid0, uint256 paid1)
    {
        uint256 total;
        for (uint256 i; i < cuts.length; i++) {
            total += cuts[i].amount;
        }
        for (uint256 i; i < cuts.length; i++) {
            address c = cuts[i].curator;
            uint256 w = cuts[i].amount;
            if (c == address(0) || w == 0) continue;
            uint256 a0 = FullMath.mulDiv(fee0, w, total);
            uint256 a1 = FullMath.mulDiv(fee1, w, total);
            pot0[c] += a0;
            pot1[c] += a1;
            paid0 += a0;
            paid1 += a1;
        }
    }
}
