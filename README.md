# Colosseo

Curators compete for the right to steer a pooled Uniswap v4 LP vault. Each curator runs an equal-size seat with its own capital, an on-chain LVR meter scores the seats, and the leader earns the performance fee. Design: [docs/colosseo-spec.md](docs/colosseo-spec.md).

## Status

- `src/ColosseoHook.sol`: the meter. Block-start price, LVR per registered range, full-range benchmark, raw-fee accumulator.
- `src/Vault.sol`, `src/Accountant.sol`: pooled LP vault and per-LP accounts, ported from Net. The vault calls `touch`, `register` and `deregister` on the hook.
- `src/Seat.sol`: a curator's seat. Curator-only single deposit, perfBps 0, width at least ±1% (200 ticks), at most one rebalance per meter window.
- Arena, CrownVault, ArenaFactory: not written yet. The reign table and fee split (spec §4) are not in the Accountant yet.
- `sims/`: the Python model behind the spec's parameters.

## Build and test

```shell
git submodule update --init --recursive
forge build
forge test
```

Some LvrMath tests call `python3` through ffi (`script/ref/lvr_ref.py`, standard library only).
