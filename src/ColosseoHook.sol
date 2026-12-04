// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {LvrMath} from "./libraries/LvrMath.sol";

contract ColosseoHook is IHooks {
    using PoolIdLibrary for PoolKey;

    error NotPoolManager();
    error HookNotImplemented();
    error UnsupportedFee(uint24 fee);
    error BadTimeParams();
    error NotAdmin();

    event FeeWindowSet(uint24 indexed fee, uint16 window);

    uint32 public immutable WINDOW_LOW_FEE;
    uint32 public immutable WINDOW_HIGH_FEE;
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

    mapping(PoolId => Meter) public meter;
    mapping(PoolId => Close) public closeState;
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

    function beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, int128)
    {
        return (IHooks.afterSwap.selector, 0);
    }

    function getMeter(PoolId id) external view returns (Meter memory) {
        return meter[id];
    }

    function minHold(uint256 W) public view returns (uint256) {
        return 2 * W > MIN_HOLD_FLOOR ? 2 * W : MIN_HOLD_FLOOR;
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
