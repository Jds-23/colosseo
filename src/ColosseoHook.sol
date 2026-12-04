// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";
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

    error NotPoolManager();
    error HookNotImplemented();
    error UnsupportedFee(uint24 fee);
    error BadTimeParams();
    error NotAdmin();

    event WindowClosed(PoolId indexed id, uint32 windowId, int40 meanQ8, uint256 lvrIncrementX128);
    event FeeWindowSet(uint24 indexed fee, uint16 window);

    uint32 public immutable WINDOW_LOW_FEE;
    uint32 public immutable WINDOW_HIGH_FEE;
    uint256 public constant RATE_N_LOW = 144;
    uint256 public constant RATE_N_HIGH = 24;
    uint32 public immutable MIN_HOLD_FLOOR;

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

    struct Growth {
        uint256 lvrGlobalX128;
        uint64 secondsGlobal;
    }

    struct Bench {
        uint256 phiGX128;
        uint256 fg0LastX128;
        uint256 fg1LastX128;
    }

    mapping(PoolId => Meter) public meter;
    mapping(PoolId => Bench) public bench;
    mapping(PoolId => Close) public closeState;
    mapping(PoolId => Growth) public growth;
    mapping(uint24 => uint16) public feeWindow;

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

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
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

    function beforeSwap(address, PoolKey calldata key, SwapParams calldata, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        _touch(key);
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, int128)
    {
        return (IHooks.afterSwap.selector, 0);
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
            _close(id, m.windowId, m.lastMeanQ8, meanQ8, W);
            uint32 skipped = w - m.windowId - 1;
            if (skipped > 0) {
                int40 tickQ8 = int40(tick) * 256;
                _close(id, m.windowId + 1, meanQ8, tickQ8, W);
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

    function _close(PoolId id, uint32 windowId, int40 prevQ8, int40 newQ8, uint32 W) internal {
        Close memory c = closeState[id];
        uint160 sNew = LvrMath.sqrtAtMeanUp(newQ8);
        uint256 inc = LvrMath.windowIncrement(prevQ8, newQ8, c.lastMeanSqrtPX96, sNew);

        Growth storage g = growth[id];
        unchecked {
            g.lvrGlobalX128 += inc;
        }
        g.secondsGlobal += W;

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
