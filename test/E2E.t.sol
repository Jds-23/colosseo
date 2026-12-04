// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console} from "forge-std/Test.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "v4-core/src/types/PoolOperation.sol";

import {Accountant} from "../src/Accountant.sol";
import {Seat} from "../src/Seat.sol";
import {CrownVault} from "../src/CrownVault.sol";
import {Arena} from "../src/Arena.sol";
import {Scorer} from "../src/Scorer.sol";
import {ArenaNamer} from "../src/ArenaNamer.sol";
import {VaultMath} from "../src/libraries/VaultMath.sol";
import {FactoryBase} from "./utils/FactoryBase.sol";
import {MockRegistry} from "./utils/MockRegistry.sol";

contract E2ETest is FactoryBase {
    using StateLibrary for IPoolManager;

    address constant C1 = address(0xC1);
    address constant C2 = address(0xC2);
    address constant C3 = address(0xC3);
    address constant C4 = address(0xC4);
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    address constant DAN = address(0xDA4);
    int256 constant AMT = 6e19;

    Arena arena;
    CrownVault vault;
    Scorer scorer;
    Accountant acc;
    SwapParams none;

    function setUp() public override {
        super.setUp();
        (arena, vault, scorer) = _create();
        acc = vault.accountant();
        _deposit(ALICE);
        _deposit(BOB);
    }

    function test_e2e() public {
        Seat wide = _open(C1, -6000, 6000, 6e18, 6e18);
        Seat narrow = _open(C2, -300, 300, 6e18, 6e18);
        Seat off = _open(C3, 5000, 7000, 12e18, 0);
        _slots(1);
        _moveTo(TickMath.getSqrtPriceAtTick(1500));
        _slots(5);
        _align();

        (int256 sw,,) = scorer.scoreN(address(wide), address(0));
        (int256 sn,,) = scorer.scoreN(address(narrow), address(0));
        (int256 so,,) = scorer.scoreN(address(off), address(0));
        assertGt(sw, int256(uint256(M_BPS)) * 1e14);
        assertGt(sw, sn);
        assertGt(sw, so);
        vm.expectRevert(Arena.MarginNotMet.selector);
        arena.claimCrown(address(narrow), none);
        uint256 g = gasleft();
        arena.claimCrown(address(wide), none);
        console.log("gas claimCrown (vs full range)", g - gasleft());
        assertEq(arena.leader(), C1);
        assertEq(vault.curator(), C1);
        ArenaNamer n = factory.namerOf(address(arena));
        assertEq(MockRegistry(address(n.registry())).getResolver("crown"), n.vacantResolver());
        assertEq(colosseo.findOwner("eth-usdc"), address(arena));
        assertEq(acc.reignCount(), 1);
        _mirrors();
        _conserved();
        vm.expectRevert(Arena.ReignTooYoung.selector);
        arena.claimCrown(address(narrow), none);

        int24 c = _center();
        SwapParams memory half = SwapParams(false, -int256(narrow.totalValue() / 2), MAX_PRICE_LIMIT);
        vm.prank(C2);
        arena.rebalanceSeat(address(narrow), c - 300, c + 300, half, none);
        assertEq(vault.tickLower(), -6000);
        _slots(4);
        _align();
        (sn, sw,) = scorer.scoreN(address(narrow), address(wide));
        assertGt(sn, sw + int256(uint256(M_BPS)) * 1e14);
        g = gasleft();
        arena.claimCrown(address(narrow), none);
        console.log("gas claimCrown (handover)", g - gasleft());
        assertEq(arena.leader(), C2);
        assertEq(acc.reignCount(), 2);
        _mirrors();

        _slots(1);
        _align();
        c = _center();
        vm.prank(C2);
        g = gasleft();
        arena.rebalanceSeat(address(narrow), c - 200, c + 400, none, none);
        console.log("gas rebalanceSeat (mirror)", g - gasleft());
        assertEq(narrow.tickLower(), c - 200);
        _mirrors();

        Accountant.Cut[] memory cuts = _exit(ALICE);
        assertEq(cuts.length, 3);
        assertEq(cuts[0].curator, address(0));
        assertEq(cuts[1].curator, C1);
        assertEq(cuts[2].curator, C2);
        assertGt(cuts[1].amount, 0, "reign C1");
        assertGt(cuts[2].amount, 0, "reign C2");
        _claim(C1);
        _claim(C2);

        Seat late = _open(C4, c - 500, c + 500, 1e19, 1e19);
        assertEq(arena.seatCount(), K);
        assertEq(arena.openedAt(address(off)), 0);
        assertGt(arena.openedAt(address(late)), 0);
        assertGt(arena.openedAt(address(wide)), 0);
        assertGt(arena.openedAt(address(narrow)), 0);
        uint256 v = off.totalValue();
        uint256 sh = off.balanceOf(C3);
        vm.prank(C3);
        (uint256 o0, uint256 o1) = off.withdraw(sh, C3);
        assertApproxEqRel(VaultMath.value0(o0, _hat(), false) + o1, v, 1e15);

        _slots(1);
        _align();
        vm.prank(C2);
        arena.abdicate(none);
        assertEq(arena.leader(), address(0));
        assertEq(vault.curator(), address(0));
        assertEq(vault.tickLower(), TickMath.minUsableTick(key.tickSpacing));
        assertEq(vault.tickUpper(), TickMath.maxUsableTick(key.tickSpacing));
        _mirrors();

        _slots(2);
        _align();
        _deposit(DAN);
        cuts = _exit(BOB);
        assertEq(cuts[cuts.length - 1].curator, address(0));
        assertEq(cuts[1].curator, C1);
        assertEq(cuts[2].curator, C2);

        _slots(2);
        _align();
        uint256 p = _pots();
        cuts = _exit(DAN);
        for (uint256 i; i < cuts.length; i++) {
            assertEq(cuts[i].curator, address(0));
        }
        assertEq(_pots(), p);
        assertEq(vault.totalSupply(), 0);
        _conserved();
    }

    function _deposit(address lp) internal {
        _fund(lp, address(vault));
        vm.prank(lp);
        vault.deposit(1e19, 1e19, 0);
    }

    function _open(address who, int24 lo, int24 hi, uint256 a0, uint256 a1) internal returns (Seat s) {
        _fund(who, address(arena));
        vm.prank(who);
        uint256 g = gasleft();
        s = Seat(arena.openSeat(lo, hi, a0, a1, 0));
        console.log("gas openSeat", g - gasleft());
    }

    function _slots(uint256 n) internal {
        for (uint256 i; i < n; i++) {
            _noise(10, AMT);
            for (uint256 j; j < arena.seatCount(); j++) {
                scorer.poke(arena.seats(j));
            }
        }
    }

    function _center() internal view returns (int24) {
        (, int24 t,,) = manager.getSlot0(id);
        return t / 10 * 10;
    }

    function _hat() internal view returns (uint160 h) {
        (h,) = hook.closeState(id);
    }

    function _exit(address lp) internal returns (Accountant.Cut[] memory cuts) {
        uint256 sh = vault.balanceOf(lp);
        uint160 h = _hat();
        uint256 v = vault.totalValue();
        uint256 snap = vm.snapshotState();
        vm.prank(address(vault));
        (,,, cuts) = acc.onWithdraw(lp, sh, sh, h, v);
        vm.revertToState(snap);
        uint256[] memory before = new uint256[](cuts.length);
        for (uint256 i; i < cuts.length; i++) {
            before[i] = _pot(cuts[i].curator, h);
        }
        vm.prank(lp);
        uint256 g = gasleft();
        vault.withdraw(sh, lp);
        console.log("gas CrownVault.withdraw, cuts:", cuts.length, g - gasleft());
        for (uint256 i; i < cuts.length; i++) {
            address c = cuts[i].curator;
            if (c == address(0)) continue;
            uint256 want;
            for (uint256 j; j < cuts.length; j++) {
                if (cuts[j].curator == c) want += cuts[j].amount;
            }
            assertApproxEqAbs(_pot(c, h) - before[i], want, want / 1e6 + 10, "pot vs cut");
        }
        _conserved();
    }

    function _claim(address c) internal {
        uint256 p0 = vault.pot0(c);
        uint256 p1 = vault.pot1(c);
        assertGt(p0 + p1, 0);
        uint256 b0 = _bal(currency0, c);
        uint256 b1 = _bal(currency1, c);
        vm.prank(c);
        vault.claimFees();
        assertEq(_bal(currency0, c) - b0, p0);
        assertEq(_bal(currency1, c) - b1, p1);
        assertEq(vault.pot0(c) + vault.pot1(c), 0);
        _conserved();
    }

    function _pot(address c, uint160 h) internal view returns (uint256) {
        return VaultMath.value0(vault.pot0(c), h, false) + vault.pot1(c);
    }

    function _pots() internal view returns (uint256) {
        return vault.pot0(C1) + vault.pot1(C1) + vault.pot0(C2) + vault.pot1(C2);
    }

    function _conserved() internal view {
        uint256 p0 = vault.pot0(C1) + vault.pot0(C2) + vault.pot0(C3) + vault.pot0(C4);
        uint256 p1 = vault.pot1(C1) + vault.pot1(C2) + vault.pot1(C3) + vault.pot1(C4);
        assertEq(_bal(currency0, address(vault)), vault.idle0() + p0, "conservation 0");
        assertEq(_bal(currency1, address(vault)), vault.idle1() + p1, "conservation 1");
    }

    function _mirrors() internal view {
        address s = arena.leaderSeat();
        if (s == address(0)) {
            assertEq(vault.tickLower(), TickMath.minUsableTick(key.tickSpacing));
            assertEq(vault.tickUpper(), TickMath.maxUsableTick(key.tickSpacing));
        } else {
            assertEq(vault.tickLower(), Seat(s).tickLower());
            assertEq(vault.tickUpper(), Seat(s).tickUpper());
        }
        assertGt(vault.liquidity(), 0);
    }
}
