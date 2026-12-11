// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {LibClone} from "solady/utils/LibClone.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Arena, IRegistrarGate} from "./Arena.sol";
import {CrownVault} from "./CrownVault.sol";
import {FollowVault} from "./FollowVault.sol";
import {Scorer, IValued} from "./Scorer.sol";
import {ArenaRecords} from "./ArenaRecords.sol";
import {IIdentityRegistry, IReputationRegistry} from "./interfaces/IERC8004.sol";
import {Label} from "./libraries/Label.sol";

contract ArenaFactory is IRegistrarGate {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    error NotOwner();
    error NotArena();
    error BadImpl();
    error WrongHook();
    error PoolNotInitialized();
    error ArenaExists();
    error BadParams();
    error NoArena();
    error FollowVaultExists();
    error LabelTaken();

    event ArenaCreated(
        PoolId indexed id,
        address indexed arena,
        address crownVault,
        address scorer,
        address records,
        string label,
        Arena.Params params
    );
    event FollowVaultCreated(PoolId indexed id, uint256 indexed agentId, address vault);

    IPoolManager public immutable poolManager;
    ColosseoHook public immutable hook;
    Arena public immutable arenaImpl;
    CrownVault public immutable crownVaultImpl;
    FollowVault public immutable followVaultImpl;
    Scorer public immutable scorerImpl;
    address public immutable owner;
    IIdentityRegistry public immutable identity;
    IReputationRegistry public immutable reputation;
    ArenaRecords public immutable recordsImpl;

    mapping(PoolId => address) public arenaOf;
    mapping(address => bool) public isArena;
    mapping(PoolId => mapping(uint256 => address)) public followVaultOf;
    mapping(address => ArenaRecords) public recordsOf;
    mapping(address => string) public labelOf;
    mapping(string => address) public arenaByLabel;

    constructor(
        Arena _arenaImpl,
        CrownVault _crownVaultImpl,
        FollowVault _followVaultImpl,
        Scorer _scorerImpl,
        ArenaRecords _recordsImpl,
        IIdentityRegistry _identity,
        IReputationRegistry _reputation
    ) {
        ColosseoHook h = _arenaImpl.hook();
        if (
            h.admin() != address(this) || _crownVaultImpl.hook() != h || _followVaultImpl.hook() != h
                || _scorerImpl.hook() != h || _arenaImpl.identity() != _identity
                || _arenaImpl.reputation() != _reputation || _recordsImpl.arena() != address(_recordsImpl)
        ) revert BadImpl();
        poolManager = _arenaImpl.poolManager();
        hook = h;
        arenaImpl = _arenaImpl;
        crownVaultImpl = _crownVaultImpl;
        followVaultImpl = _followVaultImpl;
        scorerImpl = _scorerImpl;
        owner = msg.sender;
        identity = _identity;
        reputation = _reputation;
        recordsImpl = _recordsImpl;
    }

    function setFeeWindow(uint24 fee, uint16 window) external {
        if (msg.sender != owner) revert NotOwner();
        hook.setFeeWindow(fee, window);
    }

    function setRegistrar(address who, bool allowed) external {
        if (!isArena[msg.sender]) revert NotArena();
        hook.setRegistrar(who, allowed);
    }

    function createArena(
        PoolKey calldata key,
        Arena.Params calldata params,
        uint32 slot,
        uint16 maxRebalCostBps,
        uint16 maxDriftBps,
        string calldata label
    ) external returns (Arena arena, CrownVault crownVault, Scorer scorer) {
        _check(key, params, slot);
        Label.check(label);
        if (arenaByLabel[label] != address(0)) revert LabelTaken();
        (arena, crownVault, scorer) = _deploy(key, params, slot, maxRebalCostBps, maxDriftBps);
        _wire(key, params, label, arena, crownVault, scorer);
    }

    function createFollowVault(PoolId id, uint256 agentId) external returns (FollowVault vault) {
        address arena = arenaOf[id];
        if (arena == address(0)) revert NoArena();
        if (followVaultOf[id][agentId] != address(0)) revert FollowVaultExists();
        bytes memory args = LibClone.argsOnClone(address(Arena(arena).crownVault()));
        vault = FollowVault(LibClone.clone(address(followVaultImpl), abi.encodePacked(args, agentId)));
        (,,, int24 ts,) = Arena(arena).key();
        vault.initialize(TickMath.minUsableTick(ts), TickMath.maxUsableTick(ts));
        hook.setRegistrar(address(vault), true);
        followVaultOf[id][agentId] = address(vault);
        emit FollowVaultCreated(id, agentId, address(vault));
    }

    function _deploy(
        PoolKey calldata key,
        Arena.Params calldata params,
        uint32 slot,
        uint16 maxRebalCostBps,
        uint16 maxDriftBps
    ) internal returns (Arena arena, CrownVault crownVault, Scorer scorer) {
        arena = Arena(LibClone.clone(address(arenaImpl)));
        crownVault = CrownVault(
            LibClone.clone(
                address(crownVaultImpl), _vaultArgs(key, address(arena), params.perfBps, maxRebalCostBps, maxDriftBps)
            )
        );
        crownVault.initialize(TickMath.minUsableTick(key.tickSpacing), TickMath.maxUsableTick(key.tickSpacing));
        hook.setRegistrar(address(crownVault), true);
        scorer = Scorer(LibClone.clone(address(scorerImpl)));
        scorer.initialize(address(arena), key, IValued(address(crownVault)), params.seatSize, slot, params.window);
    }

    function _wire(
        PoolKey calldata key,
        Arena.Params calldata params,
        string calldata label,
        Arena arena,
        CrownVault crownVault,
        Scorer scorer
    ) internal {
        PoolId id = key.toId();
        ArenaRecords records = ArenaRecords(LibClone.clone(address(recordsImpl)));
        records.initialize(address(arena));
        arena.initialize(key, crownVault, this, scorer, params, records);
        arenaOf[id] = address(arena);
        isArena[address(arena)] = true;
        recordsOf[address(arena)] = records;
        labelOf[address(arena)] = label;
        arenaByLabel[label] = address(arena);
        emit ArenaCreated(id, address(arena), address(crownVault), address(scorer), address(records), label, params);
    }

    function _check(PoolKey calldata key, Arena.Params calldata params, uint32 slot) internal view returns (PoolId id) {
        if (address(key.hooks) != address(hook)) revert WrongHook();
        id = key.toId();
        (uint160 sqrtP,,,) = poolManager.getSlot0(id);
        if (sqrtP == 0) revert PoolNotInitialized();
        if (arenaOf[id] != address(0)) revert ArenaExists();
        if (params.maxSeats == 0 || slot == 0 || params.window < slot) revert BadParams();
    }

    function _vaultArgs(PoolKey calldata key, address arena, uint16 perfBps, uint16 maxRebalCostBps, uint16 maxDriftBps)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            arena,
            key.toId(),
            Currency.unwrap(key.currency0),
            Currency.unwrap(key.currency1),
            key.fee,
            key.tickSpacing,
            perfBps,
            maxRebalCostBps,
            maxDriftBps
        );
    }
}
