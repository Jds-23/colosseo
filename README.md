# Colosseo

Curators compete for the right to steer a pooled Uniswap v4 LP vault. Each curator runs an equal-size seat with its own capital, an on-chain LVR meter scores the seats, and the leader earns the performance fee. Design: [docs/colosseo-spec.md](docs/colosseo-spec.md).

## Status

- `src/ColosseoHook.sol`: the meter. Block-start price, LVR per registered range, full-range benchmark, raw-fee accumulator.
- Vault, Seat, Arena, CrownVault, Accountant, ArenaFactory: not written yet.
- `sims/`: the Python model behind the spec's parameters.

## Build and test

```shell
git submodule update --init --recursive
forge build
forge test
```

Some LvrMath tests call `python3` through ffi (`script/ref/lvr_ref.py`, standard library only).
