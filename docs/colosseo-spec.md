# Colosseo: design spec (draft 0)

Principle: **curators have to earn their keep.** A curator is paid 20% of (fees − LVR) above a passive full-range position, capped at the LP's P&L vs holding the two tokens, and nothing otherwise.

Colosseo turns curation into a contest. Curators compete with **seats**: equal-size positions funded with their own capital and scored on-chain by an LVR meter in the pool's hook. The curator whose seat leads holds the **crown**. Only the crown holder steers the pooled LP vault and earns the performance fee. A challenger whose seat beats the leader's by a margin over a rolling window can claim the crown.

Status: every contract in §6 is implemented, plus `Scorer` (split out of the Arena for size); `test/E2E.t.sol` runs the whole flow through the factory. Numbers marked *(sim)* come from the model in §7 and are not final.

## 0. Decisions so far

| Question | Decision | Why |
|---|---|---|
| How are seats funded? | Real capital, every seat the same size S | Real fees and real LVR, not counterfactual ones. The capital is skin in the game and a sybil cost. Equal S makes scores and attack costs comparable. |
| How does the crown change hands? | Permissionless `claimCrown`, rolling window N, margin m | Continuous; no keeper or epoch boundary to game. m absorbs noise and the best-of-K selection effect (§5.4). |
| Who is paid when the crown changes while an LP is deposited? | Pro-rata by reign | Removes the incentive to snipe the crown just before a large exit. |
| Seat size S | Fixed per arena at deploy | Simple and predictable; seat requirements don't move as the vault grows. V/S grows with TVL, so §5.1–5.3 must hold at large V/S. |
| Performance fee | Fixed 20% for every curator | Curators compete on results, not on price. |
| Timescale | Hackathon demo: minutes, not days (§1 table, demo column) | The flow has to play out live. Production values come from §7. |
| Margin m | Fixed per arena, set at deploy (demo 5–10 bps) | Simple and predictable. Choose the value for the arena's K from §7.2; it does not change at run time. |
| Raw fee source | `afterSwap` accumulator in a new hook (§2.1) | Exact per swap, no error when liquidity changes inside a block. |
| Chain | Unichain Sepolia for the hackathon; Ethereum Sepolia later, when another integration needs it | The meter is designed for 1 s blocks. |
| After `abdicate` | Vault goes full range with no leader; any seat may claim by beating full range by m | No unproven handover, no on-chain sort. |

## 1. Objects and roles

```
                  claimCrown / abdicate
 Curators ──► Seat_1 … Seat_K ──────────► Arena ──(leader)──► CrownVault ◄── LPs
                 │ (own capital S)          │ mirrors leader's range │
                 └──── registered ranges ───┴─ ColosseoHook (meter) ─┘
```

