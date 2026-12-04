// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LibString} from "solady/utils/LibString.sol";

import {
    IUserRegistry,
    IPermissionedResolver,
    IVerifiableFactory,
    RoleGrant,
    ResolverRoles,
    EACRoles
} from "./interfaces/IENSv2.sol";
import {IIdentityRegistry} from "./interfaces/IERC8004.sol";
import {IAgentDirectory} from "./interfaces/IAgentDirectory.sol";
import {DnsName} from "./libraries/DnsName.sol";

contract ArenaNamer is IAgentDirectory {
    error AlreadyInitialized();
    error NotArena();
    error NotEntered();
    error BadLabel();
    error LabelTaken();
    error LabelMismatch();

    event Entered(uint256 indexed agentId, string label, address resolver);
    event CrownMoved(address resolver);

    struct Agent {
        address resolver;
        address wallet;
        bytes32 labelHash;
        bytes32 node;
        bytes name;
    }

    bytes internal constant DEFAULT = hex"00";
    string internal constant CROWN = "crown";
    uint256 internal constant CROWN_ID = uint256(keccak256("crown"));
    string internal constant STATUS = "colosseo.status";
    string internal constant SEAT = "colosseo.seat";
    string internal constant MANDATE = "colosseo.mandate";

    address public arena;
    IUserRegistry public registry;
    IVerifiableFactory public factory;
    address public resolverImpl;
    address public vacantResolver;
    IIdentityRegistry public identity;
    uint64 public expiry;
    bool internal initialized;
    address public crownResolver;
    bytes public parentName;
    string public keyPrefix;

    mapping(uint256 => Agent) internal agents;
    mapping(bytes32 => bool) public labelTaken;

    constructor() {
        initialized = true;
    }

    function initialize(
        address _arena,
        IUserRegistry _registry,
        IVerifiableFactory _factory,
        address _resolverImpl,
        address _vacantResolver,
        IIdentityRegistry _identity,
        bytes calldata _parentName,
        uint64 _expiry
    ) external {
        if (initialized) revert AlreadyInitialized();
        initialized = true;
        arena = _arena;
        registry = _registry;
        factory = _factory;
        resolverImpl = _resolverImpl;
        vacantResolver = _vacantResolver;
        identity = _identity;
        parentName = _parentName;
        expiry = _expiry;
        crownResolver = _vacantResolver;
        keyPrefix = string.concat(
            "agent-registration[",
            LibString.toHexString(abi.encodePacked(hex"00010000", _chainRef(), uint8(20), _identity)),
            "]["
        );
        _registry.register(CROWN, address(this), address(0), _vacantResolver, 0, _expiry);
    }

    function ownerOf(uint256 agentId) external view returns (address) {
        return identity.ownerOf(agentId);
    }

    function resolverOf(uint256 agentId) external view returns (address) {
        return agents[agentId].resolver;
    }

    function nodeOf(uint256 agentId) external view returns (bytes32) {
        return agents[agentId].node;
    }

    function nameOf(uint256 agentId) external view returns (bytes memory) {
        return agents[agentId].name;
    }

    function walletOf(uint256 agentId) external view returns (address) {
        return agents[agentId].wallet;
    }

    function enter(uint256 agentId, string calldata label, address wallet, address seat) external {
        _onlyArena();
        Agent storage a = agents[agentId];
        bytes32 lh = keccak256(bytes(label));
        if (a.resolver == address(0)) {
            _first(agentId, label, lh, wallet, seat);
            return;
        }
        if (lh != a.labelHash) revert LabelMismatch();
        address r = a.resolver;
        _text(r, STATUS, "seated");
        _text(r, SEAT, LibString.toHexString(seat));
        address old = a.wallet;
        if (wallet == old) return;
        a.wallet = wallet;
        IPermissionedResolver(r).setAddress(DEFAULT, 60, abi.encodePacked(wallet));
        _roles(r, old, false);
        _roles(r, wallet, true);
    }

    function crowned(uint256 agentId) external {
        _onlyArena();
        address r = _resolver(agentId);
        address prev = crownResolver;
        if (prev == r) return;
        if (prev != vacantResolver) _text(prev, STATUS, "seated");
        _setCrown(r);
        _text(r, STATUS, "crowned");
    }

    function abdicated(uint256 agentId) external {
        _onlyArena();
        address r = _resolver(agentId);
        if (crownResolver == r) _setCrown(vacantResolver);
        _text(r, STATUS, "seated");
    }

    function left(uint256 agentId, string calldata status) external {
        _onlyArena();
        address r = _resolver(agentId);
        if (crownResolver == r) _setCrown(vacantResolver);
        _text(r, STATUS, status);
    }

    function snapshot(uint256 agentId, uint256 score, uint256 reigns, uint256 reignBlocks) external {
        _onlyArena();
        address r = _resolver(agentId);
        _text(r, "colosseo.score", LibString.toString(score));
        _text(r, "colosseo.reigns", LibString.toString(reigns));
        _text(r, "colosseo.reignBlocks", LibString.toString(reignBlocks));
        _text(r, "colosseo.scoredAt", LibString.toString(block.number));
    }

    function _first(uint256 agentId, string calldata label, bytes32 lh, address wallet, address seat) internal {
        _checkLabel(label, lh);
        labelTaken[lh] = true;
        bytes memory name = DnsName.prepend(label, parentName);
        RoleGrant[] memory g = new RoleGrant[](1);
        g[0] = RoleGrant(address(this), EACRoles.ALL);
        address r = factory.deployProxy(
            resolverImpl,
            agentId,
            abi.encodeCall(IPermissionedResolver.initialize, (g, _seed(agentId, name, wallet, seat)))
        );
        registry.register(label, identity.ownerOf(agentId), address(0), r, 0, expiry);
        _roles(r, wallet, true);
        agents[agentId] = Agent(r, wallet, lh, DnsName.namehash(name), name);
        emit Entered(agentId, label, r);
    }

    function _seed(uint256 agentId, bytes memory name, address wallet, address seat)
        internal
        view
        returns (bytes[] memory calls)
    {
        calls = new bytes[](7);
        calls[0] = abi.encodeCall(IPermissionedResolver.setText, (DEFAULT, STATUS, "seated"));
        calls[1] = abi.encodeCall(IPermissionedResolver.setText, (DEFAULT, SEAT, LibString.toHexString(seat)));
        calls[2] =
            abi.encodeCall(IPermissionedResolver.setText, (DEFAULT, "colosseo.arena", LibString.toHexString(arena)));
        calls[3] = abi.encodeCall(
            IPermissionedResolver.setText, (DEFAULT, string.concat(keyPrefix, LibString.toString(agentId), "]"), "1")
        );
        calls[4] = abi.encodeCall(IPermissionedResolver.setAddress, (DEFAULT, 60, abi.encodePacked(wallet)));
        calls[5] = abi.encodeCall(IPermissionedResolver.linkToRecord, (name, 1));
        calls[6] = abi.encodeCall(IPermissionedResolver.linkToRecord, (DnsName.prepend(CROWN, parentName), 1));
    }

    function _roles(address r, address account, bool grant) internal {
        string[4] memory keys = ["agent-context", "agent-endpoint[mcp]", "avatar", "description"];
        IPermissionedResolver res = IPermissionedResolver(r);
        for (uint256 i; i < 4; ++i) {
            if (grant) res.grantSetterRoles(abi.encodeCall(IPermissionedResolver.setText, ("", keys[i], "")), account);
            else res.revokeRoles(uint256(keccak256(bytes(keys[i]))), ResolverRoles.SET_TEXT, account);
        }
        if (grant) res.grantSetterRoles(abi.encodeCall(IPermissionedResolver.setData, ("", MANDATE, "")), account);
        else res.revokeRoles(uint256(keccak256(bytes(MANDATE))), ResolverRoles.SET_DATA, account);
    }

    function _checkLabel(string calldata label, bytes32 lh) internal view {
        bytes calldata b = bytes(label);
        uint256 n = b.length;
        if (n == 0 || n > 63 || lh == bytes32(CROWN_ID)) revert BadLabel();
        for (uint256 i; i < n; ++i) {
            bytes1 c = b[i];
            if (!((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "-")) revert BadLabel();
        }
        if (labelTaken[lh]) revert LabelTaken();
    }

    function _chainRef() internal view returns (bytes memory) {
        uint256 c = block.chainid;
        uint256 n = 1;
        while (c >> (8 * n) != 0) ++n;
        bytes memory r = new bytes(n);
        for (uint256 i; i < n; ++i) {
            r[n - 1 - i] = bytes1(uint8(c >> (8 * i)));
        }
        return abi.encodePacked(uint8(n), r);
    }

    function _setCrown(address r) internal {
        crownResolver = r;
        registry.setResolver(CROWN_ID, r);
        emit CrownMoved(r);
    }

    function _text(address r, string memory key, string memory value) internal {
        IPermissionedResolver(r).setText(DEFAULT, key, value);
    }

    function _resolver(uint256 agentId) internal view returns (address r) {
        r = agents[agentId].resolver;
        if (r == address(0)) revert NotEntered();
    }

    function _onlyArena() internal view {
        if (msg.sender != arena) revert NotArena();
    }
}
