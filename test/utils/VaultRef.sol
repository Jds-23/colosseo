// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";

import {ColosseoHook} from "../../src/ColosseoHook.sol";
import {LvrMath} from "../../src/libraries/LvrMath.sol";
import {VaultMath} from "../../src/libraries/VaultMath.sol";

library VaultRef {
    using StateLibrary for IPoolManager;

    uint256 internal constant H_DUST_DIV = 1_000_000;

    struct Ctx {
        IPoolManager manager;
        ColosseoHook hook;
        PoolId id;
        uint16 perfBps;
    }

    struct Lp {
        int24 lo;
        int24 hi;
        uint32 entryTs;
        uint128 l;
        uint128 lF;
        uint256 x0Dep;
        uint256 y0Dep;
        uint256 hwmCarry;
        uint256 fee0InSnap;
        uint256 fee1InSnap;
        uint256 lvrInSnap;
        uint64 secInSnap;
        uint256 phiFeeSnap;
        uint256 lvrGlobalSnap;
        uint256 vaultFeesAcc;
        uint256 vaultLvrAcc;
        uint256 vaultLsecAcc;
        uint256 benchmarkFeesAcc;
        uint256 benchmarkLvrAcc;
    }

    struct PnlSinceEntry {
        uint256 vaultFees;
        uint256 vaultLvr;
        uint256 benchmarkFees;
        uint256 benchmarkLvr;
    }

    struct Obs {
        uint256 fee0In;
        uint256 fee1In;
        uint256 lvrIn;
        uint64 secIn;
        uint256 phiFee;
        uint256 lvrGlobal;
        uint160 s;
    }

    function observe(Ctx memory c, int24 lo, int24 hi) internal view returns (Obs memory o) {
        (o.fee0In, o.fee1In) = c.manager.getFeeGrowthInside(c.id, lo, hi);
        (o.lvrIn, o.secIn) = c.hook.lvrGrowthInside(c.id, lo, hi);
        (o.lvrGlobal,) = c.hook.growth(c.id);
        unchecked {
            o.phiFee = c.hook.phiGNow(c.id) + o.lvrGlobal;
        }
        (o.s,) = c.hook.closeState(c.id);
    }

    function deposit(Lp storage p, Ctx memory c, int24 lo, int24 hi, uint128 dl, uint256 x0, uint256 y0) internal {
        if (p.entryTs == 0) {
            p.entryTs = uint32(block.timestamp);
            p.lo = lo;
            p.hi = hi;
            _snap(p, observe(c, lo, hi));
        } else {
            require(p.lo == lo && p.hi == hi, "VaultRef: one range");
            _merge(p, c);
        }
        uint160 s = _s(c);
        p.l += dl;
        p.x0Dep += x0;
        p.y0Dep += y0;
        p.lF += VaultMath.fullRangeLiquidity(VaultMath.value0(x0, s, true) + y0, s);
    }

    function _merge(Lp storage p, Ctx memory c) private {
        checkpoint(p, c);
        ColosseoHook.Meter memory mt = c.hook.getMeter(c.id);
        if (mt.lastTs - uint256(p.entryTs) < c.hook.minHold(mt.window)) return;
        if (p.benchmarkFeesAcc > p.benchmarkLvrAcc) p.hwmCarry += p.benchmarkFeesAcc - p.benchmarkLvrAcc;
        p.benchmarkFeesAcc = 0;
        p.benchmarkLvrAcc = 0;
    }

    function exitPart(Lp storage p, Ctx memory c, uint256 keep, uint256 all) internal {
        checkpoint(p, c);
        scale(p, keep, all);
        if (keep == 0) p.entryTs = 0;
    }

    function checkpoint(Lp storage p, Ctx memory c) internal {
        Lp memory m = p;
        Obs memory o = observe(c, m.lo, m.hi);
        _accrue(m, o);
        p.vaultFeesAcc = m.vaultFeesAcc;
        p.vaultLvrAcc = m.vaultLvrAcc;
        p.vaultLsecAcc = m.vaultLsecAcc;
        p.benchmarkFeesAcc = m.benchmarkFeesAcc;
        p.benchmarkLvrAcc = m.benchmarkLvrAcc;
        _snap(p, o);
    }

    function scale(Lp storage p, uint256 keep, uint256 all) internal {
        p.l = uint128(FullMath.mulDiv(p.l, keep, all));
        p.vaultFeesAcc = FullMath.mulDiv(p.vaultFeesAcc, keep, all);
        p.vaultLvrAcc = FullMath.mulDivRoundingUp(p.vaultLvrAcc, keep, all);
        p.vaultLsecAcc = FullMath.mulDivRoundingUp(p.vaultLsecAcc, keep, all);
        p.benchmarkFeesAcc = FullMath.mulDivRoundingUp(p.benchmarkFeesAcc, keep, all);
        p.benchmarkLvrAcc = FullMath.mulDivRoundingUp(p.benchmarkLvrAcc, keep, all);
        p.hwmCarry = FullMath.mulDivRoundingUp(p.hwmCarry, keep, all);
        p.x0Dep = FullMath.mulDivRoundingUp(p.x0Dep, keep, all);
        p.y0Dep = FullMath.mulDivRoundingUp(p.y0Dep, keep, all);
        p.lF = uint128(FullMath.mulDivRoundingUp(p.lF, keep, all));
    }

    function pnlSinceEntry(Lp storage p, Ctx memory c) internal view returns (PnlSinceEntry memory t) {
        Lp memory m = p;
        if (m.entryTs == 0) return t;
        Obs memory o = observe(c, m.lo, m.hi);
        _accrue(m, o);
        t.vaultFees = m.vaultFeesAcc;
        t.benchmarkFees = m.benchmarkFeesAcc;

        ColosseoHook.Meter memory mt = c.hook.getMeter(c.id);
        (, uint96 rate) = c.hook.closeState(c.id);
        uint256 W = mt.window;
        uint256 tau = mt.lastTs - uint256(mt.windowId) * W;
        uint256 hold = mt.lastTs - uint256(m.entryTs);
        int24 cur = LvrMath.floorTick(mt.lastMeanQ8);
        bool inRange = m.l > 0 && m.lo <= cur && cur < m.hi;

        if (hold < c.hook.minHold(W)) {
            uint256 ls = m.vaultLsecAcc;
            if (inRange) ls += uint256(m.l) * (tau + W / 2);
            if (ls > uint256(m.l) * hold) ls = uint256(m.l) * hold;
            t.vaultLvr = FullMath.mulDivRoundingUp(ls, VaultMath.expectedPerL(rate, 1, o.s), FixedPoint128.Q128);
            t.benchmarkLvr =
                FullMath.mulDivRoundingUp(m.lF, VaultMath.expectedPerL(rate, hold, o.s), FixedPoint128.Q128);
        } else {
            uint256 stub = VaultMath.stubPerL(mt.lastTick, mt.lastMeanQ8, tau, W, rate, o.s);
            t.vaultLvr = m.vaultLvrAcc + (inRange ? FullMath.mulDivRoundingUp(m.l, stub, FixedPoint128.Q128) : 0);
            t.benchmarkLvr = m.benchmarkLvrAcc + FullMath.mulDivRoundingUp(m.lF, stub, FixedPoint128.Q128);
        }
    }

    function net(Lp storage p, Ctx memory c) internal view returns (int256 netVault, int256 netBenchmark) {
        PnlSinceEntry memory t = pnlSinceEntry(p, c);
        netVault = int256(t.vaultFees) - int256(t.vaultLvr);
        netBenchmark = int256(t.benchmarkFees) - int256(t.benchmarkLvr);
    }

    function hodlPnl(Lp storage p, Ctx memory c) internal view returns (int256 h) {
        PnlSinceEntry memory t = pnlSinceEntry(p, c);
        h = _h(p, t, _s(c));
    }

    function exitFee(Lp storage p, Ctx memory c, uint128 lRem)
        internal
        view
        returns (uint256 fee, int256 excess, int256 h)
    {
        PnlSinceEntry memory t = pnlSinceEntry(p, c);
        int256 netBenchmark = int256(t.benchmarkFees) - int256(t.benchmarkLvr);
        excess = int256(t.vaultFees) - int256(t.vaultLvr) - (netBenchmark > 0 ? netBenchmark : int256(0));
        uint160 s = _s(c);
        h = _h(p, t, s);
        uint256 dep = VaultMath.value0(p.x0Dep, s, true) + p.y0Dep;
        fee = VaultMath.perfFee(excess, h, p.hwmCarry, c.perfBps, lRem, p.l, dep / H_DUST_DIV);
    }

    function _s(Ctx memory c) private view returns (uint160 s) {
        (s,) = c.hook.closeState(c.id);
    }

    function _h(Lp storage p, PnlSinceEntry memory t, uint160 s) private view returns (int256) {
        uint256 dep = VaultMath.value0(p.x0Dep, s, true) + p.y0Dep;
        return int256(VaultMath.positionValue(p.l, p.lo, p.hi, s) + t.vaultFees) - int256(dep);
    }

    function _accrue(Lp memory m, Obs memory o) private pure {
        unchecked {
            uint256 f0 = FullMath.mulDiv(o.fee0In - m.fee0InSnap, m.l, FixedPoint128.Q128);
            uint256 f1 = FullMath.mulDiv(o.fee1In - m.fee1InSnap, m.l, FixedPoint128.Q128);
            m.vaultFeesAcc += VaultMath.value0(f0, o.s, false) + f1;
            m.vaultLvrAcc += FullMath.mulDivRoundingUp(m.l, o.lvrIn - m.lvrInSnap, FixedPoint128.Q128);
            m.vaultLsecAcc += uint256(m.l) * uint64(o.secIn - m.secInSnap);
            m.benchmarkFeesAcc += FullMath.mulDivRoundingUp(m.lF, o.phiFee - m.phiFeeSnap, FixedPoint128.Q128);
            m.benchmarkLvrAcc += FullMath.mulDivRoundingUp(m.lF, o.lvrGlobal - m.lvrGlobalSnap, FixedPoint128.Q128);
        }
    }

    function _snap(Lp storage p, Obs memory o) private {
        p.fee0InSnap = o.fee0In;
        p.fee1InSnap = o.fee1In;
        p.lvrInSnap = o.lvrIn;
        p.secInSnap = o.secIn;
        p.phiFeeSnap = o.phiFee;
        p.lvrGlobalSnap = o.lvrGlobal;
    }
}
