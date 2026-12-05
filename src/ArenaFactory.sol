// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {LibString} from "solady/utils/LibString.sol";

import {ColosseoHook} from "./ColosseoHook.sol";
import {Arena, IRegistrarGate} from "./Arena.sol";
import {CrownVault} from "./CrownVault.sol";
import {FollowVault} from "./FollowVault.sol";
import {Scorer, IValued} from "./Scorer.sol";
import {ArenaNamer} from "./ArenaNamer.sol";
import {IIdentityRegistry, IReputationRegistry} from "./interfaces/IERC8004.sol";
import {
    IPermissionedRegistry,
    IUserRegistry,
    IPermissionedResolver,
    IVerifiableFactory,
    RoleGrant,
    EACRoles
} from "./interfaces/IENSv2.sol";
import {DnsName} from "./libraries/DnsName.sol";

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

    struct Ens {
        IPermissionedRegistry parent;
        IVerifiableFactory proxyFactory;
        address registryImpl;
        address resolverImpl;
        ArenaNamer namerImpl;
        bytes parentName;
        uint64 expiry;
        IIdentityRegistry identity;
        IReputationRegistry reputation;
    }

    event ArenaCreated(
        PoolId indexed id,
        address indexed arena,
        address crownVault,
        address scorer,
        address namer,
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
    IPermissionedRegistry public immutable parentRegistry;
    IVerifiableFactory public immutable proxyFactory;
    address public immutable registryImpl;
    address public immutable resolverImpl;
    ArenaNamer public immutable namerImpl;
    uint64 public immutable expiry;
    bytes public parentName;

    mapping(PoolId => address) public arenaOf;
    mapping(address => bool) public isArena;
    mapping(PoolId => mapping(uint256 => address)) public followVaultOf;
    mapping(address => ArenaNamer) public namerOf;

    constructor(
        Arena _arenaImpl,
        CrownVault _crownVaultImpl,
        FollowVault _followVaultImpl,
        Scorer _scorerImpl,
        Ens memory ens
    ) {
        ColosseoHook h = _arenaImpl.hook();
        if (
            h.admin() != address(this) || _crownVaultImpl.hook() != h || _followVaultImpl.hook() != h
                || _scorerImpl.hook() != h || _arenaImpl.identity() != ens.identity
                || _arenaImpl.reputation() != ens.reputation || ens.namerImpl.identity() != ens.identity
                || ens.namerImpl.factory() != ens.proxyFactory || ens.namerImpl.resolverImpl() != ens.resolverImpl
                || ens.namerImpl.expiry() != ens.expiry
        ) revert BadImpl();
        poolManager = _arenaImpl.poolManager();
        hook = h;
        arenaImpl = _arenaImpl;
        crownVaultImpl = _crownVaultImpl;
        followVaultImpl = _followVaultImpl;
        scorerImpl = _scorerImpl;
        owner = msg.sender;
        identity = ens.identity;
        reputation = ens.reputation;
        parentRegistry = ens.parent;
        proxyFactory = ens.proxyFactory;
        registryImpl = ens.registryImpl;
        resolverImpl = ens.resolverImpl;
        namerImpl = ens.namerImpl;
        parentName = ens.parentName;
        expiry = ens.expiry;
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
        DnsName.check(label);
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
        ArenaNamer namer = ArenaNamer(LibClone.clone(address(namerImpl)));
        {
            (address registry, address resolver) =
                _proxies(PoolId.unwrap(id), address(namer), address(arena), address(crownVault), address(scorer));
            _name(label, address(arena), namer, registry, resolver);
        }
        arena.initialize(key, crownVault, this, scorer, params, namer);
        arenaOf[id] = address(arena);
        isArena[address(arena)] = true;
        namerOf[address(arena)] = namer;
        emit ArenaCreated(id, address(arena), address(crownVault), address(scorer), address(namer), label, params);
    }

    function _proxies(bytes32 salt, address namer, address arena, address crownVault, address scorer)
        internal
        returns (address registry, address resolver)
    {
        RoleGrant[] memory g = new RoleGrant[](1);
        g[0] = RoleGrant(namer, EACRoles.ALL);
        registry = proxyFactory.deployProxy(
            registryImpl,
            uint256(keccak256(abi.encode(salt, "registry"))),
            abi.encodeCall(IUserRegistry.initialize, (g))
        );
        resolver = proxyFactory.deployProxy(
            resolverImpl,
            uint256(keccak256(abi.encode(salt, "resolver"))),
            abi.encodeCall(IPermissionedResolver.initialize, (g, _seed(salt, arena, crownVault, scorer)))
        );
    }

    function _name(string calldata label, address arena, ArenaNamer namer, address registry, address resolver)
        internal
    {
        parentRegistry.register(label, arena, registry, resolver, 0, expiry);
        namer.initialize(arena, IUserRegistry(registry), resolver, DnsName.prepend(label, parentName));
    }

    function _seed(bytes32 pool, address arena, address crownVault, address scorer)
        internal
        pure
        returns (bytes[] memory calls)
    {
        calls = new bytes[](4);
        calls[0] =
            abi.encodeCall(IPermissionedResolver.setText, (hex"00", "colosseo.arena", LibString.toHexString(arena)));
        calls[1] = abi.encodeCall(
            IPermissionedResolver.setText, (hex"00", "colosseo.pool", LibString.toHexString(uint256(pool), 32))
        );
        calls[2] =
            abi.encodeCall(IPermissionedResolver.setText, (hex"00", "colosseo.scorer", LibString.toHexString(scorer)));
        calls[3] = abi.encodeCall(IPermissionedResolver.setAddress, (hex"00", 60, abi.encodePacked(crownVault)));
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
