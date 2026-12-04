// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LvrMath} from "../../src/libraries/LvrMath.sol";

library MeterRef {
    struct Path {
        uint32 window;
        uint32 t0;
        int24 initTick;
        uint256[] segStart;
        int24[] segTick;
    }

    struct Expected {
        uint256 lvr;
        uint64 secs;
        uint256 lvrIn;
        uint64 secsIn;
        int40 lastMean;
    }

    function init(Path storage p, uint32 window, uint32 t0, int24 initTick) internal {
        p.window = window;
        p.t0 = t0;
        p.initTick = initTick;
        p.segStart.push((t0 / window) * window);
        p.segTick.push(initTick);
    }

    function push(Path storage p, uint256 ts, int24 tick) internal {
        p.segStart.push(ts);
        p.segTick.push(tick);
    }

    function windowMeanQ8(Path storage p, uint256 k) internal view returns (int40) {
        uint256 W = p.window;
        uint256 a = k * W;
        uint256 b = a + W;
        int256 acc;
        for (uint256 i; i < p.segStart.length; i++) {
            uint256 s = p.segStart[i] > a ? p.segStart[i] : a;
            uint256 e = i + 1 < p.segStart.length ? p.segStart[i + 1] : type(uint256).max;
            if (e > b) e = b;
            if (e > s) acc += int256(p.segTick[i]) * int256(e - s);
        }
        return int40(LvrMath.floorDiv(acc * 256, int256(W)));
    }

    function expected(Path storage p, uint256 nowTs, int24 lo, int24 hi) internal view returns (Expected memory x) {
        uint256 W = p.window;
        uint256 kLast = nowTs / W;
        int40 prev = int40(p.initTick) * 256;
        for (uint256 k = p.t0 / W; k < kLast; k++) {
            int40 m = windowMeanQ8(p, k);
            uint256 inc = LvrMath.windowIncrement(prev, m, LvrMath.sqrtAtMeanUp(prev), LvrMath.sqrtAtMeanUp(m));
            unchecked {
                x.lvr += inc;
            }
            x.secs += uint64(W);
            int24 tp = LvrMath.floorTick(prev);
            if (tp >= lo && tp < hi) {
                unchecked {
                    x.lvrIn += inc;
                }
                x.secsIn += uint64(W);
            }
            prev = m;
        }
        x.lastMean = prev;
    }
}
