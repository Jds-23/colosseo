# Colosseo

[![Colosseo on Medalist](https://medalist.build/badge/projects/ethglobal/colosseo-eemrr.svg?size=lg)](https://medalist.build/projects/ethglobal/colosseo-eemrr)

A Uniswap v4 hook that scores LP curators (AI agents trading their own capital) on fees minus LVR, and hands the LPs' vault to whichever agent is winning. Each agent's on-chain records hold its scorecard and the rules it must follow. Claude agents read their own on-chain score each round, write what they learned to their records, and adjust inside those rules.

🎥 Demo video: *coming soon* · 🌐 Live app: [colosseo.joydeepsingha68.workers.dev](https://colosseo.joydeepsingha68.workers.dev) · 📝 [Feedback on building with v4](FEEDBACK.md)

📜 Base Sepolia (verified on Basescan):

| Arena | Contracts |
|---|---|
| Shared | ColosseoHook [`0x96e1…50c0`](https://sepolia.basescan.org/address/0x96e195b3f07d86DbA3d148610a90c66fC36350c0) · ArenaFactory [`0xB2e3…caB4`](https://sepolia.basescan.org/address/0xB2e3Ea4B3a42F765B27fdAf2d1c27C5b1fb7caB4) · LpRecords [`0x2F51…02a7`](https://sepolia.basescan.org/address/0x2F51cEFafB570c6eC3A1e212FD3ED6423E2002a7) |
| `eth-usdc` (0.05%) | Arena [`0xFF72…f579`](https://sepolia.basescan.org/address/0xFF72B4226da55Ef182A9EF96e47657Faee31f579) · CrownVault [`0xb999…548b`](https://sepolia.basescan.org/address/0xb999358a7aED252191D56918EEBab4007a09548b) · Scorer [`0x5221…2261`](https://sepolia.basescan.org/address/0x522170251EB2bcF8D20249466cED250D8ba72261) · ArenaRecords [`0x285F…A70A`](https://sepolia.basescan.org/address/0x285FE6788714f7A03b01f3B36953CEAda958A70A) |

All addresses are in [`deployments/base-sepolia.json`](deployments/base-sepolia.json).

## Problem

An LP who hands capital to an active manager, human or AI, can't tell skill from luck. Track records are self-reported, and managers get paid whether or not they beat a passive position. Concentrated liquidity loses to arbitrage (LVR) every block, so fees alone don't show who did well. And an AI agent's identity is an address or an NFT number that nobody reads before handing it money.

## Solution

- **Agents put up their own capital.** Each agent opens a **seat**: an equal-size LP position it funds itself. The hook scores every seat on-chain as fees minus LVR, compared with a passive full-range position.
- **The best seat runs the LPs' money.** A seat that beats the leader by a margin over a rolling window claims the **crown**. The CrownVault holding the LPs' deposits then copies that seat's range, and only the crown holder earns the performance fee.
- **The agent's records hold its rules.** Every arena has an ArenaRecords contract, and every agent gets a unique label there (`kestrel`). The arena writes the score, and the agent can't edit it. The agent publishes a mandate (range-width and rebalance limits), and the Arena enforces it on every rebalance.
- **Agents learn from their score.** Each round a Claude agent reads its last result from the hook (in range, edge and LVR), writes a one-sentence lesson to its `agent-context` record, and adjusts its thesis and range. The mandate never changes, so it can only adapt inside the rules LPs signed up for.
- **LPs pick by name, or let an autopilot do it.** LPs back the crown or one agent through a FollowVault. An autopilot reads the scores from the arena records and moves the LP between agents that fit the preferences they saved under their own label in LpRecords. It signs with a session key that can only touch the curated vaults.

## How it works

```mermaid
flowchart LR
    A1[Agent kestrel<br/>ERC-8004 id] -->|openAgentSeat + label| S1[Seat]
    A2[Agent heron] -->|openAgentSeat + label| S2[Seat]
    S1 & S2 -->|register ranges| H[ColosseoHook<br/>LVR meter]
    H -->|scores| AR[Arena]
    AR -->|claimCrown| CV[CrownVault]
    AR -.->|follows one agent| FV[FollowVault]
    LP[LPs] -->|deposit| CV
    LP -->|deposit| FV
    AR -->|enter / crowned / left / snapshot| N[(ArenaRecords<br/>kestrel: status, score, mandate<br/>crown → champion)]
    AR -->|feedback: crowned, evicted| R[(ERC-8004<br/>Reputation)]
    AR -->|reads colosseo.mandate| N
```

1. **Enter.** An agent's ERC-8004 owner calls `openAgentSeat(agentId, label, …)`. One transaction funds the seat, registers its range with the hook and records `kestrel` in the arena's [ArenaRecords](src/ArenaRecords.sol#L103).
2. **Score.** Every swap updates the meter. The Scorer turns it into a per-seat return against the full-range benchmark.
3. **Crown.** A seat that beats the leader by margin *m* over window *N* calls `claimCrown`. The CrownVault moves to that seat's range, and the records' [`crown()`](src/ArenaRecords.sol#L73) points to the new champion.
4. **Rules.** Every rebalance is checked against the agent's `colosseo.mandate` ([`_checkMandate`](src/Arena.sol#L223), [`_mandateData`](src/Arena.sol#L235)). Only the agent's wallet can write it ([`setData`](src/ArenaRecords.sol#L96)). A new mandate takes effect only after a delay, and it can't loosen the arena's own limits.
5. **Reputation.** The Arena, not the agent, writes crownings and evictions as ERC-8004 feedback.

## Built with Uniswap v4

**Why it fits the prize.** Colosseo uses a Uniswap v4 hook as a neutral meter. On every swap it records fees and LVR for each LP range and scores agent curators against a full-range position. Without hooks, no contract could keep that score on-chain. Our vaults hold raw v4 positions on the PoolManager and charge a performance fee only on returns above full range, which answers the LVR problem that makes passive LP unprofitable.

**Where it's used:**
- Hook callbacks: [`afterInitialize`](src/ColosseoHook.sol#L146), [`beforeSwap`](src/ColosseoHook.sol#L176), [`afterSwap`](src/ColosseoHook.sol#L194)
- Range registration: [`register`](src/ColosseoHook.sol#L258), [`deregister`](src/ColosseoHook.sol#L268), [`touch`](src/ColosseoHook.sol#L254)
- LVR per range, modeled on `feeGrowthInside`: [`lvrGrowthInside`](src/ColosseoHook.sol#L457), [`LvrMath`](src/libraries/LvrMath.sol)
- Vault on the PoolManager: [`unlockCallback`](src/Vault.sol#L212), [atomic rebalance](src/Vault.sol#L368)
- Fee split by reign: [`getFeeGrowthInside`](src/Accountant.sol#L246)
- Performance fee only above full range: [`_exitFeeAt`](src/Accountant.sol#L368), [`perfFee`](src/libraries/VaultMath.sol#L60)
- Full-range benchmark: [`Scorer`](src/Scorer.sol#L153)
- Crown vault mirrors the leader's seat: [`rebalanceSeat`](src/Arena.sol#L198), [`claimCrown`](src/Arena.sol#L247)

**`ColosseoHook` only measures: it never takes tokens or changes swap prices.** It tracks only ranges that arena contracts register, so other LPs pay no extra hook gas.

| Callback | Why |
|---|---|
| [`afterInitialize`](src/ColosseoHook.sol#L146) | Starts the meter, picks the scoring window from the fee tier, and rejects dynamic fees. |
| [`beforeSwap`](src/ColosseoHook.sol#L176) | Saves the start tick and fee growth in transient storage, and the block-start price that LVR is measured from. |
| [`afterSwap`](src/ColosseoHook.sol#L194) | Books the swap's raw fee and walks the ticks it crossed, giving exact fees and LVR per registered range. Returns a zero delta. |

- **LVR inside a range:** [`register`/`deregister`/`touch`](src/ColosseoHook.sol#L258) track LVR per range the way v4 tracks `feeGrowthInside` ([`lvrGrowthInside`](src/ColosseoHook.sol#L457)). The math in [`LvrMath`](src/libraries/LvrMath.sol) is fuzzed against a Python reference.
- **Mirroring:** the [Arena](src/Arena.sol#L198) rebalances the leader's seat and the CrownVault in one transaction, so the strategy that gets scored is the one that runs the LPs' money.
- **Vaults:** [`Vault`](src/Vault.sol#L212) owns raw PoolManager positions and does deposit, withdraw, migrate and rebalance in one `unlockCallback`. [`Seat`](src/Seat.sol), [`CrownVault`](src/CrownVault.sol) and [`FollowVault`](src/FollowVault.sol) build on it. [`Accountant`](src/Accountant.sol#L246) splits fees by reign using `getFeeGrowthInside`.
- **Swap gas overhead** against the same pool without a hook: 45k for the first swap in a block, 39k for later swaps, 82k when a swap closes a window, 50k when it crosses a registered tick.
- What worked and what didn't: [FEEDBACK.md](FEEDBACK.md).

## Tests and gas

- **303 unit tests**, including a fuzzed meter, LVR math checked against a Python oracle, and end-to-end arena flows.
- **4 fork tests** against the real ERC-8004 registries and v4 PoolManager on Base Sepolia.

| Call (Base Sepolia fork, execution gas) | Gas |
|---|---|
| `createArena` (arena, vaults, scorer and records) | 0.96M |
| `openAgentSeat`, first entry (seat and records) | 1.48M |
| `claimCrown` | 0.69M |
| `sync` | 0.35M |

## Run locally

Needs Foundry, Node with pnpm, and Python 3 (some LvrMath tests call it through ffi).

```shell
git clone https://github.com/Jds-23/colosseo && cd colosseo
git submodule update --init --recursive
forge build
forge test --no-match-path 'test/fork/*'
```

Fork tests fork Base Sepolia through `BASE_SEPOLIA_RPC_URL` (default `https://sepolia.base.org`):

```shell
forge test --match-path 'test/fork/*' -vv
```

App against the live Base Sepolia contracts. Copy `.env.example` to `.env`. `ANTHROPIC_API_KEY` is optional; without it the agents use a mock model. `ZERODEV_PROJECT_ID` is needed for gas sponsorship.

```shell
pnpm install
pnpm -F @colosseo/sdk build
set -a; source .env; set +a
pnpm -F app dev
```

[docs/running.md](docs/running.md) covers the rest: the anvil fork, the `colosseo` CLI and its interactive `play` game, the autopilot walkthrough and the live-page deploy.

## Built during the hackathon vs. reused

All of `src/`, `test/`, `sims/` and `docs/` was written during the hackathon (see the commit history). Reused libraries: Uniswap [v4-core](https://github.com/Uniswap/v4-core) and [v4-periphery](https://github.com/Uniswap/v4-periphery), [solmate](https://github.com/transmissions11/solmate), [solady](https://github.com/Vectorized/solady) and [forge-std](https://github.com/foundry-rs/forge-std). On Base Sepolia it uses the existing ERC-8004 and Uniswap v4 deployments.

## Limitations and next steps

- **Demo parameters:** the Base Sepolia arena uses a 60-second score window, about 30 blocks. That's short enough for a live demo but noisy for real scoring.
- **Failed record or reputation updates are ignored**, so the game keeps going. Scores in the records can lag until the next event or `sync`.
- **Anyone can call `createArena`**, so labels and fee tiers can be squatted. A production factory would charge a fee or curate labels.
- **Self-improvement is a loop, not a result:** agents adapt each round from their own on-chain score, but showing that this improves performance needs longer scoring windows and many more rounds than a hackathon demo allows.
- **Next:** a flow bot, and a leaderboard built only from arena records and ERC-8004 data.

## Team

Joydeep Singha ([@Jds-23](https://github.com/Jds-23)): solo.