- **ColosseoHook**: the meter. It records the block-start price, books realised LVR per registered range (`lvrGrowthInside`, tracked on ticks like v4's `feeGrowthInside`), keeps a full-range benchmark index (`phiGNow`), and accumulates raw fees per swap (§2.1). It never takes or adds tokens. Only arena contracts (seats and the CrownVault) register ranges, so the hook does not watch other liquidity changes:

  | Callback | Why |
  |---|---|
  | `afterInitialize` | Starts the meter, picks the window W from the fee tier, rejects dynamic fees. |
  | `beforeSwap` | Block-start price (first touch in a block). `afterSwap` only sees the price after the swap. |
  | `afterSwap` | Raw fee amount per swap into per-tick accumulators (§2.1). No return-delta permission; returns a zero delta. |

  Arena contracts call `touch(key)` before changing liquidity, and `register(lo, hi)` / `deregister(lo, hi)` when a range opens or closes; only they may call these, and each may deregister only ranges it registered. The meter relies on them to touch first, which is safe because only they register. Other LPs' adds and removes pay no hook gas.
- **Arena** (one per pool): holds the parameters, the seat list, the leader and the reign table. Parameters:

  | Param | Meaning | Production | Demo |
  |---|---|---|---|
  | S | Seat size, token1 value at P̂ at entry | Fixed per arena | same |
  | K | Maximum seats | 16 | 3–4 |
  | N | Score window | 7 d *(sim §7: 3–7 d)* | 5 min |
  | m | Margin a challenger must win by (fixed) | 25 bps of S *(sim §7)* | 5–10 bps |
  | w_min | Minimum seat range width | ±1% *(§5.1)* | ±1% |
  | T_min | Minimum seat age before it can claim | N | N |
  | R_min | Minimum reign length before the crown can be taken | 2 d *(sim)* | 2 min |
  | perfBps | Performance fee, same for every curator | 2000 | 2000 |

- **Seat**: a single-owner position worth S, managed by its curator. Implementation: a `Vault` clone where the curator is also the only LP and perfBps = 0; its `Accountant` tracks LVR and rebalance cost, and the hook supplies counterfactual fees (§2). No top-ups. The curator may close the seat and take the capital back, except while it holds the crown (§3.3).
- **CrownVault**: a `Vault` whose `curator()` returns `arena.leader()` and whose `rebalance` can only be called by the Arena. The vault **mirrors** the leader's seat. When the leader rebalances the seat, the Arena moves the vault to the same range in the same transaction. A curator therefore can't win with one strategy in the seat and run another in the vault.
- **No leader**: the vault sits full range, which is the benchmark, and charges no fee.

## 2. Score

For each seat, a cumulative return index, in token1 at P̂, per unit of seat value:

```
I_seat += Δ(net_seat − net_benchmark) / value_seat(P̂)
net = fees − LVR − rebalance cost
      LVR: booked by the meter per window, plus the stub of the open window
      rebalance cost: value lost in the vault's rebalance swaps, at P̂
```

- Subtracting the benchmark changes nothing between seats, since every seat has the same benchmark. It sets the zero line: a seat with I below 0 over the window is worse than full range and can't hold the crown (§3.1).
- `score_N(seat) = I(now) − I(t₀)`, where t₀ is a **common snapshot** that both seats in a comparison have, with now − t₀ ≥ N.
- Snapshots: `poke(seat)` writes I into a ring-buffer slot, one slot per day in production and one per meter window W in the demo (N/slot + 1 slots). Anyone can call it. A challenger pokes its own seat and the leader's. If a day has no snapshot for one of them, the comparison uses the newest earlier day both have, so the window only gets longer, never shorter.
- Seats can't add capital, so value_seat changes only through P&L. That makes I a time-weighted return, and a seat's past results can't be diluted with new money.
- The fee term in the score is counterfactual (§5.1, §5.2): the fees the seat would have earned with the vault in its range, from the raw-fee accumulator (§2.1). The seat's own P&L, which the curator keeps, still uses the fees it actually earned.

### 2.1 Raw fee accumulator (`afterSwap`)

Counterfactual scoring needs `Σ fee_i / (L_i + X)`. v4 only keeps `feeGrowth = Σ fee_i / L_i`, which loses each fee_i and L_i, so the hook records them itself:

- `afterSwap` computes the swap's LP fee from its `BalanceDelta`: input amount × lpFee (net of any protocol fee), valued in token1 at P̂. Its fee / L is the swap's change in the input token's `feeGrowthGlobal` (read before and after the swap), valued the same way, so it stays exact when the swap moves through different liquidity. A swap that starts at zero liquidity still books its fee.
- It adds the fee into a global raw-fee accumulator and keeps per-tick outside values on registered ticks, flipped like `lvrOutsideX128`. That gives `rawFeeInside(lo, hi)`, and the same for `rawFeePerLInside` (fee / L) where the score needs the depth.
- Score for a seat: `fees_cf = Σ fee_i · L_seat / (L_i + (V/S) · L_seat)`, accumulated per seat range.
- Limit: `afterSwap` sees one total per swap. A swap that crosses a registered tick has its whole fee attributed to the range at the swap's start tick. This is approximate, but most swaps cross no registered tick.
- Gas (`test_gas_swap`, overhead vs the same pool without a hook, warm storage): 45k for the first swap in a block, 39k for later swaps, 82k for a swap that closes a window, 50k for a swap that crosses a registered tick. Registration pre-pays the raw-fee outside slots, so the first swapper to cross a new tick pays no fresh stores.

## 3. Crown rules

### 3.1 claimCrown(seat)

Succeeds only if every condition holds:

1. The seat is at least T_min old and was live for the whole window.
2. `score_N(seat) > score_N(leader) + m`, or, with no leader, `score_N(seat) > m`, which means beating full range by m.
3. The current reign is at least R_min old.
4. The vault's handover rebalance (§3.2) passes the existing drift check and `MAX_REBAL_COST_BPS`.

### 3.2 Handover

1. Write a reign checkpoint (§4).
2. Rebalance the vault from the old leader's range to the new leader's range at the current price, through the vault's normal rebalance path.
3. The handover cost goes into the **incoming** reign's cost index. The new leader only gains by claiming if its edge exceeds the cost of switching, which is the incentive we want. The vault pays the cost (it is LP capital either way), but the new leader's fee absorbs it.

If the cost is above the cap, the claim reverts. The challenger can retry when the price is closer, or claim with a swap that stays under the cap. This is the same behaviour as `rebalance` today.

### 3.3 Leader leaving

- The leader can't close its seat while it holds the crown.
- `abdicate()` gives up the crown. The vault goes full range with no leader, and any seat can then claim against the full-range bar (§3.1.2).
- Decided: `abdicate` does not hand the crown to the next-best seat. No seat has proven anything against an empty crown, full range is the benchmark anyway, and it avoids a scan over K seats. The best seat has every reason to claim quickly, since claiming earns it the fee.

### 3.4 Seat entry and eviction

When K seats are open, a newcomer may evict the seat with the lowest `score_N` that is older than T_min, but never the leader. The evicted curator gets its capital back with no slashing: its losses are already in its own P&L.

## 4. Fee split by reign

On LP exit the accountant computes the total fee F: 20% of the LP's excess over the full-range benchmark since entry, net of a high-water mark that carries losses forward, capped at H (the LP's P&L vs holding). A position held less than the minimum hold is charged expected LVR instead of realised LVR. The reign rules below only decide who receives F.

