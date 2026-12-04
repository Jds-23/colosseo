// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {LvrMath} from "./libraries/LvrMath.sol";
import {VaultMath} from "./libraries/VaultMath.sol";
import {Reign, ReignMath} from "./libraries/ReignMath.sol";
import {Idx, VaultIdx} from "./libraries/VaultIdx.sol";
import {CloneArgs} from "./libraries/CloneArgs.sol";

interface IVaultState {
    function curator() external view returns (address);
    function idx() external view returns (uint256 fee, uint256 lvr, uint256 lsec, uint256 cost);
    function liquidity() external view returns (uint128);
    function tickLower() external view returns (int24);
    function tickUpper() external view returns (int24);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function positionKey() external view returns (bytes32);
    function lvrInsideSnapX128() external view returns (uint256);
    function secondsInsideSnap() external view returns (uint64);
    function totalValue() external view returns (uint256);
}

contract Accountant {
    using StateLibrary for IPoolManager;

    error NotVault();

    uint256 internal constant Q64 = 1 << 64;
    uint256 internal constant H_DUST_DIV = 1_000_000;

    IPoolManager public immutable poolManager;
    ColosseoHook public immutable hook;

    uint256 internal constant ARG_VAULT = 0;
    uint256 internal constant ARG_ID = 20;
    uint256 internal constant ARG_PERF = 52;

    struct Lp {
        uint32 entryTs;
        uint32 reign;
        uint128 lF;
        uint256 snapFee;
        uint256 snapLvr;
        uint256 snapLsec;
        uint256 snapCost;
        uint256 phiFeeSnapX128;
        uint256 lvrGlobalSnapX128;
        uint256 vaultFeesAcc;
        uint256 vaultLvrAcc;
        uint256 vaultLsecAcc;
        uint256 rebalanceCostAcc;
        uint256 benchmarkFeesAcc;
        uint256 benchmarkLvrAcc;
        uint256 hwmCarry;
        uint256 x0Dep;
        uint256 y0Dep;
    }

    struct Cut {
        address curator;
        uint256 amount;
    }

    mapping(address => Lp) internal lps;
    Reign[] public reigns;

    constructor(IPoolManager _poolManager, ColosseoHook _hook) {
        poolManager = _poolManager;
        hook = _hook;
    }

    function vault() public view returns (IVaultState) {
        return IVaultState(CloneArgs.addr(ARG_VAULT));
    }

    function id() public view returns (PoolId) {
        return PoolId.wrap(CloneArgs.word(ARG_ID));
    }

    function perfBps() public view returns (uint16) {
        return CloneArgs.u16(ARG_PERF);
    }

    modifier onlyVault() {
        if (msg.sender != address(vault())) revert NotVault();
        _;
    }

    function reignCount() external view returns (uint256) {
        return reigns.length;
    }

    function checkpoint(address curator) external onlyVault {
        Idx memory x = _idx();
        Bench memory b = _bench();
        reigns.push(Reign(curator, uint32(block.timestamp), x.fee, x.lvr, x.cost, b.phiFee, b.lvrGlobal));
    }

    function onDeposit(address lp, uint256 x0, uint256 y0, uint160 s, uint256 shOld)
        external
        onlyVault
        returns (uint128 lF)
    {
        Lp memory p = lps[lp];
        if (p.entryTs == 0) {
            p.entryTs = uint32(block.timestamp);
            p.reign = uint32(reigns.length);
            _checkpoint(p, _idx(), _bench(), 0);
        } else {
            _merge(p, shOld);
        }
        p.x0Dep += x0;
        p.y0Dep += y0;
        uint128 dl = VaultMath.fullRangeLiquidity(VaultMath.value0(x0, s, true) + y0, s);
        p.lF += dl;
        lps[lp] = p;
        return p.lF;
    }

    function onWithdraw(address lp, uint256 shares, uint256 sharesBefore, uint160 sqrtPriceHat, uint256 valueAtHat)
        external
        onlyVault
        returns (uint256 fee, int256 excess, int256 hodlPnl, Cut[] memory cuts)
    {
        (Lp memory p, Ctx memory c, PnlSinceEntry memory t) = _checkpointForExit(lp, sharesBefore);
        (fee, excess, hodlPnl) = _exitFeeAt(shares, sharesBefore, sqrtPriceHat, valueAtHat, p, c, t);
        cuts = _cuts(p, t, sharesBefore, fee);
        _closeOrShrinkAccount(lp, p, shares, sharesBefore);
    }

    function onEmergencyWithdraw(
        address lp,
        uint256 shares,
        uint256 sharesBefore,
        uint160 sqrtPriceHat,
        uint256 valueAtHat,
        uint160 sqrtPriceLive,
        uint256 valueAtLive
    ) external onlyVault returns (uint256 fee, int256 excess, int256 hodlPnl, Cut[] memory cuts) {
        Lp memory p;
        PnlSinceEntry memory t;
        {
            Ctx memory c;
            (p, c, t) = _checkpointForExit(lp, sharesBefore);
            (fee, excess, hodlPnl) = _exitFeeAt(shares, sharesBefore, sqrtPriceHat, valueAtHat, p, c, t);
            (uint256 feeLive,,) = _exitFeeAt(shares, sharesBefore, sqrtPriceLive, valueAtLive, p, c, t);
            if (feeLive > fee) {
                (fee, excess, hodlPnl) = _exitFeeAt(shares, sharesBefore, sqrtPriceLive, valueAtLive, p, c, t);
            }
        }
        cuts = _cuts(p, t, sharesBefore, fee);
        _closeOrShrinkAccount(lp, p, shares, sharesBefore);
    }

    function _checkpointForExit(address lp, uint256 sharesBefore)
        internal
        view
        returns (Lp memory p, Ctx memory c, PnlSinceEntry memory t)
    {
        p = lps[lp];
        _checkpoint(p, _idx(), _bench(), sharesBefore);
        c = _ctx();
        t = _pnlSinceEntry(p, c, sharesBefore);
    }

    function _closeOrShrinkAccount(address lp, Lp memory p, uint256 shares, uint256 sharesBefore) internal {
        if (shares == sharesBefore) {
            delete lps[lp];
        } else {
            _scale(p, sharesBefore - shares, sharesBefore);
            lps[lp] = p;
        }
    }

    function _cuts(Lp memory p, PnlSinceEntry memory t, uint256 sh, uint256 fee)
        internal
        view
        returns (Cut[] memory cuts)
    {
        if (fee == 0) return cuts;
        uint256 n = reigns.length;
        uint256 r = p.reign;
        int256[] memory e = new int256[](n - r + 1);
        cuts = new Cut[](n - r + 1);
        cuts[0].curator = r > 0 ? reigns[r - 1].curator : n > 0 ? address(0) : vault().curator();
        int256 rest = int256(t.vaultFees) - int256(t.vaultLvr) - int256(t.rebalanceCost) - int256(t.benchmarkFees)
            + int256(t.benchmarkLvr);
        if (n > r) {
            Reign memory a = reigns[r];
            for (uint256 k = r; k < n; k++) {
                Reign memory b = k + 1 < n ? reigns[k + 1] : _openEnd(p);
                e[k - r + 1] = ReignMath.excess(a, b, sh, p.lF);
                cuts[k - r + 1].curator = a.curator;
                a = b;
            }
            e[n - r] += int256(p.vaultLvrAcc) - int256(t.vaultLvr) - int256(p.benchmarkLvrAcc) + int256(t.benchmarkLvr);
            for (uint256 i = 1; i < e.length; i++) {
                rest -= e[i];
            }
        }
        e[0] = rest;
        uint256[] memory f = ReignMath.split(fee, e);
        for (uint256 i; i < f.length; i++) {
            cuts[i].amount = f[i];
        }
    }

    function _openEnd(Lp memory p) internal pure returns (Reign memory b) {
        b = Reign(address(0), 0, p.snapFee, p.snapLvr, p.snapCost, p.phiFeeSnapX128, p.lvrGlobalSnapX128);
    }

    struct Ctx {
        uint256 supply;
        uint128 l;
        int24 lo;
        int24 hi;
    }

    function _ctx() internal view returns (Ctx memory c) {
        c.supply = vault().totalSupply();
        c.l = vault().liquidity();
        c.lo = vault().tickLower();
        c.hi = vault().tickUpper();
    }

    function _idx() internal view returns (Idx memory x) {
        (x.fee, x.lvr, x.lsec, x.cost) = vault().idx();
    }

    function _sHat() internal view returns (uint160 s) {
        (s,) = hook.closeState(id());
    }

    function _idxNow(Ctx memory c) internal view returns (Idx memory x, uint256 fv) {
        x = _idx();
        if (c.l == 0) return (x, 0);
        (, uint256 f0Last, uint256 f1Last) = poolManager.getPositionInfo(id(), vault().positionKey());
        (uint256 f0, uint256 f1) = poolManager.getFeeGrowthInside(id(), c.lo, c.hi);
        unchecked {
            fv = VaultMath.value0(FullMath.mulDiv(f0 - f0Last, c.l, FixedPoint128.Q128), _sHat(), false)
                + FullMath.mulDiv(f1 - f1Last, c.l, FixedPoint128.Q128);
        }
        (uint256 lvrIn, uint64 secIn) = hook.lvrGrowthInside(id(), c.lo, c.hi);
        unchecked {
            lvrIn -= vault().lvrInsideSnapX128();
            secIn -= vault().secondsInsideSnap();
        }
        VaultIdx.accrue(x, fv, lvrIn, secIn, c.l, c.supply);
    }

    struct Bench {
        uint256 phiFee;
        uint256 lvrGlobal;
    }

    function _bench() internal view returns (Bench memory b) {
        (b.lvrGlobal,) = hook.growth(id());
        unchecked {
            b.phiFee = hook.phiGNow(id()) + b.lvrGlobal;
        }
    }

    function _checkpoint(Lp memory p, Idx memory x, Bench memory b, uint256 sh) internal pure {
        unchecked {
            p.vaultFeesAcc += FullMath.mulDiv(sh, x.fee - p.snapFee, FixedPoint128.Q128);
            p.vaultLvrAcc += FullMath.mulDivRoundingUp(sh, x.lvr - p.snapLvr, FixedPoint128.Q128);
            p.vaultLsecAcc += FullMath.mulDivRoundingUp(sh, x.lsec - p.snapLsec, Q64);
            p.rebalanceCostAcc += FullMath.mulDivRoundingUp(sh, x.cost - p.snapCost, FixedPoint128.Q128);
            p.benchmarkFeesAcc += FullMath.mulDivRoundingUp(p.lF, b.phiFee - p.phiFeeSnapX128, FixedPoint128.Q128);
            p.benchmarkLvrAcc += FullMath.mulDivRoundingUp(p.lF, b.lvrGlobal - p.lvrGlobalSnapX128, FixedPoint128.Q128);
        }
        p.snapFee = x.fee;
        p.snapLvr = x.lvr;
        p.snapLsec = x.lsec;
        p.snapCost = x.cost;
        p.phiFeeSnapX128 = b.phiFee;
        p.lvrGlobalSnapX128 = b.lvrGlobal;
    }

    struct Exit {
        uint256 W;
        uint256 tau;
        uint256 hold;
        bool inRange;
        int24 lastTick;
        int40 lastMeanQ8;
        uint96 rate;
        uint160 s;
    }

    function _exitState(Lp memory p, Ctx memory c) internal view returns (Exit memory e) {
        ColosseoHook.Meter memory m = hook.getMeter(id());
        (e.s, e.rate) = hook.closeState(id());
        e.W = m.window;
        e.tau = m.lastTs - uint256(m.windowId) * e.W;
        e.hold = m.lastTs - uint256(p.entryTs);
        e.lastTick = m.lastTick;
        e.lastMeanQ8 = m.lastMeanQ8;
        int24 cur = LvrMath.floorTick(m.lastMeanQ8);
        e.inRange = c.l > 0 && c.lo <= cur && cur < c.hi;
    }

    struct PnlSinceEntry {
        uint256 vaultFees;
        uint256 vaultLvr;
        uint256 rebalanceCost;
        uint256 benchmarkFees;
        uint256 benchmarkLvr;
    }

    function _pnlSinceEntry(Lp memory p, Ctx memory c, uint256 sh) internal view returns (PnlSinceEntry memory t) {
        Exit memory e = _exitState(p, c);
        uint256 lEff = c.supply == 0 ? 0 : FullMath.mulDiv(c.l, sh, c.supply);
        t.vaultFees = p.vaultFeesAcc;
        t.rebalanceCost = p.rebalanceCostAcc;
        t.benchmarkFees = p.benchmarkFeesAcc;
        if (e.hold < hook.minHold(e.W)) {
            uint256 ls = p.vaultLsecAcc;
            if (e.inRange) ls += lEff * (e.tau + e.W / 2);
            if (ls > lEff * e.hold) ls = lEff * e.hold;
            t.vaultLvr = FullMath.mulDivRoundingUp(ls, VaultMath.expectedPerL(e.rate, 1, e.s), FixedPoint128.Q128);
            t.benchmarkLvr =
                FullMath.mulDivRoundingUp(p.lF, VaultMath.expectedPerL(e.rate, e.hold, e.s), FixedPoint128.Q128);
        } else {
            uint256 stub = VaultMath.stubPerL(e.lastTick, e.lastMeanQ8, e.tau, e.W, e.rate, e.s);
            t.vaultLvr = p.vaultLvrAcc + (e.inRange ? FullMath.mulDivRoundingUp(lEff, stub, FixedPoint128.Q128) : 0);
            t.benchmarkLvr = p.benchmarkLvrAcc + FullMath.mulDivRoundingUp(p.lF, stub, FixedPoint128.Q128);
        }
    }

    function getLp(address lp) external view returns (Lp memory) {
        return lps[lp];
    }

    function pendingPnlSinceEntry(address lp) public view returns (PnlSinceEntry memory t) {
        Lp memory p = lps[lp];
        if (p.entryTs == 0) return t;
        uint256 sh = vault().balanceOf(lp);
        Ctx memory c = _ctx();
        (Idx memory x,) = _idxNow(c);
        _checkpoint(p, x, _bench(), sh);
        t = _pnlSinceEntry(p, c, sh);
    }

    function pendingNet(address lp) external view returns (int256 netVault, int256 netBenchmark) {
        PnlSinceEntry memory t = pendingPnlSinceEntry(lp);
        netVault = int256(t.vaultFees) - int256(t.vaultLvr) - int256(t.rebalanceCost);
        netBenchmark = int256(t.benchmarkFees) - int256(t.benchmarkLvr);
    }

    function _merge(Lp memory p, uint256 shOld) internal view {
        _checkpoint(p, _idx(), _bench(), shOld);
        ColosseoHook.Meter memory m = hook.getMeter(id());
        if (m.lastTs - uint256(p.entryTs) < hook.minHold(m.window)) return;
        if (p.benchmarkFeesAcc > p.benchmarkLvrAcc) p.hwmCarry += p.benchmarkFeesAcc - p.benchmarkLvrAcc;
        p.benchmarkFeesAcc = 0;
        p.benchmarkLvrAcc = 0;
    }

    function _exitFeeAt(
        uint256 shares,
        uint256 sharesBefore,
        uint160 sqrtPrice,
        uint256 vaultValue,
        Lp memory p,
        Ctx memory c,
        PnlSinceEntry memory t
    ) internal view returns (uint256 fee, int256 excess, int256 hodlPnl) {
        {
            int256 netBenchmark = int256(t.benchmarkFees) - int256(t.benchmarkLvr);
            excess = int256(t.vaultFees) - int256(t.vaultLvr) - int256(t.rebalanceCost)
                - (netBenchmark > 0 ? netBenchmark : int256(0));
        }
        uint256 dep = VaultMath.value0(p.x0Dep, sqrtPrice, true) + p.y0Dep;
        hodlPnl = int256(FullMath.mulDiv(vaultValue, sharesBefore, c.supply)) - int256(dep);
        fee = VaultMath.perfFee(
            excess, hodlPnl, p.hwmCarry, perfBps(), uint128(shares), uint128(sharesBefore), dep / H_DUST_DIV
        );
    }

    function previewExitFee(address lp, uint256 shares) external view returns (uint256 fee, int256 excess, int256 h) {
        Lp memory p = lps[lp];
        uint256 sh = vault().balanceOf(lp);
        if (p.entryTs == 0 || shares == 0 || shares > sh) return (0, 0, 0);
        Ctx memory c = _ctx();
        (Idx memory x, uint256 fv) = _idxNow(c);
        _checkpoint(p, x, _bench(), sh);
        PnlSinceEntry memory t = _pnlSinceEntry(p, c, sh);
        return _exitFeeAt(shares, sh, _sHat(), vault().totalValue() + fv, p, c, t);
    }

    function _scale(Lp memory p, uint256 keep, uint256 all) internal pure {
        p.vaultFeesAcc = FullMath.mulDiv(p.vaultFeesAcc, keep, all);
        p.vaultLvrAcc = FullMath.mulDivRoundingUp(p.vaultLvrAcc, keep, all);
        p.vaultLsecAcc = FullMath.mulDivRoundingUp(p.vaultLsecAcc, keep, all);
        p.rebalanceCostAcc = FullMath.mulDivRoundingUp(p.rebalanceCostAcc, keep, all);
        p.benchmarkFeesAcc = FullMath.mulDivRoundingUp(p.benchmarkFeesAcc, keep, all);
        p.benchmarkLvrAcc = FullMath.mulDivRoundingUp(p.benchmarkLvrAcc, keep, all);
        p.hwmCarry = FullMath.mulDivRoundingUp(p.hwmCarry, keep, all);
        p.x0Dep = FullMath.mulDivRoundingUp(p.x0Dep, keep, all);
        p.y0Dep = FullMath.mulDivRoundingUp(p.y0Dep, keep, all);
        p.lF = uint128(FullMath.mulDivRoundingUp(p.lF, keep, all));
    }
}
