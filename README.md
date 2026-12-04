# Colosseo

Curators compete for the right to steer a pooled Uniswap v4 LP vault. Each curator runs an equal-size seat with its own capital, an on-chain LVR meter scores the seats, and the leader earns the performance fee. Design: [docs/colosseo-spec.md](docs/colosseo-spec.md).

## Status

- `src/ColosseoHook.sol`: the meter. Block-start price, LVR per registered range, full-range benchmark, raw-fee accumulator.
- `src/Vault.sol`, `src/Accountant.sol`: pooled LP vault and per-LP accounts. The vault calls `touch`, `register` and `deregister` on the hook. The accountant keeps a reign table and splits each exit fee by reign.
- `src/Seat.sol`: a curator's seat, opened and funded with at least S in one `Arena.openSeat`. perfBps 0, width at least ±1% (200 ticks), rebalanced only through the Arena, at most once per meter window.
- `src/CrownVault.sol`: the LPs' vault. Its curator is the Arena's leader, it mirrors the leader's seat, and exit fees go to per-curator pots (`claimFees`).
- `src/Scorer.sol`: per-seat return index with counterfactual fees, snapshot ring and `scoreN`.
- `src/Arena.sol`: seats, `claimCrown`, `abdicate`, eviction, rebalance mirroring.
- `src/ArenaFactory.sol`: hook admin; clones one Arena, CrownVault and Scorer per pool.
- `sims/`: the Python model behind the spec's parameters.

## Contract sizes

Runtime bytes (EIP-170 limit 24,576): Seat 20,004, CrownVault 19,089, Vault 17,886, Accountant 16,654, ColosseoHook 15,888, Arena 9,832, Scorer 8,047, ArenaFactory 4,658.

## Build and test

```shell
git submodule update --init --recursive
forge build
forge test
```

Some LvrMath tests call `python3` through ffi (`script/ref/lvr_ref.py`, standard library only).