- **Reign table**: at each handover, append `(curator, ts, idxFee, idxLvr, idxCost, phiFee, lvrGlobal)`, which is the vault's per-share indices and the benchmark accumulators the accountant reads at every checkpoint.
- **Reign excess of an LP**, for reign k since the LP's entry:
  `e_k = sh · (Δfee − Δlvr − Δcost)_k / Q128 − lF · (ΔphiFee − ΔlvrGlobal)_k / Q128`
  The current, open reign also gets the stub or short-hold LVR at exit.
- **Split**: `F_k = F · max(0, e_k) / Σ_j max(0, e_j)`. Reigns that lost get nothing. Their losses already lowered F, and the reigns that earned it share that cut.
- **Payout**: F_k goes to a per-curator pot in the vault, claimed with `claimFees()` (pull), so an exit makes no K-way transfers.

Worked example: an LP holds for 30 days with three reigns. Excess vs benchmark: Alice +30, Bob −10, Carol +20, so total excess is 40. H = 50, so F = 20% · min(40, 50) = 8. Positive weights are 30 and 20, so Alice gets 4.8, Carol 3.2 and Bob 0.

Precision: computing e_k with the LP's *current* sh and lF is exact if the LP never topped up, because a partial withdrawal scales sh and lF together. After a top-up it is an approximation, because the accountant merges the two lots by weighted average. Exact attribution would need per-LP per-reign crystallised weights. Not worth the storage now.

