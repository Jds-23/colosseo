// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {LibString} from "solady/utils/LibString.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Vault} from "../src/Vault.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {Arena} from "../src/Arena.sol";
import {Scorer} from "../src/Scorer.sol";
import {ArenaFactory} from "../src/ArenaFactory.sol";
import {ArenaRecords} from "../src/ArenaRecords.sol";
import {Seat} from "../src/Seat.sol";
import {Label} from "../src/libraries/Label.sol";
import {FactoryBase} from "./utils/FactoryBase.sol";

contract ArenaFactoryTest is FactoryBase {
    function test_constructor_wiring() public view {
        assertEq(hook.admin(), address(factory));
        assertEq(address(factory.hook()), address(hook));
        assertEq(address(factory.poolManager()), address(manager));
        assertEq(factory.owner(), address(this));
    }

    function test_constructor_wrongAdmin_reverts() public {
        vm.expectRevert(ArenaFactory.BadImpl.selector);
        new ArenaFactory(arenaImpl, cvImpl, fvImpl, scorerImpl, recordsImpl, identity, reputation);
    }

    function test_createArena() public {
        vm.expectEmit(true, false, false, false, address(factory));
        emit ArenaFactory.ArenaCreated(id, address(0), address(0), address(0), address(0), "", _params());
        uint256 g = gasleft();
        (Arena arena, CrownVault vault, Scorer scorer) = _create();
        g -= gasleft();
        console.log("gas createArena", g);
        assertEq(factory.arenaOf(id), address(arena));
        assertTrue(factory.isArena(address(arena)));
        assertEq(address(arena.gate()), address(factory));
        assertEq(address(arena.crownVault()), address(vault));
        assertEq(address(arena.scorer()), address(scorer));
        (uint256 seatSize, uint8 maxSeats, uint32 window,,,,,) = arena.params();
        assertEq(seatSize, S);
        assertEq(maxSeats, K);
        assertEq(window, N);
        assertEq(vault.arena(), address(arena));
        assertEq(vault.perfBps(), 2000);
        assertEq(vault.MAX_REBAL_COST_BPS(), 50);
        assertEq(vault.MAX_DRIFT_BPS(), 50);
        assertEq(vault.tickLower(), TickMath.minUsableTick(key.tickSpacing));
        assertEq(vault.tickUpper(), TickMath.maxUsableTick(key.tickSpacing));
        assertEq(address(vault.accountant().vault()), address(vault));
        assertTrue(hook.registrar(address(vault)));
        assertEq(scorer.arena(), address(arena));
        assertEq(address(scorer.crownVault()), address(vault));
        assertEq(scorer.slot(), W);
        assertEq(scorer.window(), N);
        assertEq(scorer.seatSize(), S);
        ArenaRecords records = factory.recordsOf(address(arena));
        assertEq(address(arena.records()), address(records));
        assertEq(records.arena(), address(arena));
        assertEq(factory.labelOf(address(arena)), "eth-usdc");
        assertEq(factory.arenaByLabel("eth-usdc"), address(arena));
    }

    function test_records_impl_locked() public {
        vm.expectRevert(ArenaRecords.AlreadyInitialized.selector);
        recordsImpl.initialize(address(this));
        (Arena arena,,) = _create();
        ArenaRecords records = factory.recordsOf(address(arena));
        vm.expectRevert(ArenaRecords.AlreadyInitialized.selector);
        records.initialize(address(this));
    }

    function test_createArena_duplicateLabel_reverts() public {
        _create();
        PoolKey memory k2 = _pool2();
        vm.expectRevert(ArenaFactory.LabelTaken.selector);
        factory.createArena(k2, _params(), W, 50, 50, "eth-usdc");
    }

    function test_createArena_badLabel_reverts() public {
        PoolKey memory k2 = _pool2();
        string[5] memory bad = ["Eth-usdc", "eth.usdc", "", "eth_usdc", string(new bytes(64))];
        bytes memory long = bytes(bad[4]);
        for (uint256 i; i < 64; ++i) {
            long[i] = "a";
        }
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(Label.BadLabel.selector);
            factory.createArena(k2, _params(), W, 50, 50, bad[i]);
        }
    }

    function test_twoArenas_ownRecords_sameAgentEntersBoth() public {
        (Arena a1,,) = _create();
        (Arena a2,,) = factory.createArena(_pool2(), _params(), W, 50, 50, "eth-usdc-30");
        ArenaRecords r1 = factory.recordsOf(address(a1));
        ArenaRecords r2 = factory.recordsOf(address(a2));
        assertTrue(address(r1) != address(r2));
        identity.set(0, address(0xC1), address(0));
        _enter(a1, address(0xC1), 0, "kestrel", -1000, 1000);
        Seat s2 = _enter(a2, address(0xC1), 0, "kestrel", -1200, 1200);
        assertEq(r1.agentOf("kestrel"), 0);
        assertEq(r2.agentOf("kestrel"), 0);
        assertEq(r2.text(0, "colosseo.seat"), LibString.toHexString(address(s2)));
        assertEq(r1.agentCount(), 1);
        assertEq(r2.agentCount(), 1);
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

    function test_createArena_onePerPool() public {
        _create();
        vm.expectRevert(ArenaFactory.ArenaExists.selector);
        _create();
    }

    function test_createArena_wrongHook_reverts() public {
        PoolKey memory k = key;
        k.hooks = IHooks(address(0));
        vm.expectRevert(ArenaFactory.WrongHook.selector);
        factory.createArena(k, _params(), W, 50, 50, "eth-usdc");
    }

    function test_createArena_uninitialized_reverts() public {
        PoolKey memory k = key;
        k.fee = 3000;
        vm.expectRevert(ArenaFactory.PoolNotInitialized.selector);
        factory.createArena(k, _params(), W, 50, 50, "eth-usdc");
    }

    function test_createArena_badParams_reverts() public {
        Arena.Params memory p = _params();
        p.maxSeats = 0;
        vm.expectRevert(ArenaFactory.BadParams.selector);
        factory.createArena(key, p, W, 50, 50, "eth-usdc");
        vm.expectRevert(ArenaFactory.BadParams.selector);
        factory.createArena(key, _params(), 0, 50, 50, "eth-usdc");
        vm.expectRevert(ArenaFactory.BadParams.selector);
        factory.createArena(key, _params(), N + 1, 50, 50, "eth-usdc");
        p = _params();
        p.perfBps = 3001;
        vm.expectRevert(abi.encodeWithSelector(Vault.PerfTooHigh.selector, 3001));
        factory.createArena(key, p, W, 50, 50, "eth-usdc");
        vm.expectRevert(abi.encodeWithSelector(Vault.RebalCapTooHigh.selector, 1001));
        factory.createArena(key, _params(), W, 1001, 50, "eth-usdc");
    }

    function test_createArena_anyone() public {
        vm.prank(address(0xBEEF));
        (Arena arena,,) = factory.createArena(key, _params(), W, 50, 50, "eth-usdc");
        assertEq(factory.arenaOf(id), address(arena));
    }

    function test_setRegistrar_onlyArena() public {
        (Arena arena,,) = _create();
        vm.expectRevert(ArenaFactory.NotArena.selector);
        factory.setRegistrar(address(this), true);
        vm.prank(address(arena));
        factory.setRegistrar(address(0xBEEF), true);
        assertTrue(hook.registrar(address(0xBEEF)));
        vm.expectRevert(ColosseoHook.NotAdmin.selector);
        hook.setRegistrar(address(this), true);
    }

    function test_setFeeWindow_onlyOwner() public {
        factory.setFeeWindow(3000, 900);
        assertEq(hook.feeWindow(3000), 900);
        vm.prank(address(0xBEEF));
        vm.expectRevert(ArenaFactory.NotOwner.selector);
        factory.setFeeWindow(3000, 1);
        (PoolKey memory k,) = initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
        assertEq(hook.getMeter(k.toId()).window, 900);
    }
}
