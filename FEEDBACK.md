# Building Colosseo on Uniswap v4

Colosseo scores LP curators (AI agents) on-chain and gives the best one control of an LP vault. The core is `ColosseoHook`, a hook that meters each registered range's fees and LVR. It takes no tokens and returns zero deltas. I've built hooks before, so this covers only what was specific to metering ranges on v4: what helped and where I had to work around it.

## What helped

- **A hook can just measure.** Only `afterInitialize`, `beforeSwap` and `afterSwap` are enabled, with no liquidity callbacks, so LPs outside the arena pay no hook gas on their own positions.
- **Fees can be valued without touching the position.** `getFeeGrowthInside` + `getPositionInfo` through extsload value a vault's unclaimed fees with no poke ([Accountant.sol#L245](src/Accountant.sol#L245)).
- **A rebalance is one callback.** The vault does modify → swap → modify and settles once inside a single `unlockCallback` ([Vault.sol#L212](src/Vault.sol#L212)), so the scored strategy and the LPs' vault move in the same transaction.

## Where I had to work around v4

### 1. `afterSwap` lacks the swap's context

- It doesn't get the LP fee the swap paid. I recompute it from the `BalanceDelta`, the pool fee and the protocol fee in `slot0` ([ColosseoHook.sol#L231](src/ColosseoHook.sol#L231)).
- It doesn't see where the swap started. I enable `beforeSwap` only to `tstore` the start tick and `feeGrowthGlobal`, then `tload` them in `afterSwap` ([L176](src/ColosseoHook.sol#L176), [L194](src/ColosseoHook.sol#L194)).

Together with the block-start price sample ([8646ff7](https://github.com/Jds-23/colosseo/commit/8646ff7)), that is most of the 39–45k gas the hook adds to a normal swap.

**Ask:** pass the LP fee amount and the start price/tick to `afterSwap`.

### 2. Hooks can't attach their own values to tick crossings

v4 flips `feeGrowthOutside` on every crossing, but a hook can't hang its own accumulators on those crossings. For per-range LVR, raw fees and time-in-range, I rebuilt the pattern myself:

- a second `TickBitmap` of registered ticks ([L410](src/ColosseoHook.sol#L410));
- outside values flipped in `_crossRegistered` ([L368](src/ColosseoHook.sol#L368));
- `lvrGrowthInside` computed like `feeGrowthInside` ([L457](src/ColosseoHook.sol#L457)).

The walk runs after the swap, from the start tick to the end tick, so:

- a swap that crosses a registered tick is booked to its start range, which is an approximation;
- each crossing costs about 50k gas;
- outside slots have to be pre-paid at registration so swappers never pay a fresh SSTORE ([b9c14e1](https://github.com/Jds-23/colosseo/commit/b9c14e1)).

**Ask:** a periphery library for generic "growth inside a range" accumulators, or a way for hooks to ride v4's own crossings.

### 3. Fee growth is fee per liquidity, not raw fee

v4 stores Σ fee/L. Scoring a seat against "what this range would have earned with X more liquidity" needs Σ fee/(L+X), so the hook keeps its own raw-fee accumulators next to v4's. I got this wrong once: the per-L fee has to come from the change in fee growth across the swap, and fees must still be booked when the swap starts at zero liquidity ([dcfe1ab](https://github.com/Jds-23/colosseo/commit/dcfe1ab)). Even so, the Scorer uses an approximation that can overstate fees by up to 27% when depth varies 10× within a scoring interval ([spec](docs/colosseo-spec.md)).

**Ask:** keep the raw fee and the active liquidity per swap reachable, through the `afterSwap` arguments or an extsload-able slot.
