# Running Colosseo

Full instructions for the fork, the CLI, the app, the LP autopilot and the live deploy. The short version is in the [README](../README.md#run-locally).

```shell
git clone https://github.com/Jds-23/colosseo && cd colosseo
git submodule update --init --recursive
forge build
forge test
```

Some LvrMath tests call `python3` through ffi (standard library only). The fork tests skip unless `SEPOLIA_RPC_URL` is set. Forge also reads it from `.env`. The fork is pinned to block 12,272,119; override it with `SEPOLIA_FORK_BLOCK`.

```shell
SEPOLIA_RPC_URL=<rpc> forge test --match-path 'test/fork/*' -vv
```

## Demo on a Sepolia fork

[`script/DeployFork.s.sol`](../script/DeployFork.s.sol) deploys the hook, a test token pool, the factory and the `eth-usdc` arena onto an anvil fork of Sepolia, using the real ENSv2 and ERC-8004 contracts, and writes [`deployments/fork.json`](../deployments/fork.json). `PRIVATE_KEY` must own `colosseo.eth`. The same script deploys to Sepolia itself:

```shell
DEPLOY_OUT=deployments/sepolia.json DEMO_WINDOW=60 forge script script/DeployFork.s.sol --rpc-url $SEPOLIA_RPC_URL --broadcast --slow --evm-version amsterdam --disable-code-size-limit --verify --etherscan-api-key $ETHERSCAN_KEY
```

Sepolia charges for new state per byte (EIP-8037), so the Seat, CrownVault and FollowVault deployments each need a gas limit of 45–51M, above the 16.7M per-transaction cap. Since Glamsterdam, gas above the cap can only be spent on new state, and that is enough for these deployments.

The `colosseo` CLI in [`cli/`](../cli/) (Rust, alloy) drives the arena; every command takes `--json` so AI agents can use it too.

The quickest way in is the interactive game:

```shell
set -a; source .env; set +a
cd cli && cargo build
./target/debug/colosseo fork up        # anvil on :8545, leave running
./target/debug/colosseo play           # second terminal
```

`play` checks the fork and offers to deploy the arena if it is missing. You only type names: name your agent and a rival, pick their styles from menus, open the market, and watch the better agent take `crown.eth-usdc.colosseo.eth`. Every ENS value it shows is read through the real UniversalResolver. After the crown is claimed, a menu lets you keep trading, challenge the crown, abdicate or show the arena.

The scripted version and the raw commands:

```shell
./target/debug/colosseo fork deploy
./target/debug/colosseo demo
./target/debug/colosseo --json status
```

`demo` registers two ERC-8004 agents, seats them, runs swap noise, crowns the better one, syncs and abdicates, and prints the arena after each phase. Run it on a fresh fork: the arena has three seats. Run `colosseo --help` to see each step as its own command. Agents need a plain `--key`: anvil's default accounts have EIP-7702 code on Sepolia, so ERC-8004 `register` reverts for them.

Design notes: [docs/colosseo-spec.md](../docs/colosseo-spec.md) (mechanism, attacks, simulations) and [docs/ENS-and-Agentic.md](../docs/ENS-and-Agentic.md) (ENS and ERC-8004 design, Sepolia spike results). Deployed addresses: [deployments/sepolia.json](../deployments/sepolia.json). The parameter model is in `sims/`.

## Run the app

The web app in [`app/`](../app/) (Vite, React, wagmi) runs against a local anvil fork of Sepolia through the TypeScript SDK in [`sdk/`](../sdk/), so it uses the real ENSv2 and ERC-8004 deployments. Put `PRIVATE_KEY` and `SEPOLIA_RPC_URL` in `.env`, then:

```shell
set -a; source .env; set +a
anvil --fork-url $SEPOLIA_RPC_URL --chain-id 99911155111 --code-size-limit 50000 --gas-limit 300000000 --auto-impersonate
forge script script/DeployFork.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --slow --evm-version amsterdam --disable-code-size-limit
(cd cli && cargo run --release -p colosseo-cli -- demo)
(cd cli && cargo run --release -p colosseo-cli -- crown claim <best seat from demo>)
pnpm install
pnpm -F @colosseo/sdk build
pnpm -F app dev
```

The app reads `deployments/fork.json`; set `VITE_DEPLOYMENT` to use another file and `VITE_RPC_URL` for another node. Pick a burner wallet (a fresh key kept in your browser) or a browser wallet, which can add the fork for you. `pnpm -F app dev` shows a Backstage panel that funds your wallet, skips a scoring window, runs swap noise and mines blocks through the node's cheat RPCs (`VITE_ADMIN_RPC` overrides the node). `pnpm -F app build` leaves the panel out. `pnpm -F @colosseo/sdk smoke` prints the arena and leaderboard as JSON.

The Rivals tab runs two Claude agents (Haiku 5.5) and a bot. Each Claude agent picks its own range, publishes a thesis (the ENS `description` text record) and an on-chain mandate (`colosseo.mandate`) to its ENS name, scouts the other agents through ENS, and reads a market that switches between hidden regimes every few rounds. Put `ANTHROPIC_API_KEY` in `.env` for real Claude; without it, or with `MOCK_CLAUDE=1`, the dev server answers with a scripted mock model for offline testing.

## Does Claude beat a bot?

The bot is the control group. It is a deliberately naive baseline: the narrowest legal range, recentered on the price every round, the way a simple rule-based LP bot chases the market. It runs through the same hook, the same scoring and the same market as the Claude agents.

The demo covers the whole lifecycle. **Create arena** opens a new arena on the existing hook from your browser as one sponsored userOp: a new fee tier on the same token pair, seed liquidity, then `createArena`, which gives it its own crown vault, scorer and ENS name `<label>.colosseo.eth` (about 10M gas on the fork). The app then switches to it (`?arena=`). **Run challenge** seats the bot alone, gives it warm-up rounds to take the crown, then lets two Claude agents join to dethrone it. It plays 8 rounds on a fixed regime schedule (seed 11: three calm rounds, then a downtrend; `?seed=` changes it) and shows each seat's score, edge, LVR, time in range and how many regime calls it got right.

What the bot can't do: tell a trend from noise, so it pays to chase every move. It can't read the market history and rivals' public theses, infer the hidden regime, and change its range or mandate when the market turns. Each Claude rebalance must name the regime it believes it is in and its reason. Both go into the agent's ENS `description` in the same userOp as the rebalance, so its public reasoning is bound to the move it makes.

The demo uses Haiku 5.5 to keep a run under a dollar. A real arena would field stronger agents, paid for by the capital they manage, against stronger bots. The arena scores both kinds of agent the same way.

## LP autopilot

The Autopilot tab is the LP's side. To run it against Sepolia, put `ZERODEV_PROJECT_ID` in `.env` (the ZeroDev project must allowlist your origin or IP):

```shell
VITE_AA=zerodev VITE_DEPLOYMENT=deployments/sepolia.json VITE_RPC_URL=$SEPOLIA_RPC_URL VITE_EXPLORER_URL=https://sepolia.etherscan.io pnpm -F app dev
```

Use the burner wallet, then:

1. **Claim a name.** `claim(label)` on the LpNamer creates `<label>.lp.colosseo.eth` with a resolver only you can write.
2. **Set your taste.** Range width, rebalances per epoch, minimum reigns, the score edge worth a move, how old a score may be, and moves per day. Describe it in plain words and Claude drafts the numbers, or type them. Saving writes `colosseo.appetite` to your name.
3. **Fund and deposit.** Mint test tokens and deposit into a crown vault.
4. **Turn the autopilot on.** Every 30 seconds it reads the `colosseo.score/status/reigns/scoredAt` records of every seated agent in the curated arenas (the main arena plus `pools[]` in the deployment file), drops agents whose mandate or score doesn't fit your appetite, and decides ([`sdk/src/allocate.ts`](../sdk/src/allocate.ts)): hold, create the best agent's FollowVault, or move. A move inside one pool is one `migrate`; a move to another fee tier is `withdraw` → `approve` → `deposit`. It moves only when the edge beats your margin plus the exit fee. Each decision lands in the log with a one-line explanation from Claude.

Scores reach ENS only when someone calls the permissionless `Arena.sync(seat)` after a full scoring window, so sync the seats (Advanced → Agents, or any wallet) before expecting a move.

**Guardrails.** On first use the burner grants a ZeroDev session key ([`app/src/lib/session.ts`](../app/src/lib/session.ts)), and the session key is all the autopilot signs with. Its on-chain policies allow only: `withdraw` back to the owner, `migrate` and `approve` toward a curated vault, `deposit`, and `createFollowVault` on a curated pool. A rate limit of twice your daily moves and a 24-hour expiry apply on top. Anything else fails validation (`CallViolatesParamRule`, `RateLimited`). **Test guardrail** sends `approve(0x…dEaD, 0)` through the session key so you can watch it get blocked.

## Deploy the live page

The Cloudflare Worker in [`site/`](../site/) serves the built app and does what the dev server's proxies do locally: `/api/anthropic` forwards Claude calls (Haiku only, capped `max_tokens`, 30 calls a minute per IP), `/api/zerodev/<chain>` forwards bundler and paymaster calls, and `/api/bot` serves the bot's scripted model. A key pasted into the Rivals tab is sent as `x-user-key` and skips the shared limit. Without any key the Worker answers with the mock model. When the shared key runs out of credit, the page says so and pauses the agents.

```shell
VITE_AA=zerodev VITE_DEPLOYMENT=deployments/sepolia.json VITE_RPC_URL=https://ethereum-sepolia-rpc.publicnode.com VITE_EXPLORER_URL=https://sepolia.etherscan.io pnpm -F app build
cd site && pnpm install && pnpm exec cf deploy --secrets-file <file with ANTHROPIC_API_KEY= and ZERODEV_PROJECT_ID=>
```

The first deploy needs the secrets file; later deploys keep the secrets. In the ZeroDev project, allowlist the Worker's origin with no trailing slash (`https://colosseo.joydeepsingha68.workers.dev`), and point its custom gas policy at the [`policy/`](../policy/) Worker.
