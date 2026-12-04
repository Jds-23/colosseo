// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {FullMath} from "v4-core/src/libraries/FullMath.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {VaultMath} from "../src/libraries/VaultMath.sol";
import {LvrMath} from "../src/libraries/LvrMath.sol";

contract VaultMathTest is Test {
    uint256 constant Q96 = 1 << 96;

    function _stubRef(int24 lt, int40 mq8, uint256 tau, uint256 w, uint96 rate, uint160 sm) internal returns (uint256) {
        int24 t = lt < TickMath.MAX_TICK ? lt + 1 : lt;
        string[] memory cmd = new string[](10);
        cmd[0] = "python3";
        cmd[1] = "-I";
        cmd[2] = "script/ref/stub_ref.py";
        cmd[3] = vm.toString(int256(lt));
        cmd[4] = vm.toString(int256(mq8));
        cmd[5] = vm.toString(tau);
        cmd[6] = vm.toString(w);
        cmd[7] = vm.toString(uint256(rate));
        cmd[8] = vm.toString(uint256(sm));
        cmd[9] = vm.toString(uint256(TickMath.getSqrtPriceAtTick(t)));
        return abi.decode(vm.ffi(cmd), (uint256));
    }

    function _checkStub(int24 lt, int40 mq8, uint256 tau, uint256 w, uint96 rate) internal {
        uint160 sm = LvrMath.sqrtAtMeanUp(mq8);
        uint256 got = VaultMath.stubPerL(lt, mq8, tau, w, rate, sm);
        uint256 exact = _stubRef(lt, mq8, tau, w, rate, sm);
        assertGe(got, exact, "stub never below exact");
        assertLe(got, exact + exact / 1e12 + (2 * exact) / sm + 4, "stub within 1e-12 + sqrt rounding");
    }

    function testFuzz_stub_matchesOracle(int24 lt, int24 dTicks, uint256 tau, bool high, uint64 rate) public {
        lt = int24(bound(lt, TickMath.MIN_TICK, TickMath.MAX_TICK - 1));
        int256 mq = int256(lt) * 256 + int256(bound(dTicks, -5000, 5000)) * 256 + int256(uint256(tau % 256));
        mq = bound(mq, int256(TickMath.MIN_TICK) * 256, int256(TickMath.MAX_TICK) * 256);
        uint256 w = high ? 3600 : 600;
        _checkStub(lt, int40(mq), bound(tau, 0, w - 1), w, uint96(rate));
    }

    function test_stub_tauEdges_andBranches() public {
        _checkStub(1000, 990 * 256, 0, 600, 0);
        _checkStub(1000, 990 * 256, 599, 600, 0);
        _checkStub(-50, -50 * 256, 0, 600, uint96(5 << 32));
        _checkStub(-50, -50 * 256, 599, 3600, uint96(5 << 32));
        assertEq(VaultMath.stubPerL(7, 7 * 256, 123, 600, 0, TickMath.getSqrtPriceAtTick(8)), 0);
    }

    function test_stub_maxPicksLarger() public pure {
        uint160 sm = TickMath.getSqrtPriceAtTick(1);
        uint256 p = VaultMath.stubPerL(10, 0, 100, 600, 0, sm);
        uint256 r = VaultMath.stubPerL(0, 0, 100, 600, uint96(1 << 40), sm);
        uint256 both = VaultMath.stubPerL(10, 0, 100, 600, uint96(1 << 40), sm);
        assertGt(p, 0);
        assertGt(r, 0);
        assertGe(both, p > r ? p : r);
    }

    function testFuzz_expected_atUnitPrice(uint96 rate, uint32 secs) public pure {
        uint256 x = uint256(rate) * secs;
        uint256 want = x == 0 ? 0 : FullMath.mulDivRoundingUp(x, LvrMath.K_X128, 1 << 32);
        assertEq(VaultMath.expectedPerL(rate, secs, uint160(Q96)), want);
    }
}