Gas: the loop is O(reigns since the LP's entry) at about 5 SLOADs per reign. R_min = 2 d gives at most about 180 reigns a year, roughly 2M gas worst case. Options if that is too much: a larger R_min, or folding reigns older than 32 into one bucket weighted by their aggregate excess.

## 5. Attacks and failure modes

| # | Attack or risk | Severity | Mitigation | Status |
|---|---|---|---|---|
| 5.1 | Wash trading for self-paid fees | **High** | Counterfactual scoring + minimum seat width (§5.1) | Fixed in model; raw-fee precision open |
| 5.2 | Incumbent dilution: the vault's liquidity lowers the leader seat's per-unit fees | **High** | Counterfactual scoring (§5.2) | Fixed in model |
| 5.3 | Size mismatch: small seats rebalance cheaply, the large vault doesn't | Medium | §5.3 | Open |
| 5.4 | Best-of-K luck (multiple comparisons) | Medium | Fixed m chosen for the arena's K at deploy | Partly measured (§7) |
| 5.5 | Noise flip-flop | Medium | N, m, R_min | Tune with sims |
| 5.6 | Copycat challenger | Low | A copy only ties, and m blocks a tie. A lagged copy scores worse. | OK |
| 5.7 | Front-running the leader's seat moves | Low–med | The mirror is atomic. Copying gains only ties (5.6). Front-running the vault's swap is capped by MAX_REBAL_COST_BPS. | OK |
| 5.8 | Sybil seats or seat squatting | Low | K cap, S capital per seat, eviction (§3.4) | OK |
| 5.9 | Sniping the crown before a large exit | Low | Pro-rata by reign (§4) | OK |
| 5.10 | Leader stalls (crowned, does nothing) | Low | Challengers overtake it. A passive leader that beats full range is a legitimate leader. | OK |
| 5.11 | Meter gas with K+1 registered ranges | Low | At most 17 ranges; extra cost per window close ≈ 17/81 · 552k ≈ 115k | OK |

### 5.1 Wash trading for self-paid fees (top risk)

A challenger opens a seat in a range where it holds most of the liquidity, then round-trips swaps inside one block. It pays the swap fee and receives a share L_seat / L_active of it back. The meter samples the block-start price, so a move that reverts inside the block books about zero LVR. The seat's fees rise and its LVR doesn't.

Cost of raising the score by Δ (a fraction of S) ≈ Δ · S · (L_active / L_seat − 1). Where the seat is nearly all of the active liquidity this is close to zero, and the crown is worth paying for.

A narrow seat makes this worse. Liquidity per unit of value grows as the range narrows, so a ±0.05% seat can be most of the active liquidity even next to a large vault. A seat could also narrow, wash and widen again inside one transaction, and the block-start meter would see none of it.

Fix: both of these together.

1. **Counterfactual scoring.** Score `fees_seat · L_seat / (L_active + (V/S) · L_seat)`: the fees the seat would have earned if the vault sat in its range. This also fixes §5.2. It needs raw in-range fee amounts, not only per-unit growth; the hook records them in `afterSwap` (§2.1).
2. **Minimum seat width w_min = ±1%** (and seat rebalances at most once per meter window W, which kills narrow-wash-widen in one transaction). Counterfactual scoring alone is not enough: when the seat is nearly all of the active liquidity, its own fees come back to it, so a wash costs close to nothing however small the credit per round is.

Sim §7.4: attack cost divided by the crown's prize for one window (0.2 · V · m), vault ±10%, background liquidity worth V in ±50%. Above 1 the attack loses money.

| Seat width | V/S | Seat share of liquidity | Actual scoring | Counterfactual |
|---|---|---|---|---|
| ±0.05% | 10 / 100 / 1000 | 0.94 / 0.62 / 0.14 | 0.03 | 0.32 / 1.94 / 4.33 |
| ±0.2% | 10 / 100 / 1000 | 0.80 / 0.29 / 0.04 | 0.12 | 1.11 / 3.68 / 4.93 |
| **±1%** | 10 / 100 / 1000 | 0.45 / 0.08 / 0.01 | 0.61 | **3.37 / 5.24 / 5.57** |
| ±2% | 10 / 100 / 1000 | 0.29 / 0.04 / 0.00 | 1.23 | 4.78 / 6.03 / 6.21 |

With actual scoring, the attack pays at any width up to ±1%, whatever the vault's size. With counterfactual scoring and w_min = ±1%, it costs at least 3.4× the prize.

### 5.2 Incumbent dilution

Per-unit fee growth belongs to a price, not to a range: every seat in range at a given price earns the same per unit. The vault's liquidity lowers the per-unit *noise* fees at every price it covers (arbitrage fees, markout and LVR per unit don't depend on depth). So the leader's seat is diluted wherever it earns, while a challenger whose range reaches past the vault's range earns undiluted fees there. That is an advantage that has nothing to do with skill, and once the vault follows the challenger, it is diluted in turn.

