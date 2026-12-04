// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20} from "solmate/src/tokens/ERC20.sol";
import {SafeTransferLib} from "solmate/src/utils/SafeTransferLib.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IUnlockCallback} from "v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {Position} from "v4-core/src/libraries/Position.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "v4-core/src/libraries/FixedPoint128.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {BalanceDelta, toBalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {Currency, CurrencyLibrary} from "v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "v4-periphery/src/libraries/LiquidityAmounts.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {LibRLP} from "solady/utils/LibRLP.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Accountant} from "./Accountant.sol";
import {VaultMath} from "./libraries/VaultMath.sol";
import {Idx, VaultIdx} from "./libraries/VaultIdx.sol";
import {CloneArgs} from "./libraries/CloneArgs.sol";

contract Vault is ERC20, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using SafeTransferLib for ERC20;
    using CurrencyLibrary for Currency;

    error NotPoolManager();
    error NotCurator();
    error NonTransferable();
    error NativeUnsupported();
    error ZeroLiquidity();
    error ZeroShares();
    error Slippage();
    error InsufficientShares();
    error PerfTooHigh(uint16 perfBps);
    error RebalCapTooHigh(uint16 bps);
    error RebalCostTooHigh(uint256 cost, uint256 value);
    error DriftCapTooHigh();
    error Drift();
    error AlreadyInitialized();
    error BadPoolId();
    error NotVault();

    event Deposited(address indexed lp, uint256 amount0, uint256 amount1, uint256 shares, uint128 lF);
    event Withdrawn(address indexed lp, uint256 shares, uint256 amount0, uint256 amount1);
    event Rebalanced(int24 tickLower, int24 tickUpper, uint256 cost);
    event Migrated(
        address indexed lp, address indexed to, uint256 shares, uint256 amount0, uint256 amount1, uint256 sharesOut
    );
    event ExitFee(address indexed lp, uint256 fee0, uint256 fee1, int256 excess, int256 hodlPnl);

    uint8 internal constant DEPOSIT = 0;
    uint8 internal constant WITHDRAW = 1;
    uint8 internal constant REBALANCE = 2;
    uint8 internal constant EMERGENCY = 3;
    uint8 internal constant MIGRATE = 5;
    uint16 internal constant CAP_LIMIT = 1_000;
    uint16 public constant MAX_PERF_BPS = 3000;

    IPoolManager public immutable poolManager;
    ColosseoHook public immutable hook;
    Accountant public immutable accountantImpl;

    uint256 internal constant ARG_CURATOR = 0;
    uint256 internal constant ARG_ID = 20;
    uint256 internal constant ARG_C0 = 52;
    uint256 internal constant ARG_C1 = 72;
    uint256 internal constant ARG_FEE = 92;
    uint256 internal constant ARG_TICK_SPACING = 95;
    uint256 internal constant ARG_PERF = 98;
    uint256 internal constant ARG_REBAL_CAP = 100;
    uint256 internal constant ARG_DRIFT_CAP = 102;

    int24 public tickLower;
    int24 public tickUpper;
    uint256 public idle0;
    uint256 public idle1;

    Idx public idx;
    uint256 public lvrInsideSnapX128;
    uint64 public secondsInsideSnap;

    bool internal initialized;

    constructor(IPoolManager _poolManager, ColosseoHook _hook, Accountant _accountantImpl)
        ERC20("Colosseo vault share", "COLV", 18)
    {
        poolManager = _poolManager;
        hook = _hook;
        accountantImpl = _accountantImpl;
        initialized = true;
    }

    function initialize(int24 _tickLower, int24 _tickUpper) public virtual {
        if (initialized) revert AlreadyInitialized();
        initialized = true;
        if (_c0().isAddressZero()) revert NativeUnsupported();
        if (PoolId.unwrap(_key().toId()) != PoolId.unwrap(id())) revert BadPoolId();
        uint16 perf = perfBps();
        if (perf > MAX_PERF_BPS) revert PerfTooHigh(perf);
        uint16 rebalCap = MAX_REBAL_COST_BPS();
        if (rebalCap > CAP_LIMIT) revert RebalCapTooHigh(rebalCap);
        if (MAX_DRIFT_BPS() > CAP_LIMIT) revert DriftCapTooHigh();
        tickLower = _tickLower;
        tickUpper = _tickUpper;
        name = "Colosseo vault share";
        symbol = "COLV";
        LibClone.clone(address(accountantImpl), abi.encodePacked(address(this), id(), perf));
    }

    function curator() public view virtual returns (address) {
        return CloneArgs.addr(ARG_CURATOR);
    }

    function id() public view returns (PoolId) {
        return PoolId.wrap(CloneArgs.word(ARG_ID));
    }

    function perfBps() public view returns (uint16) {
        return CloneArgs.u16(ARG_PERF);
    }

    function MAX_REBAL_COST_BPS() public view returns (uint16) {
        return CloneArgs.u16(ARG_REBAL_CAP);
    }

    function MAX_DRIFT_BPS() public view returns (uint16) {
        return CloneArgs.u16(ARG_DRIFT_CAP);
    }

    function accountant() public view returns (Accountant) {
        return Accountant(LibRLP.computeAddress(address(this), 1));
    }

    function _c0() internal view returns (Currency) {
        return Currency.wrap(CloneArgs.addr(ARG_C0));
    }

    function _c1() internal view returns (Currency) {
        return Currency.wrap(CloneArgs.addr(ARG_C1));
    }

    function DOMAIN_SEPARATOR() public view override returns (bytes32) {
        return computeDomainSeparator();
    }

    function transfer(address, uint256) public pure override returns (bool) {
        revert NonTransferable();
    }

    function transferFrom(address, address, uint256) public pure override returns (bool) {
        revert NonTransferable();
    }

    function deposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares)
        public
        virtual
        returns (uint256 shares)
    {
        shares = abi.decode(
            poolManager.unlock(abi.encode(DEPOSIT, abi.encode(msg.sender, amount0Max, amount1Max, minShares))),
            (uint256)
        );
    }

    function withdraw(uint256 shares, address to) public virtual returns (uint256 amount0, uint256 amount1) {
        (amount0, amount1) = abi.decode(
            poolManager.unlock(abi.encode(WITHDRAW, abi.encode(msg.sender, shares, to))), (uint256, uint256)
        );
    }

    function emergencyWithdraw(uint256 shares, address to) public virtual returns (uint256 amount0, uint256 amount1) {
        (amount0, amount1) = abi.decode(
            poolManager.unlock(abi.encode(EMERGENCY, abi.encode(msg.sender, shares, to))), (uint256, uint256)
        );
    }

    function migrate(uint256 shares, Vault to, uint256 minSharesOut) public virtual returns (uint256 sharesOut) {
        sharesOut = abi.decode(
            poolManager.unlock(abi.encode(MIGRATE, abi.encode(msg.sender, shares, to, minSharesOut))), (uint256)
        );
    }

    function migrateIn(address lp, uint256 amount0, uint256 amount1, uint256 minShares)
        external
        virtual
        returns (uint256 shares)
    {
        if (msg.sender == address(this) || !hook.registrar(msg.sender)) revert NotVault();
        if (PoolId.unwrap(Vault(msg.sender).id()) != PoolId.unwrap(id())) revert NotVault();
        _sync();
        return _migrateIn(lp, amount0, amount1, minShares);
    }

    function rebalance(int24 lo, int24 hi, SwapParams calldata swap) public virtual returns (uint256 cost) {
        _authRebalance();
        cost = abi.decode(poolManager.unlock(abi.encode(REBALANCE, abi.encode(lo, hi, swap))), (uint256));
    }

    function _authRebalance() internal view virtual {
        if (msg.sender != curator()) revert NotCurator();
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (uint8 action, bytes memory args) = abi.decode(data, (uint8, bytes));
        _sync();
        if (action == DEPOSIT) {
            (address lp, uint256 a0, uint256 a1, uint256 minShares) =
                abi.decode(args, (address, uint256, uint256, uint256));
            return abi.encode(_deposit(lp, lp, a0, a1, minShares));
        }
        if (action == REBALANCE) {
            (int24 lo, int24 hi, SwapParams memory sp) = abi.decode(args, (int24, int24, SwapParams));
            return abi.encode(_rebalance(lo, hi, sp));
        }
        if (action == WITHDRAW) {
            (address lp, uint256 shares, address to) = abi.decode(args, (address, uint256, address));
            (uint256 out0, uint256 out1) = _withdraw(lp, shares, to);
            return abi.encode(out0, out1);
        }
        if (action == EMERGENCY) {
            (address lp, uint256 shares, address to) = abi.decode(args, (address, uint256, address));
            (uint256 out0, uint256 out1) = _emergencyWithdraw(lp, shares, to);
            return abi.encode(out0, out1);
        }
        if (action == MIGRATE) {
            (address lp, uint256 shares, Vault to, uint256 minSharesOut) =
                abi.decode(args, (address, uint256, Vault, uint256));
            return abi.encode(_migrateOut(lp, shares, to, minSharesOut));
        }
        return _unlockOther(action, args);
    }

    function _unlockOther(uint8, bytes memory) internal virtual returns (bytes memory) {
        revert();
    }

    function _key() internal view returns (PoolKey memory) {
        return PoolKey(_c0(), _c1(), CloneArgs.u24(ARG_FEE), CloneArgs.i24(ARG_TICK_SPACING), IHooks(address(hook)));
    }

    function positionKey() public view returns (bytes32) {
        return Position.calculatePositionKey(address(this), tickLower, tickUpper, 0);
    }

    function liquidity() public view returns (uint128) {
        return poolManager.getPositionLiquidity(id(), positionKey());
    }

    function _modify(int256 delta) internal returns (BalanceDelta callerDelta, BalanceDelta fees) {
        PoolKey memory key = _key();
        hook.touch(key);
        (callerDelta, fees) = poolManager.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: tickLower, tickUpper: tickUpper, liquidityDelta: delta, salt: 0}), ""
        );
    }

    function _takeToIdle(BalanceDelta d) internal {
        if (d.amount0() > 0) {
            uint256 a = uint256(int256(d.amount0()));
            poolManager.take(_c0(), address(this), a);
            idle0 += a;
        }
        if (d.amount1() > 0) {
            uint256 a = uint256(int256(d.amount1()));
            poolManager.take(_c1(), address(this), a);
            idle1 += a;
        }
    }

    function _pay(Currency c, address from, uint256 amount) internal {
        if (amount == 0) return;
        poolManager.sync(c);
        if (from == address(this)) ERC20(Currency.unwrap(c)).safeTransfer(address(poolManager), amount);
        else ERC20(Currency.unwrap(c)).safeTransferFrom(from, address(poolManager), amount);
        poolManager.settle();
    }

    function _sHat() internal view returns (uint160 s) {
        (s,) = hook.closeState(id());
    }

    function _requireNoDrift(uint160 h) internal view returns (uint160 s) {
        (s,,,) = poolManager.getSlot0(id());
        uint256 d = s > h ? s - h : h - s;
        if (d > h || FullMath.mulDivRoundingUp(d, uint256(s) + h, h) * 10_000 > uint256(MAX_DRIFT_BPS()) * h) {
            revert Drift();
        }
    }

    function _vaultValue(uint160 s) internal view returns (uint256) {
        return VaultMath.positionValue(liquidity(), tickLower, tickUpper, s) + VaultMath.value0(idle0, s, false) + idle1;
    }

    function _sync() internal {
        uint128 l = liquidity();
        if (l == 0) return;
        (BalanceDelta d,) = _modify(0);
        _takeToIdle(d);
        uint256 fv = VaultMath.value0(uint256(int256(d.amount0())), _sHat(), false) + uint256(int256(d.amount1()));
        (uint256 lvrIn, uint64 secIn) = hook.lvrGrowthInside(id(), tickLower, tickUpper);
        Idx memory x = idx;
        unchecked {
            VaultIdx.accrue(x, fv, lvrIn - lvrInsideSnapX128, secIn - secondsInsideSnap, l, totalSupply);
        }
        idx = x;
        lvrInsideSnapX128 = lvrIn;
        secondsInsideSnap = secIn;
    }

    function _snapRange() internal {
        (lvrInsideSnapX128, secondsInsideSnap) = hook.lvrGrowthInside(id(), tickLower, tickUpper);
    }

    function _deposit(address lp, address from, uint256 a0Max, uint256 a1Max, uint256 minShares)
        internal
        returns (uint256 shares)
    {
        uint160 s = _sHat();
        _requireNoDrift(s);
        uint256 vBefore = _vaultValue(s);
        (uint256 x0, uint256 y0) = _addLiquidity(from, a0Max, a1Max);
        uint256 v = VaultMath.value0(x0, s, false) + y0;
        shares = totalSupply == 0 ? v : FullMath.mulDiv(v, totalSupply, vBefore);
        if (shares == 0) revert ZeroShares();
        if (shares < minShares) revert Slippage();
        _mint(lp, shares);
        _book(lp, x0, y0, s, shares);
    }

    function _book(address lp, uint256 x0, uint256 y0, uint160 s, uint256 shares) internal {
        uint128 lF = accountant().onDeposit(lp, x0, y0, s, balanceOf[lp] - shares);
        emit Deposited(lp, x0, y0, shares, lF);
    }

    function _addLiquidity(address from, uint256 a0Max, uint256 a1Max) internal returns (uint256 x0, uint256 y0) {
        bool wasLive = liquidity() > 0;
        (uint160 sqrtP,,,) = poolManager.getSlot0(id());
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP, TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickUpper), a0Max, a1Max
        );
        if (l == 0) revert ZeroLiquidity();
        (BalanceDelta d, BalanceDelta f) = _modify(int256(uint256(l)));
        if (!wasLive) {
            hook.register(_key(), tickLower, tickUpper);
            _snapRange();
        }
        x0 = uint256(-int256(d.amount0() - f.amount0()));
        y0 = uint256(-int256(d.amount1() - f.amount1()));
        if (from == address(this)) {
            idle0 -= x0;
            idle1 -= y0;
        }
        _pay(_c0(), from, x0);
        _pay(_c1(), from, y0);
        _takeToIdle(f);
    }

    function _rebalance(int24 lo, int24 hi, SwapParams memory sp) internal returns (uint256 cost) {
        uint256 v = _vaultValue(_sHat());
        uint128 l = liquidity();
        if (l > 0) {
            (BalanceDelta d,) = _modify(-int256(uint256(l)));
            _takeToIdle(d);
            hook.deregister(_key(), tickLower, tickUpper);
        }
        if (sp.amountSpecified != 0) cost = _swap(sp);
        if (cost * 10_000 > v * MAX_REBAL_COST_BPS()) revert RebalCostTooHigh(cost, v);
        tickLower = lo;
        tickUpper = hi;
        if (idle0 > 0 || idle1 > 0) _addLiquidity(address(this), idle0, idle1);
        if (cost > 0) {
            unchecked {
                idx.cost += FullMath.mulDivRoundingUp(cost, FixedPoint128.Q128, totalSupply);
            }
        }
        emit Rebalanced(lo, hi, cost);
    }

    function _swap(SwapParams memory sp) internal returns (uint256 cost) {
        BalanceDelta d = poolManager.swap(_key(), sp, "");
        uint160 s = _sHat();
        uint256 paid;
        uint256 recv;
        if (d.amount0() < 0) {
            uint256 a = uint256(-int256(d.amount0()));
            idle0 -= a;
            _pay(_c0(), address(this), a);
            paid = VaultMath.value0(a, s, true);
        }
        if (d.amount1() < 0) {
            uint256 a = uint256(-int256(d.amount1()));
            idle1 -= a;
            _pay(_c1(), address(this), a);
            paid += a;
        }
        if (d.amount0() > 0) recv = VaultMath.value0(uint256(int256(d.amount0())), s, false);
        if (d.amount1() > 0) recv += uint256(int256(d.amount1()));
        _takeToIdle(d);
        if (paid > recv) cost = paid - recv;
    }

    function _withdraw(address lp, uint256 shares, address to) internal returns (uint256, uint256) {
        uint256 sharesBefore = _requireShares(lp, shares);
        uint160 sqrtPriceHat = _sHat();
        uint256 valueAtHat = _vaultValue(sqrtPriceHat);
        _requireNoDrift(sqrtPriceHat);
        (uint256 exitFee, int256 excess, int256 hodlPnl, Accountant.Cut[] memory cuts) =
            accountant().onWithdraw(lp, shares, sharesBefore, sqrtPriceHat, valueAtHat);
        return _settleExit(lp, shares, to, sqrtPriceHat, exitFee, excess, hodlPnl, cuts);
    }

    function _emergencyWithdraw(address lp, uint256 shares, address to) internal returns (uint256, uint256) {
        uint256 sharesBefore = _requireShares(lp, shares);
        uint160 sqrtPriceHat = _sHat();
        uint256 exitFee;
        int256 excess;
        int256 hodlPnl;
        Accountant.Cut[] memory cuts;
        {
            uint256 valueAtHat = _vaultValue(sqrtPriceHat);
            (uint160 sqrtPriceLive,,,) = poolManager.getSlot0(id());
            (exitFee, excess, hodlPnl, cuts) = accountant()
                .onEmergencyWithdraw(
                    lp, shares, sharesBefore, sqrtPriceHat, valueAtHat, sqrtPriceLive, _vaultValue(sqrtPriceLive)
                );
        }
        return _settleExit(lp, shares, to, sqrtPriceHat, exitFee, excess, hodlPnl, cuts);
    }

    function _requireShares(address lp, uint256 shares) internal view returns (uint256 sharesBefore) {
        sharesBefore = balanceOf[lp];
        if (shares == 0 || shares > sharesBefore) revert InsufficientShares();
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
    ) internal returns (uint256 out0, uint256 out1) {
        (out0, out1) = _redeem(shares);
        _burn(lp, shares);
        (uint256 fee0, uint256 fee1) = _chargeExitFee(exitFee, out0, out1, sqrtPriceHat, cuts);
        out0 -= fee0;
        out1 -= fee1;
        _send(out0, out1, to);
        emit ExitFee(lp, fee0, fee1, excess, hodlPnl);
        emit Withdrawn(lp, shares, out0, out1);
    }

    function _chargeExitFee(uint256 exitFee, uint256 out0, uint256 out1, uint160 s, Accountant.Cut[] memory)
        internal
        virtual
        returns (uint256 fee0, uint256 fee1)
    {
        (fee0, fee1) = VaultMath.splitFee(exitFee, out0, out1, s);
        _send(fee0, fee1, curator());
    }

    function _migrateOut(address lp, uint256 shares, Vault to, uint256 minSharesOut)
        internal
        returns (uint256 sharesOut)
    {
        uint256 out0;
        uint256 out1;
        {
            uint256 sharesBefore = _requireShares(lp, shares);
            uint160 s = _sHat();
            _requireNoDrift(s);
            (uint256 exitFee, int256 excess, int256 hodlPnl, Accountant.Cut[] memory cuts) =
                accountant().onWithdraw(lp, shares, sharesBefore, s, _vaultValue(s));
            uint256 fee0;
            uint256 fee1;
            (out0, out1, fee0, fee1) = _handOver(lp, shares, s, exitFee, cuts);
            emit ExitFee(lp, fee0, fee1, excess, hodlPnl);
        }
        if (out0 > 0) poolManager.mint(address(to), _c0().toId(), out0);
        if (out1 > 0) poolManager.mint(address(to), _c1().toId(), out1);
        sharesOut = to.migrateIn(lp, out0, out1, minSharesOut);
        emit Migrated(lp, address(to), shares, out0, out1, sharesOut);
    }

    function _handOver(address lp, uint256 shares, uint160 s, uint256 exitFee, Accountant.Cut[] memory cuts)
        internal
        returns (uint256 out0, uint256 out1, uint256 fee0, uint256 fee1)
    {
        uint256 i0;
        uint256 i1;
        (i0, i1, out0, out1) = _release(shares);
        _burn(lp, shares);
        (fee0, fee1) = VaultMath.splitFee(exitFee, out0, out1, s);
        if (fee0 > i0) poolManager.take(_c0(), address(this), fee0 - i0);
        if (fee1 > i1) poolManager.take(_c1(), address(this), fee1 - i1);
        (fee0, fee1) = _chargeExitFee(exitFee, out0, out1, s, cuts);
        if (i0 > fee0) _pay(_c0(), address(this), i0 - fee0);
        if (i1 > fee1) _pay(_c1(), address(this), i1 - fee1);
        out0 -= fee0;
        out1 -= fee1;
    }

    function _release(uint256 shares) internal returns (uint256 i0, uint256 i1, uint256 out0, uint256 out1) {
        uint256 supply = totalSupply;
        i0 = FullMath.mulDiv(idle0, shares, supply);
        i1 = FullMath.mulDiv(idle1, shares, supply);
        idle0 -= i0;
        idle1 -= i1;
        (out0, out1) = (i0, i1);
        uint128 l = liquidity();
        uint128 lRem = uint128(FullMath.mulDiv(l, shares, supply));
        if (lRem > 0) {
            (BalanceDelta d,) = _modify(-int256(uint256(lRem)));
            if (lRem == l) hook.deregister(_key(), tickLower, tickUpper);
            out0 += uint256(int256(d.amount0()));
            out1 += uint256(int256(d.amount1()));
        }
    }

    function _migrateIn(address lp, uint256 a0, uint256 a1, uint256 minShares) internal returns (uint256 shares) {
        uint160 s = _sHat();
        _requireNoDrift(s);
        (uint160 spot,,,) = poolManager.getSlot0(id());
        uint256 vHat = _vaultValue(s);
        uint256 vSpot = _vaultValue(spot);
        if (a0 > 0) poolManager.burn(address(this), _c0().toId(), a0);
        if (a1 > 0) poolManager.burn(address(this), _c1().toId(), a1);
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            spot, TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickUpper), a0, a1
        );
        uint256 x0;
        uint256 y0;
        if (l > 0) {
            bool wasLive = liquidity() > 0;
            (BalanceDelta d, BalanceDelta f) = _modify(int256(uint256(l)));
            if (!wasLive) {
                hook.register(_key(), tickLower, tickUpper);
                _snapRange();
            }
            x0 = uint256(-int256(d.amount0() - f.amount0()));
            y0 = uint256(-int256(d.amount1() - f.amount1()));
            _takeToIdle(f);
        }
        _takeToIdle(toBalanceDelta(int128(int256(a0 - x0)), int128(int256(a1 - y0))));
        shares = _migrationShares(x0, y0, a0 - x0, a1 - y0, s, vHat);
        uint256 atSpot = _migrationShares(x0, y0, a0 - x0, a1 - y0, spot, vSpot);
        if (atSpot < shares) shares = atSpot;
        if (shares == 0) revert ZeroShares();
        if (shares < minShares) revert Slippage();
        _mint(lp, shares);
        _book(lp, a0, a1, s, shares);
    }

    function _migrationShares(uint256 x0, uint256 y0, uint256 left0, uint256 left1, uint160 s, uint256 vBefore)
        internal
        view
        returns (uint256)
    {
        uint256 left = VaultMath.value0(left0, s, false) + left1;
        uint256 v = VaultMath.value0(x0, s, false) + y0 + FullMath.mulDiv(left, 1e6 - CloneArgs.u24(ARG_FEE), 1e6);
        return totalSupply == 0 ? v : FullMath.mulDiv(v, totalSupply, vBefore);
    }

    function _send(uint256 a0, uint256 a1, address to) internal {
        if (a0 > 0) ERC20(Currency.unwrap(_c0())).safeTransfer(to, a0);
        if (a1 > 0) ERC20(Currency.unwrap(_c1())).safeTransfer(to, a1);
    }

    function _redeem(uint256 shares) internal returns (uint256 out0, uint256 out1) {
        uint256 supply = totalSupply;
        uint128 l = liquidity();
        uint128 lRem = uint128(FullMath.mulDiv(l, shares, supply));
        out0 = FullMath.mulDiv(idle0, shares, supply);
        out1 = FullMath.mulDiv(idle1, shares, supply);
        if (lRem > 0) {
            (BalanceDelta d,) = _modify(-int256(uint256(lRem)));
            _takeToIdle(d);
            if (lRem == l) hook.deregister(_key(), tickLower, tickUpper);
            out0 += uint256(int256(d.amount0()));
            out1 += uint256(int256(d.amount1()));
        }
        idle0 -= out0;
        idle1 -= out1;
    }

    function totalValue() external view returns (uint256) {
        return _vaultValue(_sHat());
    }
}
