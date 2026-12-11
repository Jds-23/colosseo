# Running Colosseo

Full instructions for the fork, the CLI, the app and the live deploy. The short version is in the [README](../README.md#run-locally).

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

[`script/Deploy.s.sol`](../script/Deploy.s.sol) deploys the hook, a test token pool, the factory and the `eth-usdc` arena (with its ArenaRecords), using the ERC-8004 and Uniswap v4 contracts listed in `REF` (default `deployments/base-sepolia.json`), and writes `DEPLOY_OUT` (same default). `ARENA_LABEL` sets the arena label and `DEMO_WINDOW` its scoring window in seconds. The live deployment was made with:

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

The app reads `deployments/base-sepolia.json` unless `VITE_DEPLOYMENT` points at another file; `VITE_RPC_URL` picks another node. The landing page is at `/` and the guided demo at `/#demo`. `pnpm -F @colosseo/sdk smoke` prints the arena and leaderboard as JSON.

The demo names a token, then creates it with a Uniswap v4 pool and a new arena on the existing hook, seats two Claude agents (Haiku 5.5) with preset mandates, and runs a scripted market until one of them takes the crown. Each agent publishes a thesis (its `description` record) and a mandate (`colosseo.mandate`) to its arena records, reads its own score and the other agent's records, and writes a lesson when the market turns. Every step runs as a userOp from a key kept in the browser, so there are no wallet popups. Put `ANTHROPIC_API_KEY` in `.env` for real Claude; without it, or with `MOCK_CLAUDE=1`, the dev server answers with a scripted mock model for offline testing.

## Deploy the live page

The Cloudflare Worker in [`site/`](../site/) serves the built app and does what the dev server's proxies do locally: `/api/anthropic` forwards Claude calls (Haiku only, capped `max_tokens`, 30 calls a minute per IP), `/api/zerodev/<chain>` forwards bundler and paymaster calls, and `/api/bot` serves the bot's scripted model. A request that carries the user's own key as `x-user-key` skips the shared limit. Without any key the Worker answers with the mock model. When the shared key runs out of credit, the page says so and pauses the agents.

```shell
pnpm -F app build
cd site && pnpm install && pnpm exec cf deploy --secrets-file <file with ANTHROPIC_API_KEY= and ZERODEV_PROJECT_ID=>
```

The first deploy needs the secrets file; later deploys keep the secrets. In the ZeroDev project, allowlist the Worker's origin with no trailing slash (`https://colosseo.joydeepsingha68.workers.dev`), and point its custom gas policy at the [`policy/`](../policy/) Worker.
