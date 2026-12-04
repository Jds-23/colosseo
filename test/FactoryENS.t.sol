// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId} from "v4-core/src/types/PoolId.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";
import {LibString} from "solady/utils/LibString.sol";

import {Seat} from "../src/Seat.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {Arena} from "../src/Arena.sol";
import {Scorer} from "../src/Scorer.sol";
import {ArenaFactory} from "../src/ArenaFactory.sol";
import {ArenaNamer} from "../src/ArenaNamer.sol";
import {RegistryRoles} from "../src/interfaces/IENSv2.sol";
import {DnsName} from "../src/libraries/DnsName.sol";
import {FactoryBase} from "./utils/FactoryBase.sol";
import {MockRegistry} from "./utils/MockRegistry.sol";

contract FactoryENSTest is FactoryBase {
    address constant KESTREL = address(0xC1);
    uint256 constant K_ID = 0;

    Arena arena;
    CrownVault vault;
    Scorer scorer;
    ArenaNamer namer;
    MockRegistry reg;
    SwapParams none;

    function setUp() public override {
        super.setUp();
        identity.set(K_ID, KESTREL, address(0));
        uint256 g = gasleft();
        (arena, vault, scorer) = _create();
        console.log("gas createArena with ENS", g - gasleft());
        namer = ArenaNamer(address(arena.namer()));
        reg = MockRegistry(address(namer.registry()));
    }

    function test_createArena_registersArenaName() public view {
        assertEq(address(factory.namerOf(address(arena))), address(namer));
        assertEq(namer.arena(), address(arena));
        assertEq(address(namer.factory()), address(proxyFactory));
        assertEq(address(namer.identity()), address(identity));
        assertEq(namer.parentName(), DnsName.prepend("eth-usdc", colosseoName));
        assertEq(colosseo.findOwner("eth-usdc"), address(arena));
        assertEq(colosseo.getSubregistry("eth-usdc"), address(reg));
        address r = colosseo.getResolver("eth-usdc");
        assertEq(r, namer.vacantResolver());
        assertFalse(colosseo.hasRoles(uint256(keccak256("eth-usdc")), RegistryRoles.SET_RESOLVER, address(arena)));

        bytes memory n = DnsName.prepend("eth-usdc", colosseoName);
        assertEq(_addr(r, n), address(vault));
        assertEq(_text(r, n, "colosseo.status"), "vacant");
        assertEq(_text(r, n, "colosseo.arena"), LibString.toHexString(address(arena)));
        assertEq(_text(r, n, "colosseo.pool"), LibString.toHexString(uint256(PoolId.unwrap(id)), 32));
        assertEq(_text(r, n, "colosseo.scorer"), LibString.toHexString(address(scorer)));
    }

    function test_crown_initiallyVacant() public view {
        address r = reg.getResolver("crown");
        assertEq(r, namer.vacantResolver());
        assertEq(reg.findOwner("crown"), address(namer));
        bytes memory c = _name("crown", "eth-usdc");
        assertEq(_text(r, c, "colosseo.status"), "vacant");
        assertEq(_addr(r, c), address(vault));
    }

    function test_agentEnters_getsName() public {
        _enter(arena, KESTREL, K_ID, "kestrel", -1000, 1000);
        assertEq(reg.findOwner("kestrel"), KESTREL);
        address r = reg.getResolver("kestrel");
        assertEq(r, namer.resolverOf(K_ID));
        bytes memory n = _name("kestrel", "eth-usdc");
        assertEq(namer.nameOf(K_ID), n);
        assertEq(_text(r, n, "colosseo.status"), "seated");
        assertEq(_addr(r, n), KESTREL);
    }

    function test_crown_flipsToAgent_andBack() public {
        Seat k = _enter(arena, KESTREL, K_ID, "kestrel", -1000, 1000);
        for (uint256 i; i < 4; i++) {
            _noise(10, 6e19);
            scorer.poke(address(k));
        }
        _noise(10, 6e19);
        _align();
        arena.claimCrown(address(k), none);
        bytes memory c = _name("crown", "eth-usdc");
        address r = reg.getResolver("crown");
        assertEq(r, namer.resolverOf(K_ID));
        assertEq(_text(r, c, "colosseo.status"), "crowned");
        assertEq(_addr(r, c), KESTREL);

        vm.prank(KESTREL);
        arena.abdicate(none);
        r = reg.getResolver("crown");
        assertEq(r, namer.vacantResolver());
        assertEq(_text(r, c, "colosseo.status"), "vacant");
        assertEq(_addr(r, c), address(vault));
        assertEq(_text(namer.resolverOf(K_ID), _name("kestrel", "eth-usdc"), "colosseo.status"), "seated");
    }

    function test_duplicateLabel_reverts() public {
        PoolKey memory k2 = _pool2();
        vm.expectRevert(abi.encodeWithSelector(MockRegistry.LabelAlreadyRegistered.selector, "eth-usdc"));
        factory.createArena(k2, _params(), W, 50, 50, "eth-usdc");
    }

    function test_badLabel_reverts() public {
        PoolKey memory k2 = _pool2();
        string[5] memory bad = ["Eth-usdc", "eth.usdc", "", "eth_usdc", string(new bytes(64))];
        bytes memory long = bytes(bad[4]);
        for (uint256 i; i < 64; ++i) {
            long[i] = "a";
        }
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(DnsName.BadLabel.selector);
            factory.createArena(k2, _params(), W, 50, 50, bad[i]);
        }
    }

    function test_noRegistrarRole_reverts() public {
        PoolKey memory k2 = _pool2();
        vm.store(address(colosseo), keccak256(abi.encode(address(factory), uint256(2))), 0);
        assertFalse(colosseo.hasRoles(0, RegistryRoles.REGISTRAR, address(factory)));
        vm.expectRevert(
            abi.encodeWithSelector(
                MockRegistry.EACUnauthorizedAccountRoles.selector, 0, RegistryRoles.REGISTRAR, address(factory)
            )
        );
        factory.createArena(k2, _params(), W, 50, 50, "eth-usdc-30");
    }

    function test_twoArenas_independent_sameAgentEntersBoth() public {
        PoolKey memory k2 = _pool2();
        (Arena a2,,) = factory.createArena(k2, _params(), W, 50, 50, "eth-usdc-30");
        ArenaNamer n2 = ArenaNamer(address(a2.namer()));
        assertEq(address(factory.namerOf(address(a2))), address(n2));
        assertTrue(address(n2) != address(namer));
        assertTrue(address(n2.registry()) != address(reg));
        assertTrue(n2.vacantResolver() != namer.vacantResolver());
        assertEq(colosseo.getSubregistry("eth-usdc-30"), address(n2.registry()));

        _enter(arena, KESTREL, K_ID, "kestrel", -1000, 1000);
        _enter(a2, KESTREL, K_ID, "kestrel", -1200, 1200);
        assertTrue(n2.resolverOf(K_ID) != namer.resolverOf(K_ID));
        bytes memory n = _name("kestrel", "eth-usdc-30");
        assertEq(n2.nameOf(K_ID), n);
        assertEq(MockRegistry(address(n2.registry())).findOwner("kestrel"), KESTREL);
        assertEq(_text(n2.resolverOf(K_ID), n, "colosseo.arena"), LibString.toHexString(address(a2)));
        assertEq(
            _text(namer.resolverOf(K_ID), _name("kestrel", "eth-usdc"), "colosseo.arena"),
            LibString.toHexString(address(arena))
        );
    }

    function _pool2() internal returns (PoolKey memory k2) {
        factory.setFeeWindow(3000, uint16(W));
        (k2,) = initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
    }

    function _enter(Arena a, address who, uint256 agentId, string memory label, int24 lo, int24 hi)
        internal
        returns (Seat s)
    {
        _fund(who, address(a));
        vm.prank(who);
        s = Seat(a.openAgentSeat(agentId, label, lo, hi, 1e19, 1e19, 0));
    }
}