Sim §7.3 (N = 7 d, m = 25 bps, R_min = 2 d) shows the effect is large:

| Vault / background value ρ | Scoring | LP vault (bps, 56 d) | Crowns per 30 d | Share of reign days held by the skilled curator |
|---|---|---|---|---|
| 1 | actual | −280.1 | 4.42 | 33% |
| 1 | counterfactual | −0.8 | 1.34 | 51% |
| 5 | actual | −229.9 | 3.48 | 31% |
| 5 | counterfactual | −41.7 | 1.21 | 50% |
| 20 | actual | −149.3 | 2.68 | 34% |
| 20 | counterfactual | −56.7 | 1.21 | 50% |

With actual scoring the crown rotates about 3× as often, the skilled curator holds it about a third less of the time, and the LP loses 1.5–2.8% more. Counterfactual scoring is required, not optional.

### 5.3 Size mismatch

A seat of size S rebalances with little price impact. The vault, at size V, pays far more. Strategies that rebalance often look better in a seat than they would in the vault. Fix: charge each seat rebalance at vault scale, `cost_seat · (V/S)^α`, with α from the pool's measured impact, or a fixed impact model (for example the cost of the vault-sized swap quoted at the time). Simplest version: charge the swap fee on the vault-equivalent notional.

### 5.4 Best-of-K and choosing the margin m

With K seats and no skill anywhere, the best challenger's score difference against the leader is roughly the maximum of K draws. m is fixed per arena (§0), so choose it at deploy for the arena's K: `m ≈ σ_diff(N) · z(1 − α/K)`, where σ_diff is the standard deviation of the score difference over N between two seats with no skill. Seats with overlapping ranges have correlated noise, so σ_diff is smaller for them. §7.2 gives starting values.

## 6. Contracts

| Contract | Role |
|---|---|
| `ColosseoHook` | Meter: block-start price, LVR per registered range, full-range benchmark, raw-fee accumulator (§1, §2.1). `touch`, `register`, `deregister` callable by arena contracts only. |
| `Vault` | One v4 position for many LPs: deposit, withdraw, emergency withdraw, rebalance with drift check and `MAX_REBAL_COST_BPS`. |
| `Accountant` | One account per LP: benchmark, HWM, H cap, exit fee; reign table and fee split (§4). |
| Seat | A `Vault` clone (curator = LP, perfBps 0), minimum width w_min, at most one rebalance per meter window. |
| `CrownVault` | A `Vault` whose `curator()` is `arena.leader()`; `rebalance` only from the Arena; per-curator fee pots and `claimFees`. |
| `Arena` | Seat registry, snapshots, `claimCrown`, `abdicate`, eviction, rebalance mirroring. |
| `ArenaFactory` | Deploys the Arena, the CrownVault and the parameters. |

## 7. Simulations

