// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";

import {ColosseoHook} from "../src/ColosseoHook.sol";
import {Vault} from "../src/Vault.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {Arena} from "../src/Arena.sol";
import {Scorer} from "../src/Scorer.sol";
import {ArenaFactory} from "../src/ArenaFactory.sol";
import {FactoryBase} from "./utils/FactoryBase.sol";

contract ArenaFactoryTest is FactoryBase {
    function test_constructor_wiring() public view {
        assertEq(hook.admin(), address(factory));
        assertEq(address(factory.hook()), address(hook));
        assertEq(address(factory.poolManager()), address(manager));
        assertEq(factory.owner(), address(this));
    }

    function test_constructor_wrongAdmin_reverts() public {
        ArenaFactory.Ens memory ens = _ens();
        vm.expectRevert(ArenaFactory.BadImpl.selector);
        new ArenaFactory(arenaImpl, cvImpl, fvImpl, scorerImpl, ens);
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
