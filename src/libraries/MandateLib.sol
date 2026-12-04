// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

struct Mandate {
    int24 minWidth;
    int24 maxWidth;
    int24 maxTickShift;
    uint8 maxRebalancesPerEpoch;
    uint32 minRebalanceInterval;
    uint32 epochLength;
}

struct Usage {
    uint64 epochStart;
    uint64 last;
    uint32 count;
}

library MandateLib {
    error WidthTooSmall();
    error WidthTooLarge();
    error ShiftTooFar();
    error TooManyRebalances();
    error MandateTooSoon();

    function decode(bytes memory data) internal pure returns (Mandate memory) {
        return abi.decode(data, (Mandate));
    }

    function check(Mandate memory m, Usage memory u, int24 curLo, int24 curHi, int24 lo, int24 hi)
        internal
        view
        returns (Usage memory)
    {
        int256 w = int256(hi) - lo;
        if (m.minWidth != 0 && w < m.minWidth) revert WidthTooSmall();
        if (m.maxWidth != 0 && w > m.maxWidth) revert WidthTooLarge();
        if (m.maxTickShift != 0) {
            int256 d = (int256(lo) + hi) / 2 - (int256(curLo) + curHi) / 2;
            if (d < 0) d = -d;
            if (d > m.maxTickShift) revert ShiftTooFar();
        }
        if (m.minRebalanceInterval != 0 && u.last != 0 && block.timestamp < u.last + m.minRebalanceInterval) {
            revert MandateTooSoon();
        }
        if (m.epochLength != 0 && block.timestamp >= u.epochStart + m.epochLength) {
            u.epochStart = uint64(block.timestamp);
            u.count = 0;
        }
        if (m.maxRebalancesPerEpoch != 0 && u.count >= m.maxRebalancesPerEpoch) revert TooManyRebalances();
        u.count++;
        u.last = uint64(block.timestamp);
        return u;
    }
}
