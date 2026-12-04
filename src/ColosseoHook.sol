// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {TickBitmap} from "v4-core/src/libraries/TickBitmap.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";
import {ProtocolFeeLibrary} from "v4-core/src/libraries/ProtocolFeeLibrary.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {LvrMath} from "./libraries/LvrMath.sol";
import {BenchMath} from "./libraries/BenchMath.sol";

contract ColosseoHook is IHooks {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TickBitmap for mapping(int16 => uint256);
    using ProtocolFeeLibrary for uint24;

    error NotPoolManager();
    error HookNotImplemented();
    error UnsupportedFee(uint24 fee);
    error NotRegistered(int24 tick);
    error RangeNotRegistered(int24 tickLower, int24 tickUpper);
    error NotRegistrar();
    error TooNarrow();
    error BadTimeParams();
    error NotAdmin();

    event WindowClosed(PoolId indexed id, uint32 windowId, int40 meanQ8, uint256 lvrIncrementX128);
    event RangeRegistered(PoolId indexed id, int24 tickLower, int24 tickUpper);
    event RangeDeregistered(PoolId indexed id, int24 tickLower, int24 tickUpper);
    event FeeWindowSet(uint24 indexed fee, uint16 window);
    event RegistrarSet(address indexed registrar, bool allowed);

    uint32 public immutable WINDOW_LOW_FEE;
    uint32 public immutable WINDOW_HIGH_FEE;
    int24 public constant MIN_WIDTH = 200;
    uint256 public constant RATE_N_LOW = 144;
    uint256 public constant RATE_N_HIGH = 24;
    uint32 public immutable MIN_HOLD_FLOOR;
    bytes32 internal constant SWAP_START = keccak256("colosseo.swapStart");

    IPoolManager public immutable poolManager;
    address public immutable admin;

    struct Meter {
        uint40 lastBlock;
        uint32 lastTs;
        int24 lastTick;
        uint32 windowId;
        int56 cum;
        int40 lastMeanQ8;
        uint16 window;
    }

    struct Close {
        uint160 lastMeanSqrtPX96;
        uint96 rateX32;
    }

    struct TickOut {
        uint256 lvrOutsideX128;
        uint64 secondsOutside;
        uint32 refs;
        uint256 rawFeeOutside;
        uint256 rawFeePerLOutsideX128;
    }

    struct Growth {
        uint256 lvrGlobalX128;
        uint64 secondsGlobal;
    }

    struct Bench {
        uint256 phiGX128;
        uint256 fg0LastX128;
        uint256 fg1LastX128;
    }

    struct RawFee {
        uint256 rawFeeGlobal;
        uint256 rawFeePerLGlobalX128;
    }

    mapping(PoolId => Meter) public meter;
    mapping(PoolId => Bench) public bench;
    mapping(PoolId => Close) public closeState;
    mapping(PoolId => Growth) public growth;
    mapping(PoolId => RawFee) public rawFee;
    mapping(PoolId => mapping(int16 => uint256)) internal regBitmap;
    mapping(PoolId => mapping(int24 => TickOut)) public ticks;
    mapping(uint24 => uint16) public feeWindow;
    mapping(address => bool) public registrar;
    mapping(bytes32 => uint256) public rangeCount;

    constructor(IPoolManager _poolManager, uint32 windowLow, uint32 windowHigh, uint32 minHoldFloor, address _admin) {
        if (windowLow == 0 || windowLow > windowHigh || windowHigh > type(uint16).max || minHoldFloor == 0) {
            revert BadTimeParams();
        }
        poolManager = _poolManager;
        WINDOW_LOW_FEE = windowLow;
        WINDOW_HIGH_FEE = windowHigh;
        MIN_HOLD_FLOOR = minHoldFloor;
        admin = _admin;
        Hooks.validateHookPermissions(IHooks(address(this)), getHookPermissions());
    }

    function setFeeWindow(uint24 fee, uint16 window) external {
        if (msg.sender != admin) revert NotAdmin();
        if (fee > LPFeeLibrary.MAX_LP_FEE) revert UnsupportedFee(fee);
        feeWindow[fee] = window;
        emit FeeWindowSet(fee, window);
    }

    function setRegistrar(address who, bool allowed) external {
        if (msg.sender != admin) revert NotAdmin();
        registrar[who] = allowed;
        emit RegistrarSet(who, allowed);
    }

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        _;
    }

    modifier onlyRegistrar() {
        if (!registrar[msg.sender]) revert NotRegistrar();
        _;
    }

    function getHookPermissions() public pure returns (Hooks.Permissions memory p) {
        p.afterInitialize = true;
        p.beforeSwap = true;
        p.afterSwap = true;
    }

    function afterInitialize(address, PoolKey calldata key, uint160, int24 tick)
        external
        onlyPoolManager
        returns (bytes4)
    {
        uint24 fee = key.fee;
        if (LPFeeLibrary.isDynamicFee(fee)) revert UnsupportedFee(fee);
        uint32 w = feeWindow[fee];
        if (w == 0) {
            if (fee <= 500) w = WINDOW_LOW_FEE;
            else if (fee <= 3000) w = WINDOW_HIGH_FEE;
            else revert UnsupportedFee(fee);
        }

        PoolId id = key.toId();
        uint32 ts = uint32(block.timestamp);
        uint32 wid = ts / w;
        meter[id] = Meter({
            lastBlock: uint40(block.number),
            lastTs: ts,
            lastTick: tick,
            windowId: wid,
            cum: int56(tick) * int56(uint56(ts - wid * w)),
            lastMeanQ8: int40(tick) * 256,
            window: uint16(w)
        });
        closeState[id] = Close({lastMeanSqrtPX96: LvrMath.sqrtAtMeanUp(int40(tick) * 256), rateX32: 0});
        return IHooks.afterInitialize.selector;
    }

    function beforeSwap(address, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        _touch(key);
        PoolId id = key.toId();
        (, int24 tick,,) = poolManager.getSlot0(id);
        uint256 startTick = uint24(tick);
        uint256 fgIn = _feeGrowthIn(id, params.zeroForOne);
        bytes32 slot = _swapStartSlot(id);
        assembly ("memory-safe") {
            tstore(slot, startTick)
            tstore(add(slot, 1), fgIn)
        }
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function afterSwap(address, PoolKey calldata key, SwapParams calldata params, BalanceDelta delta, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, int128)
    {
        PoolId id = key.toId();
        bytes32 slot = _swapStartSlot(id);
        uint256 startTick;
        uint256 fgStart;
        assembly ("memory-safe") {
            startTick := tload(slot)
            fgStart := tload(add(slot, 1))
        }
        (, int24 tick, uint24 protocolFee,) = poolManager.getSlot0(id);
        uint256 fee = _lpFee(id, key.fee, params.zeroForOne, delta, protocolFee);
        if (fee != 0) _bookRawFee(id, params.zeroForOne, fee, fgStart);
        _crossRegistered(id, key.tickSpacing, int24(uint24(startTick)), tick, true);
        return (IHooks.afterSwap.selector, 0);
    }

    function _bookRawFee(PoolId id, bool zeroForOne, uint256 fee, uint256 fgStart) internal {
        uint256 dfg;
        unchecked {
            dfg = _feeGrowthIn(id, zeroForOne) - fgStart;
        }
        uint256 perL = _inToken1(id, zeroForOne, dfg);
        RawFee storage r = rawFee[id];
        unchecked {
            r.rawFeeGlobal += fee;
            r.rawFeePerLGlobalX128 += perL;
        }
    }

    function _swapStartSlot(PoolId id) internal pure returns (bytes32) {
        return keccak256(abi.encode(id, SWAP_START));
    }

    function _lpFee(PoolId id, uint24 lpFee, bool zeroForOne, BalanceDelta delta, uint24 protocolFee)
        internal
        view
        returns (uint256 fee)
    {
        int128 amt = zeroForOne ? delta.amount0() : delta.amount1();
        if (amt >= 0 || lpFee == 0) return 0;
        uint16 pf = zeroForOne ? protocolFee.getZeroForOneFee() : protocolFee.getOneForZeroFee();
        uint24 swapFee = ProtocolFeeLibrary.calculateSwapFee(pf, lpFee);
        fee = _inToken1(id, zeroForOne, uint256(uint128(-amt)) * (swapFee - pf) / ProtocolFeeLibrary.PIPS_DENOMINATOR);
    }

    function _inToken1(PoolId id, bool zeroForOne, uint256 x) internal view returns (uint256) {
        if (!zeroForOne || x == 0) return x;
        uint160 s = closeState[id].lastMeanSqrtPX96;
        return FullMath.mulDiv(FullMath.mulDiv(x, s, BenchMath.Q96), s, BenchMath.Q96);
    }

    function _feeGrowthIn(PoolId id, bool zeroForOne) internal view returns (uint256) {
        (uint256 fg0, uint256 fg1) = poolManager.getFeeGrowthGlobals(id);
        return zeroForOne ? fg0 : fg1;
    }

    function touch(PoolKey calldata key) external onlyRegistrar {
        _touch(key);
    }

    function register(PoolKey calldata key, int24 lo, int24 hi) external onlyRegistrar {
        _touch(key);
        if (hi - lo < MIN_WIDTH) revert TooNarrow();
        PoolId id = key.toId();
        rangeCount[_rangeKey(id, lo, hi)] += 1;
        _registerTick(id, lo, key.tickSpacing);
        _registerTick(id, hi, key.tickSpacing);
        emit RangeRegistered(id, lo, hi);
    }

    function deregister(PoolKey calldata key, int24 lo, int24 hi) external onlyRegistrar {
        _touch(key);
        PoolId id = key.toId();
        bytes32 rk = _rangeKey(id, lo, hi);
        if (rangeCount[rk] == 0) revert RangeNotRegistered(lo, hi);
        rangeCount[rk] -= 1;
        _deregisterTick(id, lo, key.tickSpacing);
        _deregisterTick(id, hi, key.tickSpacing);
        emit RangeDeregistered(id, lo, hi);
    }

    function _rangeKey(PoolId id, int24 lo, int24 hi) internal view returns (bytes32) {
        return keccak256(abi.encode(msg.sender, id, lo, hi));
    }

    function _touch(PoolKey calldata key) internal {
        PoolId id = key.toId();
        Meter memory m = meter[id];
        if (m.lastBlock == uint40(block.number)) return;

        (, int24 tick,,) = poolManager.getSlot0(id);
        uint32 ts = uint32(block.timestamp);
        uint32 W = uint32(m.window);
        uint32 w = ts / W;

        if (w == m.windowId) {
            m.cum += int56(tick) * int56(uint56(ts - m.lastTs));
        } else {
            uint32 end = (m.windowId + 1) * W;
            int56 cum = m.cum + int56(tick) * int56(uint56(end - m.lastTs));
            int40 meanQ8 = int40(LvrMath.floorDiv(int256(cum) * 256, int256(uint256(W))));
            _close(id, key.tickSpacing, m.windowId, m.lastMeanQ8, meanQ8, W);
            uint32 skipped = w - m.windowId - 1;
            if (skipped > 0) {
                int40 tickQ8 = int40(tick) * 256;
                _close(id, key.tickSpacing, m.windowId + 1, meanQ8, tickQ8, W);
                if (skipped > 1) growth[id].secondsGlobal += uint64(skipped - 1) * W;
                meanQ8 = tickQ8;
            }
            m.lastMeanQ8 = meanQ8;
            m.windowId = w;
            m.cum = int56(tick) * int56(uint56(ts - w * W));
        }
        m.lastTs = ts;
        m.lastTick = tick;
        m.lastBlock = uint40(block.number);
        meter[id] = m;
    }

    function _close(PoolId id, int24 tickSpacing, uint32 windowId, int40 prevQ8, int40 newQ8, uint32 W) internal {
        Close memory c = closeState[id];
        uint160 sNew = LvrMath.sqrtAtMeanUp(newQ8);
        uint256 inc = LvrMath.windowIncrement(prevQ8, newQ8, c.lastMeanSqrtPX96, sNew);

        Growth storage g = growth[id];
        unchecked {
            g.lvrGlobalX128 += inc;
        }
        g.secondsGlobal += W;

        _crossRegistered(id, tickSpacing, LvrMath.floorTick(prevQ8), LvrMath.floorTick(newQ8), false);

        Bench storage b = _accrueFees(id, c.lastMeanSqrtPX96);
        unchecked {
            b.phiGX128 -= inc;
        }

        c.rateX32 = _nextRate(c.rateX32, prevQ8, newQ8, W);
        c.lastMeanSqrtPX96 = sNew;
        closeState[id] = c;

        emit WindowClosed(id, windowId, newQ8, inc);
    }

    function _accrueFees(PoolId id, uint160 s) internal returns (Bench storage b) {
        b = bench[id];
        (uint256 fg0, uint256 fg1) = poolManager.getFeeGrowthGlobals(id);
        uint256 d0;
        uint256 d1;
        unchecked {
            d0 = fg0 - b.fg0LastX128;
            d1 = fg1 - b.fg1LastX128;
        }
        if (d0 == 0 && d1 == 0) return b;
        unchecked {
            b.phiGX128 += BenchMath.phiFeeIncrement(d0, d1, s);
        }
        b.fg0LastX128 = fg0;
        b.fg1LastX128 = fg1;
    }

    function _nextRate(uint96 rate, int40 prevQ8, int40 newQ8, uint32 W) internal view returns (uint96) {
        int256 d = int256(newQ8) - int256(prevQ8);
        uint256 x = (uint256(d * d) * 3 * (1 << 32)) / (2 * uint256(W) * (1 << 16));
        uint256 n = W <= WINDOW_LOW_FEE ? RATE_N_LOW : RATE_N_HIGH;
        uint256 r = uint256(rate);
        r = r - r / n + x / n;
        return r > type(uint96).max ? type(uint96).max : uint96(r);
    }

    function _crossRegistered(PoolId id, int24 tickSpacing, int24 tPrev, int24 tNew, bool fees) internal {
        if (tNew == tPrev) return;
        mapping(int16 => uint256) storage bm = regBitmap[id];
        if (tNew > tPrev) {
            int24 cur = tPrev;
            while (true) {
                (int24 next, bool init) = bm.nextInitializedTickWithinOneWord(cur, tickSpacing, false);
                if (next > tNew) break;
                if (init) _cross(id, next, fees);
                cur = next;
                if (cur >= TickMath.MAX_TICK) break;
            }
        } else {
            int24 cur = tPrev;
            while (true) {
                (int24 next, bool init) = bm.nextInitializedTickWithinOneWord(cur, tickSpacing, true);
                if (next <= tNew) break;
                if (init) _cross(id, next, fees);
                cur = next - 1;
                if (cur <= TickMath.MIN_TICK) break;
            }
        }
    }

    function _cross(PoolId id, int24 t, bool fees) internal {
        TickOut storage o = ticks[id][t];
        unchecked {
            if (fees) {
                RawFee memory f = rawFee[id];
                o.rawFeeOutside = f.rawFeeGlobal + 2 - o.rawFeeOutside;
                o.rawFeePerLOutsideX128 = f.rawFeePerLGlobalX128 + 2 - o.rawFeePerLOutsideX128;
            } else {
                Growth memory g = growth[id];
                o.lvrOutsideX128 = g.lvrGlobalX128 + 2 - o.lvrOutsideX128;
                o.secondsOutside = g.secondsGlobal - o.secondsOutside;
            }
        }
    }

    function _registerTick(PoolId id, int24 t, int24 tickSpacing) internal {
        TickOut storage o = ticks[id][t];
        if (o.refs == 0) {
            regBitmap[id].flipTick(t, tickSpacing);
            uint256 lvrOut;
            if (t <= LvrMath.floorTick(meter[id].lastMeanQ8)) {
                Growth memory g = growth[id];
                lvrOut = g.lvrGlobalX128;
                o.secondsOutside = g.secondsGlobal;
            }
            unchecked {
                o.lvrOutsideX128 = lvrOut + 1;
            }
            (, int24 tick,,) = poolManager.getSlot0(id);
            RawFee memory f;
            if (t <= tick) f = rawFee[id];
            unchecked {
                o.rawFeeOutside = f.rawFeeGlobal + 1;
                o.rawFeePerLOutsideX128 = f.rawFeePerLGlobalX128 + 1;
            }
        }
        o.refs += 1;
    }

    function _deregisterTick(PoolId id, int24 t, int24 tickSpacing) internal {
        TickOut storage o = ticks[id][t];
        o.refs -= 1;
        if (o.refs == 0) {
            regBitmap[id].flipTick(t, tickSpacing);
            delete ticks[id][t];
        }
    }

    function phiGNow(PoolId id) public view returns (uint256 phiG) {
        Bench memory b = bench[id];
        (uint256 fg0, uint256 fg1) = poolManager.getFeeGrowthGlobals(id);
        unchecked {
            phiG = b.phiGX128
                + BenchMath.phiFeeIncrement(fg0 - b.fg0LastX128, fg1 - b.fg1LastX128, closeState[id].lastMeanSqrtPX96);
        }
    }

    function getMeter(PoolId id) external view returns (Meter memory) {
        return meter[id];
    }

    function minHold(uint256 W) public view returns (uint256) {
        return 2 * W > MIN_HOLD_FLOOR ? 2 * W : MIN_HOLD_FLOOR;
    }

    function lvrGrowthInside(PoolId id, int24 lo, int24 hi)
        public
        view
        returns (uint256 lvrInsideX128, uint64 secondsInside)
    {
        TickOut memory a = ticks[id][lo];
        TickOut memory b = ticks[id][hi];
        if (a.refs == 0) revert NotRegistered(lo);
        if (b.refs == 0) revert NotRegistered(hi);
        int24 cur = LvrMath.floorTick(meter[id].lastMeanQ8);
        Growth memory g = growth[id];
        unchecked {
            if (cur < lo) {
                lvrInsideX128 = a.lvrOutsideX128 - b.lvrOutsideX128;
                secondsInside = a.secondsOutside - b.secondsOutside;
            } else if (cur >= hi) {
                lvrInsideX128 = b.lvrOutsideX128 - a.lvrOutsideX128;
                secondsInside = b.secondsOutside - a.secondsOutside;
            } else {
                lvrInsideX128 = g.lvrGlobalX128 - a.lvrOutsideX128 - b.lvrOutsideX128 + 2;
                secondsInside = g.secondsGlobal - a.secondsOutside - b.secondsOutside;
            }
        }
    }

    function rawFeeInside(PoolId id, int24 lo, int24 hi) external view returns (uint256) {
        (TickOut memory a, TickOut memory b, int24 cur) = _registeredPair(id, lo, hi);
        return _insideLive(cur, lo, hi, rawFee[id].rawFeeGlobal, a.rawFeeOutside, b.rawFeeOutside);
    }

    function rawFeePerLInside(PoolId id, int24 lo, int24 hi) external view returns (uint256) {
        (TickOut memory a, TickOut memory b, int24 cur) = _registeredPair(id, lo, hi);
        return
            _insideLive(cur, lo, hi, rawFee[id].rawFeePerLGlobalX128, a.rawFeePerLOutsideX128, b.rawFeePerLOutsideX128);
    }

    function _registeredPair(PoolId id, int24 lo, int24 hi)
        internal
        view
        returns (TickOut memory a, TickOut memory b, int24 cur)
    {
        a = ticks[id][lo];
        b = ticks[id][hi];
        if (a.refs == 0) revert NotRegistered(lo);
        if (b.refs == 0) revert NotRegistered(hi);
        (, cur,,) = poolManager.getSlot0(id);
    }

    function _insideLive(int24 cur, int24 lo, int24 hi, uint256 global, uint256 aOut, uint256 bOut)
        internal
        pure
        returns (uint256)
    {
        unchecked {
            if (cur < lo) return aOut - bOut;
            if (cur >= hi) return bOut - aOut;
            return global - aOut - bOut + 2;
        }
    }

    function meanTick(PoolId id) external view returns (int24) {
        return LvrMath.floorTick(meter[id].lastMeanQ8);
    }

    function beforeInitialize(address, PoolKey calldata, uint160) external pure returns (bytes4) {
        revert HookNotImplemented();
    }

    function beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert HookNotImplemented();
    }

    function afterAddLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert HookNotImplemented();
    }

    function beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert HookNotImplemented();
    }

    function afterRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert HookNotImplemented();
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert HookNotImplemented();
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert HookNotImplemented();
    }
}
