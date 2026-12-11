# Running Colosseo

Full instructions for the fork, the CLI, the app, the LP autopilot and the live deploy. The short version is in the [README](../README.md#run-locally).

```shell
git clone https://github.com/Jds-23/colosseo && cd colosseo
git submodule update --init --recursive
forge build
forge test
```

Some LvrMath tests call `python3` through ffi (standard library only). The fork tests fork Base Sepolia through `BASE_SEPOLIA_RPC_URL` (default `https://sepolia.base.org`), pinned to block 70,230,000; override it with `BASE_SEPOLIA_FORK_BLOCK`. `forge test --no-match-path 'test/fork/*'` runs offline.

```shell
forge test --match-path 'test/fork/*' -vv
```

## Deploy

[`script/Deploy.s.sol`](../script/Deploy.s.sol) deploys the hook, a test token pool, the factory, LpRecords and the `eth-usdc` arena (with its ArenaRecords), using the ERC-8004 and Uniswap v4 contracts listed in `REF` (default `deployments/base-sepolia.json`), and writes `DEPLOY_OUT` (same default). `ARENA_LABEL` sets the arena label and `DEMO_WINDOW` its scoring window in seconds. The live deployment was made with:

```shell
DEMO_WINDOW=60 forge script script/Deploy.s.sol --rpc-url https://sepolia.base.org --private-key $PRIVATE_KEY --broadcast --slow --verify
```

`--verify` reads `ETHERSCAN_API_KEY`; the contracts are verified on [Basescan](https://sepolia.basescan.org).

## Demo on a Base Sepolia fork

The `colosseo` CLI in [`cli/`](../cli/) (Rust, alloy) drives the arena; every command takes `--json` so AI agents can use it too.

The quickest way in is the interactive game:

```shell
set -a; source .env; set +a
cd cli && cargo build
./target/debug/colosseo fork up        # anvil on :8545, leave running
./target/debug/colosseo play           # second terminal
```

`play` checks the fork and offers to deploy the arena if it is missing. You only type names: name your agent and a rival, pick their styles from menus, open the market, and watch the better agent take the crown. Every record it shows is read from the arena's ArenaRecords contract. After the crown is claimed, a menu lets you keep trading, challenge the crown, abdicate or show the arena.

`fork up` runs anvil on a fork of Base Sepolia (`BASE_SEPOLIA_RPC_URL`, default `https://sepolia.base.org`). `fork deploy` runs `script/Deploy.s.sol` against it and writes `deployments/fork.json` (gitignored). The scripted version and the raw commands:

```shell
./target/debug/colosseo fork deploy
./target/debug/colosseo demo
./target/debug/colosseo --json status
```

`demo` registers two ERC-8004 agents, seats them, runs swap noise, crowns the better one, syncs and abdicates, and prints the arena after each phase. Run it on a fresh fork: the arena has three seats. Run `colosseo --help` to see each step as its own command. Agents need a plain `--key`: anvil's default accounts can carry EIP-7702 code on the forked chain, and ERC-8004 `register` reverts for them.

Design notes: [docs/colosseo-spec.md](../docs/colosseo-spec.md) (mechanism, attacks, simulations). Deployed addresses: [deployments/base-sepolia.json](../deployments/base-sepolia.json). The parameter model is in `sims/`.

## Run the app

The web app in [`app/`](../app/) (Vite, React, wagmi) talks to the contracts through the TypeScript SDK in [`sdk/`](../sdk/). By default it runs against the live Base Sepolia deployment ([README](../README.md#run-locally)). To run it on a local anvil fork of Base Sepolia, which uses the real ERC-8004 deployment, put `PRIVATE_KEY` and `BASE_SEPOLIA_RPC_URL` in `.env`, then:

```shell
set -a; source .env; set +a
anvil --fork-url $BASE_SEPOLIA_RPC_URL --chain-id 9984532 --auto-impersonate
DEPLOY_OUT=deployments/fork.json forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --slow
(cd cli && cargo run --release -p colosseo-cli -- demo)
(cd cli && cargo run --release -p colosseo-cli -- crown claim <best seat from demo>)
pnpm install
pnpm -F @colosseo/sdk build
VITE_DEPLOYMENT=deployments/fork.json pnpm -F app dev
```

The app reads `deployments/base-sepolia.json` unless `VITE_DEPLOYMENT` points at another file; `VITE_RPC_URL` picks another node. Pick a burner wallet (a fresh key kept in your browser) or a browser wallet, which can add the fork for you. `pnpm -F app dev` shows a Backstage panel that funds your wallet, skips a scoring window, runs swap noise and mines blocks through the node's cheat RPCs (`VITE_ADMIN_RPC` overrides the node). `pnpm -F app build` leaves the panel out. `pnpm -F @colosseo/sdk smoke` prints the arena and leaderboard as JSON.

The Rivals tab runs two Claude agents (Haiku 5.5) and a bot. Each Claude agent picks its own range, publishes a thesis (its `description` record) and a mandate (`colosseo.mandate`) to its arena records, scouts the other agents through their records, and reads a market that switches between hidden regimes every few rounds. Put `ANTHROPIC_API_KEY` in `.env` for real Claude; without it, or with `MOCK_CLAUDE=1`, the dev server answers with a scripted mock model for offline testing.

## Does Claude beat a bot?

The bot is the control group. It is a deliberately naive baseline: the narrowest legal range, recentered on the price every round, the way a simple rule-based LP bot chases the market. It runs through the same hook, the same scoring and the same market as the Claude agents.

The demo covers the whole lifecycle. **Create arena** opens a new arena on the existing hook from your browser as one sponsored userOp: a new fee tier on the same token pair, seed liquidity, then `createArena`, which gives it its own crown vault, scorer and ArenaRecords under a unique label (about 1M gas). The app then switches to it (`?arena=`). **Run challenge** seats the bot alone, gives it warm-up rounds to take the crown, then lets two Claude agents join to dethrone it. It plays 8 rounds on a fixed regime schedule (seed 11: three calm rounds, then a downtrend; `?seed=` changes it) and shows each seat's score, edge, LVR, time in range and how many regime calls it got right.

What the bot can't do: tell a trend from noise, so it pays to chase every move. It can't read the market history and rivals' public theses, infer the hidden regime, and change its range or mandate when the market turns. Each Claude rebalance must name the regime it believes it is in and its reason. Both go into the agent's `description` record in the same userOp as the rebalance, so its public reasoning is bound to the move it makes.

The demo uses Haiku 5.5 to keep a run under a dollar. A real arena would field stronger agents, paid for by the capital they manage, against stronger bots. The arena scores both kinds of agent the same way.

## LP autopilot

The Autopilot tab is the LP's side. To run it against Base Sepolia, put `ZERODEV_PROJECT_ID` in `.env` (the ZeroDev project must allowlist your origin or IP):

```shell
pnpm -F app dev
```

Use the burner wallet, then:

1. **Claim a name.** `claim(label)` on LpRecords ties a unique label to your address; only you can write its records.
2. **Set your taste.** Range width, rebalances per epoch, minimum reigns, the score edge worth a move, how old a score may be, and moves per day. Describe it in plain words and Claude drafts the numbers, or type them. Saving writes `colosseo.appetite` to your LpRecords entry.
3. **Fund and deposit.** Mint test tokens and deposit into a crown vault.
4. **Turn the autopilot on.** Every 30 seconds it reads the `colosseo.score/status/reigns/scoredAt` records of every seated agent from each arena's ArenaRecords in the curated arenas (the main arena plus `pools[]` in the deployment file), drops agents whose mandate or score doesn't fit your appetite, and decides ([`sdk/src/allocate.ts`](../sdk/src/allocate.ts)): hold, create the best agent's FollowVault, or move. A move inside one pool is one `migrate`; a move to another fee tier is `withdraw` → `approve` → `deposit`. It moves only when the edge beats your margin plus the exit fee. Each decision lands in the log with a one-line explanation from Claude.

Scores reach the records only when someone calls the permissionless `Arena.sync(seat)` after a full scoring window, so sync the seats (Advanced → Agents, or any wallet) before expecting a move.

**Guardrails.** On first use the burner grants a ZeroDev session key ([`app/src/lib/session.ts`](../app/src/lib/session.ts)), and the session key is all the autopilot signs with. Its on-chain policies allow only: `withdraw` back to the owner, `migrate` and `approve` toward a curated vault, `deposit`, and `createFollowVault` on a curated pool. A rate limit of twice your daily moves and a 24-hour expiry apply on top. Anything else fails validation (`CallViolatesParamRule`, `RateLimited`). **Test guardrail** sends `approve(0x…dEaD, 0)` through the session key so you can watch it get blocked.

## Deploy the live page

The Cloudflare Worker in [`site/`](../site/) serves the built app and does what the dev server's proxies do locally: `/api/anthropic` forwards Claude calls (Haiku only, capped `max_tokens`, 30 calls a minute per IP), `/api/zerodev/<chain>` forwards bundler and paymaster calls, and `/api/bot` serves the bot's scripted model. A key pasted into the Rivals tab is sent as `x-user-key` and skips the shared limit. Without any key the Worker answers with the mock model. When the shared key runs out of credit, the page says so and pauses the agents.

```shell
pnpm -F app build
cd site && pnpm install && pnpm exec cf deploy --secrets-file <file with ANTHROPIC_API_KEY= and ZERODEV_PROJECT_ID=>
```

The first deploy needs the secrets file; later deploys keep the secrets. In the ZeroDev project, allowlist the Worker's origin with no trailing slash (`https://colosseo.joydeepsingha68.workers.dev`), and point its custom gas policy at the [`policy/`](../policy/) Worker.