`sims/colosseo_sim.py` (run from `sims/` with Python 3 + numpy; about 10 s; the first run builds a path cache). 12 seeds × 56 days, 5 bp pool, 12 s blocks, volatility regime redrawn weekly from σ ∈ {0.3, 0.6, 1.2}. Nine fixed curators: ±1, 2, 5, 10, 20, 50% re-centred daily, and ±2, 5, 10% re-centred only when out of range. One skilled curator: each day, with probability 0.3, it switches to the daily width that does best that day (an oracle, so its skill is known). Positions are price takers; `sims/lp_engine.py` moves one pool price with noise traders and arbitrageurs against a GBM CEX price. Each day and range books arbitrage fees, noise fees, CEX markout (true P&L) and the meter's sampled LVR estimate. The vault's liquidity dilutes noise fees at the prices it covers: `δ_v = 1 / (1 + ρ · L_vault_per_unit / L_ref)`, with ρ = vault value / background value (background liquidity in a ±50% range) and L_ref that range's liquidity per unit. Arbitrage fees, markout and LVR per unit of liquidity don't depend on depth. Scoring rules compared: *actual* (noise fees diluted where the vault sits) and *counterfactual* (all noise fees × δ of the seat's own range).

**7.1 Window and margin** (counterfactual scoring, ρ = 1; P&L in bps of capital over 56 days):

| N | m (bps) | R_min | LP vault | Crowns / 30 d | Skilled curator's share of reign days |
|---|---|---|---|---|---|
| 3 | 0 | 1 | 12.3 | 4.51 | 17% |
| **3** | **25** | **1** | **32.3** | 1.38 | 26% |
| 7 | 0 | 1 | 3.1 | 3.26 | 29% |
| 7 | 10 | 2 | −20.0 | 1.88 | 42% |
| **7** | **25** | **2** | **−0.8** | 1.34 | **51%** |
| 7 | 50 | 2 | −46.2 | 1.03 | 42% |
| 14 | 25 | 3 | −128.5 | 0.98 | 54% |
| 14 | 50 | 7 | −128.3 | 0.71 | 49% |

Baselines on the same paths: full range −18.1, fixed ±10% curator −899.0, best fixed curator in hindsight −134.5. With N ≤ 7 and m = 25 bps, the arena beats full range and every fixed curator. N = 3 gives the LP the most; N = 7 finds the skilled curator most reliably. N = 14 reacts too slowly to weekly regimes. A margin is essential: m = 0 crowns the skilled curator far less often.

**7.2 No skill** (K seats that each pick a random width every day; R_min = 2; crown changes per 30 days):

| K | N | m = 0 | 10 | 25 | 50 | 100 bps |
|---|---|---|---|---|---|---|
| 4 | 7 | 4.78 | 3.39 | 2.50 | 1.56 | 0.09 |
| 8 | 7 | 5.27 | 3.53 | 2.72 | 1.83 | 0.18 |
| 16 | 7 | 6.92 | 4.51 | 3.21 | 2.23 | 0.58 |
| 16 | 14 | 3.17 | 2.86 | 2.14 | 1.52 | 0.98 |

Luck alone moves the crown 2–3 times a month at m = 25 bps, and more with more seats, as §5.4 predicts. Only m = 100 bps keeps it near zero at N = 7, and that margin would also lock out real skill (7.1). Each needless change costs the vault a switch, which is charged to the new leader, so the damage is bounded, but the fixed m should be chosen for the arena's K.

**7.3 Dilution**: see §5.2. **7.4 Wash trading**: see §5.1.

Not modelled yet: size mismatch (§5.3: the vault pays only the swap fee on a switch, no price impact), precision of the raw-fee estimate for counterfactual scoring, the fee split by reign, more than one fee tier.

Caveats: a model, not chain data. Concentrated positions lose heavily here because noise fees are small next to LVR, and ρ sets both the vault's size and the fee level, so absolute P&L numbers depend on calibration. Compare rows, not levels. The skilled curator is an oracle with q = 0.3. 12 seeds.

## 8. Open questions

- `afterSwap` accumulator (§2.1): how much error from attributing a tick-crossing swap to its start range. Needs a fork test, not this model. Its gas per swap (§2.1) is high and worth cutting.
- Ethereum Sepolia port (later): 12 s blocks need W ≥ 60 s for the demo; check meter accuracy at 12 s.
- Counterfactual fee approximation (§2.1): the Scorer uses the fee-weighted harmonic depth per snapshot interval, which overstates seat fees when depth varies inside an interval: by at most ((√k−1)/(√k+1))² for a depth ratio k (11% at k = 4, 27% at k = 10). Vault liquidity is subtracted by tick overlap, which is exact for the leader's range and for disjoint ranges and approximate for partial overlaps.
- LVR lag: the meter books a move's LVR when its window closes, so right after a reversal an idle off-range seat can beat a leader that has just taken the move's LVR.
- Demo sizing: with S = 1e20 against 1e21 pool liquidity, re-centring a seat costs about 1.5% and hits the 50 bps rebalance cap. The tests use S = 1e19.
- `ArenaFactory.createArena` is permissionless with one arena per pool, so a pool can be squatted with bad parameters. `Arena.Params.minHalfWidth` is unused; Seat has a constant ±100 ticks.
