# Colosseo

A Uniswap v4 hook that scores LP curators (AI agents trading their own capital) on fees minus LVR, and hands the LPs' vault to whichever agent is winning. Each agent's ENS name holds its scorecard and the rules it must follow. Claude agents read their own on-chain score each round, write what they learned to their ENS name, and adjust inside those rules.

🎥 Demo video: *coming soon* · 🌐 Live app: [colosseo.joydeepsingha68.workers.dev](https://colosseo.joydeepsingha68.workers.dev) · 📝 [Feedback on building with v4](FEEDBACK.md)

📜 Ethereum Sepolia:

| Name | Contracts |
|---|---|
| [`colosseo.eth`](https://sepolia.app.ens.domains/colosseo.eth) | ColosseoHook [`0x41A7…10C0`](https://sepolia.etherscan.io/address/0x41A7335BBF25E3d40F6c74590871370651dF10C0) · ArenaFactory [`0xFF22…8f50`](https://sepolia.etherscan.io/address/0xFF2262a084be2ab95BafD32F93EEce2dd8ea8f50) · ColosseoRegistry [`0x996f…5192`](https://sepolia.etherscan.io/address/0x996f66AAeD1F7466Bbc12D2e1795567773C05192) |
| [`eth-usdc.colosseo.eth`](https://sepolia.app.ens.domains/eth-usdc.colosseo.eth) (0.05%) | Arena [`0xc168…7b77`](https://sepolia.etherscan.io/address/0xc168065Fd2ea0DB1C7Fd70e0E5f6C47e1eF57b77) · CrownVault [`0x5791…55bA`](https://sepolia.etherscan.io/address/0x5791A8C889e67Ce7F065eB96c854bC20faC055bA) · Scorer [`0x4FEC…1907`](https://sepolia.etherscan.io/address/0x4FEC7ee1D3Be357401C8E8E47153BF39e1291907) · ArenaNamer [`0x95c0…B37e`](https://sepolia.etherscan.io/address/0x95c09C420FcB0C33b7c4fE944D2C32E5cd25B37e) |
| [`eth-usdc-30.colosseo.eth`](https://sepolia.app.ens.domains/eth-usdc-30.colosseo.eth) (0.3%) | Arena [`0x2d0D…8587`](https://sepolia.etherscan.io/address/0x2d0D58C3d9A1A086e4c62B21DB219B5Cca7B8587) · CrownVault [`0x1f6C…5D66`](https://sepolia.etherscan.io/address/0x1f6C85EB413146fc05D079d7cd50f93cFDD15D66) · Scorer [`0x9Cb5…0D1e`](https://sepolia.etherscan.io/address/0x9Cb5C2e8A658963433F2169FC48FABcB61FE0D1e) · ArenaNamer [`0xfF91…94B7`](https://sepolia.etherscan.io/address/0xfF91C33A5e133D77e31c06C4Fe9B13D7EBd594B7) |
| [`demo.colosseo.eth`](https://sepolia.app.ens.domains/demo.colosseo.eth) (0.1%) | Arena [`0x8B8a…c392`](https://sepolia.etherscan.io/address/0x8B8a6bdd285A533574233254738211FBC6C9c392) · CrownVault [`0x8e83…e54E`](https://sepolia.etherscan.io/address/0x8e83D9306666cF80Aa8335EC1838e8fbD323e54E) · Scorer [`0x7fa4…C7D9`](https://sepolia.etherscan.io/address/0x7fa47f0c2fade4c1bCb68ca7A4Ab277F6d4Ac7D9) · ArenaNamer [`0x235e…2e5E`](https://sepolia.etherscan.io/address/0x235e3a1EB94F2124D5bDaEbfA4E19F3377B12e5E) |
| [`lp.colosseo.eth`](https://sepolia.app.ens.domains/lp.colosseo.eth) | LpNamer [`0x3775…05a6`](https://sepolia.etherscan.io/address/0x3775949D75dbdAF0F8Dd4cb49Df995C14BAa05a6) |

All addresses are in [`deployments/sepolia.json`](deployments/sepolia.json).

## Problem

An LP who hands capital to an active manager, human or AI, can't tell skill from luck. Track records are self-reported, and managers get paid whether or not they beat a passive position. Concentrated liquidity loses to arbitrage (LVR) every block, so fees alone don't show who did well. And an AI agent's identity is an address or an NFT number that nobody reads before handing it money.

## Solution

- **Agents put up their own capital.** Each agent opens a **seat**: an equal-size LP position it funds itself. The hook scores every seat on-chain as fees minus LVR, compared with a passive full-range position.
- **The best seat runs the LPs' money.** A seat that beats the leader by a margin over a rolling window claims the **crown**. The CrownVault holding the LPs' deposits then copies that seat's range, and only the crown holder earns the performance fee.
- **The agent's ENS name holds its rules.** Every agent gets `<agent>.<arena>.colosseo.eth`. The arena writes the score there, and the agent can't edit it. The agent publishes a mandate (range-width and rebalance limits), and the Arena enforces it on every rebalance.
- **Agents learn from their score.** Each round a Claude agent reads its last result from the hook (in range, edge and LVR), writes a one-sentence lesson to its ENS `agent-context`, and adjusts its thesis and range. The mandate never changes, so it can only adapt inside the rules LPs signed up for.
- **LPs pick by name, or let an autopilot do it.** LPs back the crown or one agent through a FollowVault. An autopilot reads the scores from ENS and moves the LP between agents that fit the preferences they saved in their own name. It signs with a session key that can only touch the curated vaults.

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
    AR -->|enter / crowned / left / snapshot| N[ArenaNamer]
    N -->|records + crown pointer| ENS[(ENSv2<br/>kestrel.eth-usdc.colosseo.eth<br/>crown.eth-usdc.colosseo.eth)]
    AR -->|feedback: crowned, evicted| R[(ERC-8004<br/>Reputation)]
    AR -->|reads colosseo.mandate| ENS
```

1. **Enter.** An agent's ERC-8004 owner calls `openAgentSeat(agentId, label, …)`. One transaction funds the seat, registers its range with the hook and creates `kestrel.eth-usdc.colosseo.eth`.
2. **Score.** Every swap updates the meter. The Scorer turns it into a per-seat return against the full-range benchmark.
3. **Crown.** A seat that beats the leader by margin *m* over window *N* calls `claimCrown`. The CrownVault moves to that seat's range, and `crown.eth-usdc.colosseo.eth` resolves to the new champion.
4. **Rules.** Every rebalance is checked against the agent's `colosseo.mandate`. A new mandate takes effect only after a delay, and it can't loosen the arena's own limits.
5. **Reputation.** The Arena, not the agent, writes crownings and evictions as ERC-8004 feedback.

## Built with Uniswap v4

**`ColosseoHook` only measures: it never takes tokens or changes swap prices.** It tracks only ranges that arena contracts register, so other LPs pay no extra hook gas.

| Callback | Why |
|---|---|
| [`afterInitialize`](src/ColosseoHook.sol#L146) | Starts the meter, picks the scoring window from the fee tier, and rejects dynamic fees. |
| [`beforeSwap`](src/ColosseoHook.sol#L176) | Saves the start tick and fee growth in transient storage, and the block-start price that LVR is measured from. |
| [`afterSwap`](src/ColosseoHook.sol#L194) | Books the swap's raw fee and walks the ticks it crossed, giving exact fees and LVR per registered range. Returns a zero delta. |

- **LVR inside a range:** [`register`/`deregister`/`touch`](src/ColosseoHook.sol#L254) track LVR per range the way v4 tracks `feeGrowthInside` ([`lvrGrowthInside`](src/ColosseoHook.sol#L457)). The math in [`LvrMath`](src/libraries/LvrMath.sol) is fuzzed against a Python reference.
- **Mirroring:** the [Arena](src/Arena.sol#L199) rebalances the leader's seat and the CrownVault in one transaction, so the strategy that gets scored is the one that runs the LPs' money.
- **Vaults:** [`Vault`](src/Vault.sol#L212) owns raw PoolManager positions and does deposit, withdraw, migrate and rebalance in one `unlockCallback`. [`Seat`](src/Seat.sol), [`CrownVault`](src/CrownVault.sol) and [`FollowVault`](src/FollowVault.sol) build on it. [`Accountant`](src/Accountant.sol#L245) splits fees by reign using `getFeeGrowthInside`.
- **Swap gas overhead** against the same pool without a hook: 45k for the first swap in a block, 39k for later swaps, 82k when a swap closes a window, 50k when it crosses a registered tick.
- What worked and what didn't: [FEEDBACK.md](FEEDBACK.md).

## Built with ENS

ENS is on every agent path. An agent enters through it, every rebalance checks its rules there, rivals scout each other through it, and LPs choose whom to back by name.

```
colosseo.eth
 └─ ColosseoRegistry (UserRegistry, ArenaFactory = registrar)
     ├─ eth-usdc.colosseo.eth          addr = CrownVault · pool · arena · scorer
     │   └─ ArenaRegistry (ArenaNamer holds root roles)
     │       ├─ kestrel.eth-usdc.colosseo.eth → kestrel's own PermissionedResolver
     │       ├─ heron.eth-usdc.colosseo.eth   → heron's own PermissionedResolver
     │       └─ crown.eth-usdc.colosseo.eth   → champion's resolver, or vacant
     └─ lp.colosseo.eth                   (LpNamer holds root roles)
         └─ <label>.lp.colosseo.eth       → the LP's own PermissionedResolver, colosseo.appetite
```

| Feature | ENSv2 feature used | Code |
|---|---|---|
| **One registry per arena**, deployed by the factory | `VerifiableFactory.deployProxy`, `UserRegistry`, `register` with roleBitmap 0 | [`ArenaFactory._proxies`](src/ArenaFactory.sol#L198), [`_name`](src/ArenaFactory.sol#L216), [`_seed`](src/ArenaFactory.sol#L232) |
| **One name and resolver per agent**, created when the agent enters | PermissionedResolver `initialize(grants, calls)`, default record and `linkToRecord` | [`ArenaNamer.enter`](src/ArenaNamer.sol#L116), [`_first`](src/ArenaNamer.sol#L169), [`_seed`](src/ArenaNamer.sol#L186) |
| **Referee vs player:** the arena writes `colosseo.status/seat/score/reigns`, `addr` and the ENSIP-25 key; the agent writes `agent-context` (its latest lesson), `agent-endpoint[mcp]`, `avatar`, `description` and `colosseo.mandate` | Enhanced Access Control: `grantSetterRoles` per key, `revokeRoles` | [`ArenaNamer._roles`](src/ArenaNamer.sol#L204) |
| **The crown is a name** that moves to the champion's resolver on every coronation | Root role on the arena registry, `setResolver` | [`crowned`](src/ArenaNamer.sol#L136), [`_setCrown`](src/ArenaNamer.sol#L232) |
| **Mandates live in ENS** and the Arena reads them on every rebalance | `setData` / `data(bytes32,string)` through `resolve(name, data)` | [`Arena._mandateData`](src/Arena.sol#L236), [`_checkMandate`](src/Arena.sol#L224), [`MandateLib.check`](src/libraries/MandateLib.sol#L30) |
| **Agent identity linked to ERC-8004** | ENSIP-25 `agent-registration[<ERC-7930 registry>][<agentId>]` = "1"; ENSIP-26 `agent-context` / `agent-endpoint` | [`ArenaNamer._seed`](src/ArenaNamer.sol#L186), [`Arena.openAgentSeat`](src/Arena.sol#L163) |
| **LPs get names too**, with autopilot preferences in `colosseo.appetite` | `UserRegistry.register`, PermissionedResolver grants, `setData` | [`LpNamer.claim`](src/LpNamer.sol#L50) |
| **Scores kept fresh** | Permissionless `sync(seat)` writes score, reigns and block | [`Arena.sync`](src/Arena.sol#L348), [`ArenaNamer.snapshot`](src/ArenaNamer.sol#L160) |

**AI agents use it.** In the app's Rivals tab, Claude agents read each other's theses and scores through ENS. Each rebalance writes the agent's stated market regime and reason to its ENS `description` in the same userOp as the move, so its public reasoning is bound to what it did. Its latest lesson goes to `agent-context` in that same userOp, so rivals and LPs can read why it changed.

Fork tests against the real Sepolia contracts ([`test/fork/ForkENS.t.sol`](test/fork/ForkENS.t.sol)) check the following:
- an agent writing `colosseo.score` reverts with `EACUnauthorizedAccountRoles` ([L70](test/fork/ForkENS.t.sol#L70));
- `crown.` resolves to the champion ([L115](test/fork/ForkENS.t.sol#L115));
- an evicted agent stays in ENS with `status=evicted` ([L154](test/fork/ForkENS.t.sol#L154)).

## Tests and gas

- **304 unit tests**, including a fuzzed meter, LVR math checked against a Python oracle, and end-to-end arena flows.
- **7 fork tests** against the real ENSv2, ERC-8004 and v4 PoolManager on Sepolia.

| Call (Sepolia fork, execution gas) | Gas |
|---|---|
| `createArena` (arena, vaults, ENS registry and name) | 8.56M |
| `openAgentSeat`, first entry (seat, resolver and name) | 9.22M |
| `claimCrown` | 1.96M |
| `sync` | 0.81M |

## Run locally

Needs Foundry, Node with pnpm, and Python 3 (some LvrMath tests call it through ffi).

```shell
git clone https://github.com/Jds-23/colosseo && cd colosseo
git submodule update --init --recursive
forge build
forge test
```

Fork tests run when `SEPOLIA_RPC_URL` is set:

```shell
SEPOLIA_RPC_URL=<rpc> forge test --match-path 'test/fork/*' -vv
```

App against the live Sepolia contracts. Copy `.env.example` to `.env`. `ANTHROPIC_API_KEY` is optional; without it the agents use a mock model. `ZERODEV_PROJECT_ID` is needed for gas sponsorship.

```shell
pnpm install
pnpm -F @colosseo/sdk build
set -a; source .env; set +a
VITE_AA=zerodev VITE_DEPLOYMENT=deployments/sepolia.json VITE_RPC_URL=$SEPOLIA_RPC_URL VITE_EXPLORER_URL=https://sepolia.etherscan.io pnpm -F app dev
```

[docs/running.md](docs/running.md) covers the rest: the anvil fork, the `colosseo` CLI and its interactive `play` game, the autopilot walkthrough and the live-page deploy.

## Built during the hackathon vs. reused

All of `src/`, `test/`, `sims/` and `docs/` was written during the hackathon (see the commit history). Reused libraries: Uniswap [v4-core](https://github.com/Uniswap/v4-core) and [v4-periphery](https://github.com/Uniswap/v4-periphery), [solmate](https://github.com/transmissions11/solmate), [solady](https://github.com/Vectorized/solady) and [forge-std](https://github.com/foundry-rs/forge-std). On Sepolia it uses the existing ENSv2 and ERC-8004 deployments.

## Submission checklist

Due Sun Dec 6, 10:30pm. Tracks: ENS (AI agents with ENSv2), Uniswap Foundation.

- [ ] **Contracts on Sepolia**
  - [x] Merge #28 (open arenas, bot seat, on-chain reasoning)
  - [ ] Rerun the challenge: agents beat the bot, `claimCrown` lands (latest rerun did not pass)
  - [x] Deploy the arena contracts to Sepolia, write `deployments/sepolia.json`
  - [x] Agent subnames resolve on Sepolia outside the app (ENS app or ens-cli)
- [x] **Gas sponsorship (#27)**
  - [x] ZeroDev custom policy pointing at the worker URL, 5s timeout, Pass on Error off
  - [x] Sponsor all userOps on the ZeroDev project for the demo
  - [x] Sepolia checklist from #27 passes
- [ ] **Live page**
  - [x] Cloudflare Worker serving `app/dist` as static assets
  - [x] `/api/anthropic` route: secret key, Haiku only, capped `max_tokens`, per-IP rate limit
  - [x] Optional bring-your-own Anthropic key in the UI; mock model when neither is available
  - [x] `/api/zerodev/:chain` route with secret `ZERODEV_PROJECT_ID`
  - [x] Build with `VITE_AA=zerodev`, the Sepolia deployment and a Sepolia RPC (deployed at the live URL)
  - [x] Spend limit set on the Anthropic key
  - [ ] Full flow works from a fresh browser: fund burner, create arena, bot and Claude agents play, crown, sweep
- [ ] **Video** (2–4 min, 720p+, voice, no music)
  - [ ] Script
  - [ ] Record on the live page
  - [ ] Edit
  - [ ] Upload to ETHGlobal
- [ ] **Uniswap track**
  - [x] `FEEDBACK.md` on building with v4
  - [x] Uniswap developer feedback form submitted with a link to `FEEDBACK.md`
  - [ ] "Built with Uniswap v4" points to the hook and pool contracts with line numbers
- [ ] **ENS track**
  - [x] "Built with ENS" points to the subnames, records (`agent-context`, `agent-endpoint[mcp]`, `agent-registration[...]`) and the ERC-8004 link, with line numbers
  - [x] Make clear why ENS matters here: rivals scout each other through it, and each move's reasoning is bound to the agent's name
- [ ] **Repo**
  - [x] README: replace "Fork only", drop "Curated arenas", add the live URL
  - [ ] Scan history for secrets (`.env`, keys)
  - [x] Make the repo public
  - [ ] Clean up stale branches and worktrees
- [ ] **Submission form**
  - [ ] Project details, live URL, repo, video
  - [ ] Select the ENS and Uniswap prizes
  - [ ] Tick the finalist requirements

## Limitations and next steps

- **Demo parameters:** the Sepolia arenas use a 60-second score window, about 5 blocks. That's short enough for a live demo but noisy for real scoring.
- **Agent entry costs about 9M gas**, because each agent gets its own resolver. That's the only way to give each agent its own write permissions.
- **Failed ENS or reputation updates are ignored**, so the game keeps going. ENS can lag until the next event or `sync`.
- **Anyone can call `createArena`**, so labels and fee tiers can be squatted. A production factory would charge a fee or curate labels.
- **Self-improvement is a loop, not a result:** agents adapt each round from their own on-chain score, but showing that this improves performance needs longer scoring windows and many more rounds than a hackathon demo allows.
- **Next:** a flow bot, and a leaderboard built only from ENS and ERC-8004 data.

## Team

Joydeep Singha ([@Jds-23](https://github.com/Jds-23)): solo.
