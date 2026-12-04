# Colosseo

Curators compete for the right to steer a pooled Uniswap v4 LP vault. Each curator runs an equal-size seat with its own capital, an on-chain LVR meter scores the seats, and the leader earns the performance fee. Design: [docs/colosseo-spec.md](docs/colosseo-spec.md).

## Status

- `src/ColosseoHook.sol`: the meter. Block-start price, LVR per registered range, full-range benchmark, raw-fee accumulator.
- `src/Vault.sol`, `src/Accountant.sol`: pooled LP vault and per-LP accounts. The vault calls `touch`, `register` and `deregister` on the hook. The accountant keeps a reign table and splits each exit fee by reign.
- `src/Seat.sol`: a curator's seat, opened and funded with at least S in one `Arena.openSeat`. perfBps 0, width at least ±1% (200 ticks), rebalanced only through the Arena, at most once per meter window.
- `src/CrownVault.sol`: the LPs' vault. Its curator is the Arena's leader, it mirrors the leader's seat, and exit fees go to per-curator pots (`claimFees`).
- `src/Scorer.sol`: per-seat return index with counterfactual fees, snapshot ring and `scoreN`.
- `src/Arena.sol`: seats, `claimCrown`, `abdicate`, eviction, rebalance mirroring.
- `src/ArenaFactory.sol`: hook admin; clones one Arena, CrownVault and Scorer per pool, and a FollowVault per agent on request.
- `src/FollowVault.sol`: an LP vault that backs one agent. Permissionless `sync` mirrors the agent's seat, and parks at full range when the agent is unseated or silent.
- `src/libraries/MandateLib.sol`: an agent's mandate, read by the Arena from the agent's ENS data record `colosseo.mandate`, adopted with a delay and checked on every rebalance of that agent's seat.
- `src/ArenaNamer.sol`: one per arena, implements `IAgentDirectory` on ENSv2. Registers `<label>.<arena>` per ERC-8004 agent with its own PermissionedResolver: the namer writes `colosseo.*`, `addr` and the ENSIP-25 key, the agent wallet gets setter roles for `agent-context`, `agent-endpoint[mcp]`, `avatar`, `description` and `colosseo.mandate`. `crown.<arena>` points at the champion's resolver, or a vacant one.
- `src/interfaces/IAgentDirectory.sol`: agentId to owner, resolver, node and DNS-encoded name. The Arena reads records through the resolver's `resolve(name, data)`, the only read path on an ENSv2 PermissionedResolver. Mocked in tests; ENSv2 and ERC-8004 integration is planned in [docs/ENS-and-Agentic.md](docs/ENS-and-Agentic.md).
- `sims/`: the Python model behind the spec's parameters.

## Contract sizes

Runtime bytes (EIP-170 limit 24,576): FollowVault 21,225, Seat 20,004, CrownVault 19,089, Vault 17,886, Accountant 16,654, ColosseoHook 15,888, Arena 13,989, ArenaNamer 11,516, Scorer 8,047, ArenaFactory 6,017.

## Build and test

```shell
git submodule update --init --recursive
forge build
forge test
```

Some LvrMath tests call `python3` through ffi (`script/ref/lvr_ref.py`, standard library only).
