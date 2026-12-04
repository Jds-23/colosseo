// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Seat} from "./Seat.sol";
import {VaultMath} from "./libraries/VaultMath.sol";
import {ScoreMath} from "./libraries/ScoreMath.sol";

interface IValued {
    function totalValue() external view returns (uint256);
}

contract Scorer {
    error AlreadyInitialized();
    error NotArena();

    struct Book {
        int256 i;
        uint64 ts;
        uint256 fee;
        uint256 perL;
        uint256 lvr;
        uint256 cost;
        uint256 feeG;
        uint256 perLG;
        uint256 lvrG;
    }

    struct Snap {
        uint64 ts;
        int192 i;
    }

    ColosseoHook public immutable hook;

    address public arena;
    PoolId public id;
    IValued public crownVault;
    uint256 public seatSize;
    uint32 public slot;
    uint32 public window;
    uint32 public ringSize;
    bool internal initialized;

    mapping(address => Book) public books;
    mapping(address => mapping(uint256 => Snap)) public snaps;

    constructor(ColosseoHook _hook) {
        hook = _hook;
        initialized = true;
    }

    function initialize(
        address _arena,
        PoolId _id,
        IValued _crownVault,
        uint256 _seatSize,
        uint32 _slot,
        uint32 _window
    ) external {
        if (initialized) revert AlreadyInitialized();
        initialized = true;
        arena = _arena;
        id = _id;
        crownVault = _crownVault;
        seatSize = _seatSize;
        slot = _slot;
        window = _window;
        ringSize = _window / _slot + 2;
    }

    function poke(address seat) public {
        Book memory b = books[seat];
        if (b.ts == block.timestamp) return;
        Seat s = Seat(seat);
        uint128 l = s.liquidity();
        if (l == 0) return;
        b = b.ts == 0 ? _read(s) : _accrue(b, s, l);
        b.ts = uint64(block.timestamp);
        books[seat] = b;
        _write(seat, b.i);
    }

    function resync(address seat) external {
        if (msg.sender != arena) revert NotArena();
        Book memory b = books[seat];
        if (b.ts == 0) return;
        _readRange(b, Seat(seat));
        books[seat] = b;
    }

    function scoreN(address seat, address other) external view returns (int256 sSeat, int256 sOther, bool ok) {
        uint256 w = window;
        if (block.timestamp < w) return (0, 0, false);
        uint256 end = block.timestamp - w;
        uint256 k = end / slot;
        uint256 r = ringSize;
        for (uint256 j; j < r && j <= k; j++) {
            Snap memory p = snaps[seat][(k - j) % r];
            if (!_valid(p, k - j, end)) continue;
            if (other == address(0)) return (books[seat].i - p.i, 0, true);
            Snap memory q = snaps[other][(k - j) % r];
            if (!_valid(q, k - j, end)) continue;
            return (books[seat].i - p.i, books[other].i - q.i, true);
        }
    }

    function _valid(Snap memory p, uint256 k, uint256 end) internal view returns (bool) {
        return p.ts != 0 && p.ts <= end && p.ts / slot == k;
    }

    function _write(address seat, int256 i) internal {
        uint256 k = block.timestamp / slot;
        Snap storage p = snaps[seat][k % ringSize];
        if (p.ts != 0 && p.ts / slot == k) return;
        p.ts = uint64(block.timestamp);
        p.i = int192(i);
    }

    function _readRange(Book memory b, Seat s) internal view {
        int24 lo = s.tickLower();
        int24 hi = s.tickUpper();
        b.fee = hook.rawFeeInside(id, lo, hi);
        b.perL = hook.rawFeePerLInside(id, lo, hi);
        (b.lvr,) = hook.lvrGrowthInside(id, lo, hi);
    }

    function _read(Seat s) internal view returns (Book memory b) {
        _readRange(b, s);
        (,,, b.cost) = s.idx();
        (b.feeG, b.perLG) = hook.rawFee(id);
        (b.lvrG,) = hook.growth(id);
    }

    function _accrue(Book memory b, Seat s, uint128 l) internal view returns (Book memory a) {
        a = _read(s);
        uint256 v = crownVault.totalValue();
        uint256 value = s.totalValue();
        (uint160 sHat,) = hook.closeState(id);
        uint128 lB = VaultMath.fullRangeLiquidity(value, sHat);
        int256 netSeat;
        int256 netBench;
        unchecked {
            netSeat = ScoreMath.net(
                ScoreMath.feesCf(a.fee - b.fee, a.perL - b.perL, l, _x(l, v)),
                FullMath.mulDivRoundingUp(l, a.lvr - b.lvr, FixedPoint128.Q128),
                FullMath.mulDivRoundingUp(a.cost - b.cost, s.totalSupply(), FixedPoint128.Q128)
            );
            netBench = ScoreMath.net(
                ScoreMath.feesCf(a.feeG - b.feeG, a.perLG - b.perLG, lB, _x(lB, v)),
                FullMath.mulDivRoundingUp(lB, a.lvrG - b.lvrG, FixedPoint128.Q128),
                0
            );
        }
        a.i = b.i + ScoreMath.step(netSeat, netBench, value);
    }

    function _x(uint128 l, uint256 v) internal view returns (uint128) {
        uint256 x = FullMath.mulDiv(l, v, seatSize);
        return x > type(uint128).max ? type(uint128).max : uint128(x);
    }
}
