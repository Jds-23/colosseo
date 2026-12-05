// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";
import {SafeTransferLib} from "solmate/src/utils/SafeTransferLib.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {CrownVault} from "./CrownVault.sol";
import {Seat} from "./Seat.sol";
import {Scorer} from "./Scorer.sol";
import {IArenaNamer} from "./interfaces/IArenaNamer.sol";
import {IIdentityRegistry, IReputationRegistry} from "./interfaces/IERC8004.sol";
import {IDataResolver} from "./interfaces/IDataResolver.sol";
import {IExtendedResolver} from "./interfaces/IExtendedResolver.sol";
import {MandateLib, Mandate, Usage} from "./libraries/MandateLib.sol";

interface IRegistrarGate {
    function setRegistrar(address who, bool allowed) external;
}

contract Arena {
    using PoolIdLibrary for PoolKey;
    using SafeTransferLib for ERC20;

    error AlreadyInitialized();
    error NotCurator();
    error NotLeader();
    error IsLeader();
    error SeatsFull();
    error UnknownSeat();
    error TooYoung();
    error ReignTooYoung();
    error NoWindow();
    error MarginNotMet();
    error NotAgentOwner();
    error AgentSeated();
    error MandateChanged();
    error MandateNotActive();
    error LowGas();

    event SeatOpened(address indexed seat, address indexed curator, int24 tickLower, int24 tickUpper);
    event SeatClosed(address indexed seat);
    event SeatEvicted(address indexed seat);
    event Crowned(address indexed seat, address indexed curator);
    event Abdicated(address indexed seat);
    event AgentSeatOpened(address indexed seat, uint256 indexed agentId);
    event MandateAdopted(uint256 indexed agentId, bytes32 hash, uint64 activeAt);

    struct Params {
        uint256 seatSize;
        uint8 maxSeats;
        uint32 window;
        uint32 minAge;
        uint32 minReign;
        uint16 marginBps;
        int24 minHalfWidth;
        uint16 perfBps;
    }

    struct Pin {
        bytes32 hash;
        uint64 activeAt;
    }

    struct Tally {
        uint128 reigns;
        uint128 reignBlocks;
    }

    string public constant MANDATE_KEY = "colosseo.mandate";
    uint256 public constant NAMER_GAS = 2_000_000;
    uint256 public constant FEEDBACK_GAS = 1_500_000;

    IPoolManager public immutable poolManager;
    ColosseoHook public immutable hook;
    Seat public immutable seatImpl;
    IIdentityRegistry public immutable identity;
    IReputationRegistry public immutable reputation;

    PoolKey public key;
    PoolId public id;
    CrownVault public crownVault;
    IRegistrarGate public gate;
    Scorer public scorer;
    Params public params;
    IArenaNamer public namer;

    address[] public seats;
    mapping(address => uint64) public openedAt;
    address public leaderSeat;
    uint64 public reignStart;
    uint32 public reignBlock;
    mapping(address => uint256) public agentOf;
    mapping(address => bool) public isAgentSeat;
    mapping(uint256 => address) public seatOfAgent;
    mapping(uint256 => Pin) public mandateOf;
    mapping(address => Usage) public usageOf;
    mapping(uint256 => Tally) public tallyOf;

    constructor(
        IPoolManager _poolManager,
        ColosseoHook _hook,
        Seat _seatImpl,
        IIdentityRegistry _identity,
        IReputationRegistry _reputation
    ) {
        poolManager = _poolManager;
        hook = _hook;
        seatImpl = _seatImpl;
        identity = _identity;
        reputation = _reputation;
        gate = IRegistrarGate(address(this));
    }

    function initialize(
        PoolKey calldata _key,
        CrownVault _crownVault,
        IRegistrarGate _gate,
        Scorer _scorer,
        Params calldata _params,
        IArenaNamer _namer
    ) external {
        if (address(gate) != address(0)) revert AlreadyInitialized();
        key = _key;
        id = _key.toId();
        crownVault = _crownVault;
        gate = _gate;
        scorer = _scorer;
        params = _params;
        namer = _namer;
    }

    function seatSize() external view returns (uint256) {
        return params.seatSize;
    }

    function seatCount() external view returns (uint256) {
        return seats.length;
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC1155Received.selector;
    }

    function leader() public view returns (address) {
        address s = leaderSeat;
        return s == address(0) ? address(0) : Seat(s).curator();
    }

    function openSeat(int24 lo, int24 hi, uint256 amount0Max, uint256 amount1Max, uint256 minShares)
        external
        returns (address seat)
    {
        seat = _open(lo, hi, amount0Max, amount1Max, minShares);
    }

    function openAgentSeat(
        uint256 agentId,
        string calldata label,
        int24 lo,
        int24 hi,
        uint256 amount0Max,
        uint256 amount1Max,
        uint256 minShares
    ) external returns (address seat) {
        address wallet = identity.getAgentWallet(agentId);
        if (identity.ownerOf(agentId) != msg.sender && wallet != msg.sender) revert NotAgentOwner();
        if (seatOfAgent[agentId] != address(0)) revert AgentSeated();
        seat = _open(lo, hi, amount0Max, amount1Max, minShares);
        agentOf[seat] = agentId;
        isAgentSeat[seat] = true;
        seatOfAgent[agentId] = seat;
        namer.enter(agentId, label, wallet == address(0) ? msg.sender : wallet, seat);
        emit AgentSeatOpened(seat, agentId);
    }

    function _open(int24 lo, int24 hi, uint256 amount0Max, uint256 amount1Max, uint256 minShares)
        internal
        returns (address seat)
    {
        if (seats.length >= params.maxSeats) _evict();
        seat = LibClone.clone(address(seatImpl), _seatArgs(msg.sender));
        Seat(seat).initialize(lo, hi);
        gate.setRegistrar(seat, true);
        ERC20(Currency.unwrap(key.currency0)).safeTransferFrom(msg.sender, seat, amount0Max);
        ERC20(Currency.unwrap(key.currency1)).safeTransferFrom(msg.sender, seat, amount1Max);
        Seat(seat).fund(amount0Max, amount1Max, minShares);
        seats.push(seat);
        openedAt[seat] = uint64(block.timestamp);
        emit SeatOpened(seat, msg.sender, lo, hi);
    }

    function rebalanceSeat(
        address seat,
        int24 lo,
        int24 hi,
        SwapParams calldata seatSwap,
        SwapParams calldata vaultSwap
    ) external {
        _onlyCurator(seat);
        if (isAgentSeat[seat]) _checkMandate(agentOf[seat], seat, lo, hi);
        scorer.poke(seat);
        Seat(seat).rebalance(lo, hi, seatSwap);
        scorer.resync(seat);
        if (seat == leaderSeat) crownVault.rebalance(lo, hi, vaultSwap);
    }

    function adoptMandate(uint256 agentId) external {
        bytes32 h = keccak256(_mandateData(agentId));
        Pin storage p = mandateOf[agentId];
        if (p.activeAt != 0 && p.hash == h) return;
        uint64 at = uint64(block.timestamp + params.window);
        p.hash = h;
        p.activeAt = at;
        emit MandateAdopted(agentId, h, at);
    }

    function _checkMandate(uint256 agentId, address seat, int24 lo, int24 hi) internal {
        Pin memory p = mandateOf[agentId];
        if (p.activeAt == 0) return;
        bytes memory d = _mandateData(agentId);
        if (keccak256(d) != p.hash) revert MandateChanged();
        if (block.timestamp < p.activeAt) revert MandateNotActive();
        if (d.length == 0) return;
        usageOf[seat] = MandateLib.check(
            MandateLib.decode(d), usageOf[seat], Seat(seat).tickLower(), Seat(seat).tickUpper(), lo, hi
        );
    }

    function _mandateData(uint256 agentId) internal view returns (bytes memory) {
        IArenaNamer n = namer;
        bytes memory r = IExtendedResolver(n.resolverOf(agentId))
            .resolve(n.nameOf(agentId), abi.encodeCall(IDataResolver.data, (n.nodeOf(agentId), MANDATE_KEY)));
        return abi.decode(r, (bytes));
    }

    function closeSeat(address seat) external {
        _onlyCurator(seat);
        if (seat == leaderSeat) revert IsLeader();
        _remove(seat);
        if (isAgentSeat[seat]) _notify(abi.encodeCall(IArenaNamer.left, (agentOf[seat], "closed")));
        emit SeatClosed(seat);
    }

    function claimCrown(address seat, SwapParams calldata vaultSwap) external {
        if (openedAt[seat] == 0) revert UnknownSeat();
        address l = leaderSeat;
        if (seat == l) revert IsLeader();
        Params memory p = params;
        uint256 f = Seat(seat).fundedAt();
        if (Seat(seat).totalSupply() == 0 || block.timestamp - f < p.minAge) revert TooYoung();
        if (l != address(0) && block.timestamp - reignStart < p.minReign) revert ReignTooYoung();
        scorer.poke(seat);
        if (l != address(0)) scorer.poke(l);
        (int256 a, int256 b, bool ok) = scorer.scoreN(seat, l);
        if (!ok) revert NoWindow();
        if (a <= b + int256(uint256(p.marginBps)) * 1e14) revert MarginNotMet();
        _crown(seat, vaultSwap);
    }

    function _evict() internal {
        address victim;
        int256 low = type(int256).max;
        uint256 n = seats.length;
        for (uint256 i; i < n; i++) {
            address s = seats[i];
            if (s == leaderSeat) continue;
            if (Seat(s).totalSupply() == 0) {
                victim = s;
                break;
            }
            if (block.timestamp - Seat(s).fundedAt() < params.minAge) continue;
            scorer.poke(s);
            (int256 sc,, bool ok) = scorer.scoreN(s, address(0));
            if (!ok) sc = type(int256).min;
            if (sc < low) {
                low = sc;
                victim = s;
            }
        }
        if (victim == address(0)) revert SeatsFull();
        _remove(victim);
        if (isAgentSeat[victim]) {
            uint256 agentId = agentOf[victim];
            _notify(abi.encodeCall(IArenaNamer.left, (agentId, "evicted")));
            _feedback(agentId, -1, "evicted");
        }
        emit SeatEvicted(victim);
    }

    function _remove(address seat) internal {
        delete openedAt[seat];
        if (isAgentSeat[seat]) delete seatOfAgent[agentOf[seat]];
        uint256 last = seats.length - 1;
        for (uint256 i; i < last; i++) {
            if (seats[i] == seat) {
                seats[i] = seats[last];
                break;
            }
        }
        seats.pop();
    }

    function abdicate(SwapParams calldata vaultSwap) external {
        address s = leaderSeat;
        if (s == address(0) || msg.sender != Seat(s).curator()) revert NotLeader();
        if (isAgentSeat[s]) {
            _endReign(agentOf[s]);
            _notify(abi.encodeCall(IArenaNamer.abdicated, (agentOf[s])));
        }
        leaderSeat = address(0);
        reignStart = uint64(block.timestamp);
        reignBlock = uint32(block.number);
        crownVault.checkpoint(address(0));
        int24 ts = key.tickSpacing;
        crownVault.rebalance(TickMath.minUsableTick(ts), TickMath.maxUsableTick(ts), vaultSwap);
        emit Abdicated(s);
    }

    function _crown(address seat, SwapParams memory vaultSwap) internal {
        address c = Seat(seat).curator();
        address prev = leaderSeat;
        bool agent = isAgentSeat[seat];
        if (prev != address(0) && isAgentSeat[prev]) {
            _endReign(agentOf[prev]);
            if (!agent) _notify(abi.encodeCall(IArenaNamer.abdicated, (agentOf[prev])));
        }
        leaderSeat = seat;
        reignStart = uint64(block.timestamp);
        reignBlock = uint32(block.number);
        crownVault.checkpoint(c);
        crownVault.rebalance(Seat(seat).tickLower(), Seat(seat).tickUpper(), vaultSwap);
        if (agent) {
            uint256 agentId = agentOf[seat];
            tallyOf[agentId].reigns++;
            _notify(abi.encodeCall(IArenaNamer.crowned, (agentId)));
            _feedback(agentId, 1, "crowned");
        }
        emit Crowned(seat, c);
    }

    function sync(address seat) external {
        if (openedAt[seat] == 0) revert UnknownSeat();
        if (!isAgentSeat[seat]) return;
        scorer.poke(seat);
        (int256 sc,, bool ok) = scorer.scoreN(seat, address(0));
        if (!ok) revert NoWindow();
        uint256 agentId = agentOf[seat];
        Tally memory t = tallyOf[agentId];
        uint256 blocks = t.reignBlocks;
        if (seat == leaderSeat) blocks += block.number - reignBlock;
        _notify(abi.encodeCall(IArenaNamer.snapshot, (agentId, sc / 1e14, t.reigns, blocks)));
    }

    function _endReign(uint256 agentId) internal {
        uint256 n = block.number - reignBlock;
        tallyOf[agentId].reignBlocks += uint128(n);
        _feedback(agentId, int128(int256(n)), "reignBlocks");
    }

    function _feedback(uint256 agentId, int128 value, string memory tag) internal {
        _call(
            address(reputation),
            FEEDBACK_GAS,
            abi.encodeCall(IReputationRegistry.giveFeedback, (agentId, value, 0, tag, "", "", "", 0))
        );
    }

    function _notify(bytes memory data) internal {
        _call(address(namer), NAMER_GAS, data);
    }

    function _call(address to, uint256 cap, bytes memory data) internal {
        if (gasleft() < cap + cap / 63 + 10_000) revert LowGas();
        assembly ("memory-safe") {
            pop(call(cap, to, 0, add(data, 32), mload(data), 0, 0))
        }
    }

    function _onlyCurator(address seat) internal view {
        if (openedAt[seat] == 0) revert UnknownSeat();
        if (msg.sender != Seat(seat).curator()) revert NotCurator();
    }

    function _seatArgs(address curator) internal view returns (bytes memory) {
        PoolKey memory k = key;
        CrownVault v = crownVault;
        return abi.encodePacked(
            curator,
            id,
            Currency.unwrap(k.currency0),
            Currency.unwrap(k.currency1),
            k.fee,
            k.tickSpacing,
            uint16(0),
            v.MAX_REBAL_COST_BPS(),
            v.MAX_DRIFT_BPS()
        );
    }
}
