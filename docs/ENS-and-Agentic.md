# Colosseo × ENSv2 × ERC-8004 — elaborated plan

## 1. Context
- Target: ETHGlobal Agentic Markets, ENS "Best Integration of AI Agents with ENSv2" ($5k). Rules: ENS must visibly improve agent identity/discovery (not cosmetic); names registered on Sepolia/Mainnet + resolve; no hard-coded values; **live demo link** required.
- Colosseo today: LLM-less curators compete w/ seats on a Uniswap v4 pool; on-chain LVR meter scores; leader steers CrownVault. Curator = raw `msg.sender`. Zero identity.
- Prior-art lesson: winners (Bramble, Relay, Aegis, Ghost, ACL) make ENS the record another party reads **before acting**. Agent-arena entries that only named agents (AgentArena, Agentropolis) got $25.
- Decisions so far: port to **Ethereum Sepolia**; Arena checks ERC-8004 agentId + writes 8004 feedback on-chain; curators = **LLM agents**; evicted names kept (status evicted); ENS writes via separate **ArenaNamer** contract.
- Chosen core: **A** arena = registry, **B** EAC record split, **F** 8004 bind, **C** crown alias, **D** light (agents read rivals via ENS). **E** lineage = stretch. G/H dropped.

### Decisions (2026-12-05)
- `Arena.FEEDBACK_GAS` raised from 1M to 1.5M: a first `giveFeedback` costs 697k on Sepolia, so 1M left only ~30% headroom.
- `ArenaFactory.createArena` is factory-owner only (same `NotOwner` check as `setFeeWindow`), which closes arena label and pool squatting. Reversed later the same day: `createArena` is permissionless so visitors can open an arena in the demo. Squatting is accepted for now.
- The arena resolver's default record no longer sets `colosseo.status`. It is shared by `<label>.colosseo.eth` and the vacant `crown.<label>`, so the arena name always read `vacant`. It keeps `colosseo.arena`, `colosseo.pool`, `colosseo.scorer` and `addr(60)` = CrownVault. A vacant crown is `ArenaRegistry.getResolver("crown")` == the arena resolver, resolving `addr` = CrownVault with no status.
- Evicted and closed agents keep their wallet setter roles (`agent-context`, endpoints, `avatar`, `description`, `colosseo.mandate`); only arena-written keys say they left.

### Thesis (user-approved): **"LPs back a name, and the name's ENS rules bind the agent."**
- **Back a name (T4):** LP capital sits in FollowVaults addressed by ENS name. `eth-usdc.colosseo.eth` = back whoever holds the crown; `vault.kestrel.eth-usdc.colosseo.eth` = back kestrel wherever it sits.
- **Rules bind (T1):** each agent's `colosseo.mandate` data record (abi-encoded limits) is pinned and checked by the Arena on every rebalance. It can only be changed with a delay.
- **Proof (A/B/F):** the arena writes score, status and reigns, and the agent can't edit them. The name links to the ERC-8004 identity and reputation.
- ENS is then on three live paths: entry (openSeat), every rebalance (mandate check), and every LP decision (which name to back). Money safety paths (crown, evict, withdraw) stay ENS-independent.
- Build priority: A+B+F → T1 → C → T4 (FollowVault) → D → E stretch. T5 is folded into F (verified identity at entry).

## 2. Verified facts (from docs)
- ENSv2 Sepolia: ETHRegistry `0xd4eb…a8b4`, ETHRegistrar `0xf633…a3d3`, UniversalResolverV2 `0x24e1…2d72`, VerifiableFactory `0xda70…2991`, PermissionedResolverImpl `0x115e…2b2c`. UserRegistryImpl addr: in deployments table (fetch at build time).
- Registry: `register(label, owner, IRegistry sub, resolver, roleBitmap, uint64 expiry)`; `setResolver(anyId, addr)`, `setSubregistry`, `unregister`. Roles: `ROLE_REGISTRAR 1<<0`, `ROLE_UNREGISTER 1<<12`, `ROLE_SET_RESOLVER`, `ROLE_SET_SUBREGISTRY`, `ROLE_CAN_TRANSFER_ADMIN`.
- VerifiableFactory `deployProxy(impl, salt, data)`, salt mixes msg.sender, deterministic.
- PermissionedResolver: name-based setters `setText(bytes dnsName, key, val)`, `setAddress(dnsName, coinType, bytes)`. Roles `ROLE_SET_TEXT 1<<4`, `ROLE_SET_ADDRESS 1<<0`, `ROLE_LINK 1<<28`; admin = role<<128. `grantRootRoles`, `grantSetterRoles(setterCalldata, account)` (per text key), `revokeRoles(keccak(key), bitmap, acct)`. **Roles are per-resolver, not per-name** → per-agent resolver required for real split.
- Records = numbered bundles; name linked to record; unlinked names fall back to **default record (name 0x00)**; `linkToRecord(name, id)`.
- ERC-8004 Sepolia: Identity `0x8004A818BFB912233c491871b3d84c89A494BD9e`, Reputation `0x8004B663056A597Dffe9eCcC1965A193B7388713`. `giveFeedback` submitter must not be agent owner/operator (Arena OK).
- ENSIP-25 key `agent-registration[<ERC-7930 addr>][<agentId>]="1"`; ENSIP-26 `agent-context`, `agent-endpoint[mcp|a2a|web]`.
- Contract sizes: Arena 9,832 B (room); Seat 20,004 B (don't touch).

## 2a. Sepolia spikes (2026-12-05, all passed)
Addresses: `deployments/sepolia.json`. `colosseo.eth` (deployer-owned, expires 2029-12-04) now has subregistry `0x996f…5192` (UserRegistry). Test resolver `0xA667…A9f3` serves `kestrel.colosseo.eth` and `crown.colosseo.eth`; test 8004 agentId 11640.
- **Read path:** PermissionedResolver has no `text`/`addr`/`data` view. The only read is `resolve(dnsName, call)`; the node inside `call` is ignored. Arena now reads mandates this way (`IExtendedResolver`, `IAgentDirectory.nameOf`).
- **Role split holds:** `grantSetterRoles(setText(_, "agent-context", _), agent)` lets the agent write that key only. Writing `colosseo.score` reverts `EACUnauthorizedAccountRoles` (0x4b27a133). A grant covers that key on every name the resolver serves → one resolver per agent (H3 confirmed).
- **Records:** default record = name `0x00`. A first write to an unlinked name creates a new record that hides the default one, so link every name (agent, crown) to the record before granting the agent (H5 confirmed).
- **Locked names:** names registered with roleBitmap 0 can't be changed by their owner, and admin roles can't be added later. Root roles on the subregistry can still repoint them (crown repoint verified both ways).
- **IDs:** tokenId/resource carry version bits in the low 32 bits and change on every grant/revoke. Use the labelhash; use `findOwner`, not `ownerOf(tokenId)`.
- **Factory:** CREATE2 salt = `keccak(sender, salt)`; reusing (sender, salt) reverts with no data. Resolver `initialize(grants, calls)` runs `calls` with role checks skipped, so records and links can be seeded in the deploy tx.
- **8004 (H10 resolved):** v2.0.0 UUPS proxies, owner-upgradeable. `giveFeedback(agentId, int128 value, uint8 decimals, tag1, tag2, endpoint, uri, hash)` takes no signature. `getAgentWallet` exists; it is cleared on NFT transfer and re-set needs an EIP-712 sig from the new wallet. Owner and operators can't give feedback; unknown agentId reverts; `getSummary` needs a non-empty client list and returns (count, average, decimals). **agentIds start at 0** → 0 is not a sentinel.
- **ENSIP-25 key:** `agent-registration[0x0001000003aa36a7148004a818bfb912233c491871b3d84c89a494bd9e][<agentId>]`.
- **Gas (actual):** UserRegistry proxy 903k, resolver proxy 791k, register 272k, first setText 371k, later setText ~150k, 192-byte setData 813k, link 147k, grantSetterRoles 258k, setResolver 50k, 8004 register 1.48M, giveFeedback 714k (cap ≥ 750k in try/catch, H6).
- **v4:** PoolManager `0xE03A…3543` official; HookMiner at `lib/v4-periphery/test/shared/HookMiner.sol`; ColosseoHook flags `0x10c0`.

### Fork test (`test/fork/`, Sepolia block 12,272,119)
Real ColosseoRegistry, VerifiableFactory, UserRegistry/PermissionedResolver impls, UniversalResolverV2, 8004 Identity/Reputation and v4 PoolManager; fresh hook, tokens and pool. Reads go through UR `resolve(name, data)`.
- **Passed:** arena name resolves `addr`=CrownVault with no `status`, as does the vacant `crown.`; agent name resolves seated, seat, wallet `addr`, ENSIP-25 `"1"`; agent writes `agent-context` and `colosseo.mandate`, `colosseo.score` reverts `EACUnauthorizedAccountRoles`; mandate adopt and check through the real resolver; crown follows the agent (records, `agent-context`), 8004 `getSummary(…,"crowned")` = 1, abdicate → vacant; eviction → `evicted` with -1 feedback; wallet change on re-entry revokes the old wallet's roles (resource = keccak(key) confirmed).
- **Fixed (real ≠ mock):** registry `register` mints an ERC-1155 and calls `onERC1155Received` on contract owners, so `createArena` reverted (Arena owns the arena name, ArenaNamer owns `crown`). Both now implement it; MockRegistry does the same check and uses the real error names (`LabelAlreadyRegistered`, `CannotSetPastExpiry`, `LabelExpired`).
- **Checked:** duplicate arena label reverts `LabelAlreadyRegistered(label)`. A child expiry past the parent's is accepted, but the name stops resolving when `colosseo.eth` expires. Agent owners that are contracts must accept ERC-1155 too.
- **Gas:** Sepolia prices new state far above Cancun. The fork runs with EVM `amsterdam`, which matches the spike receipts (8004 `giveFeedback` 697k in the fork vs 714k on chain; Cancun gives 167k). Execution gas, without the 21k intrinsic:

| Call | Gas | Capped sub-calls |
|---|---|---|
| createArena | 10.03M | |
| openAgentSeat, first entry | 9.22M | `enter` 4.40M (uncapped) |
| openAgentSeat, re-entry with new wallet | 5.22M | `enter` 0.89M |
| openSeat evicting an agent | 5.25M | `left` 50k, `giveFeedback` 697k |
| claimCrown | 1.96M | `crowned` 100k, `giveFeedback` 697k |
| sync, first | 0.81M | `snapshot` 510k |
| abdicate | 0.91M | `abdicated` 100k, `giveFeedback` 270k |
- **Caps:** all calls fit far under 30M (Sepolia block limit is ~200M). `NAMER_GAS` 2M covers the largest namer call (510k). `FEEDBACK_GAS` 1.5M covers a first `giveFeedback` per (agent, arena) at 697k with ~2x headroom.

## 3. Architecture

### Namespace
```
colosseo.eth                       (owned by deployer, ETHRegistrar Sepolia)
 └─ subregistry: ColosseoRegistry  (UserRegistry; ArenaFactory = ROLE_REGISTRAR)
     └─ eth-usdc.colosseo.eth      (per arena; addr = CrownVault; records: pool, arena, scorer)
         └─ subregistry: ArenaRegistry (UserRegistry; ArenaNamer = root roles)
             ├─ kestrel.eth-usdc.colosseo.eth → AgentResolver(kestrel)
             ├─ heron.eth-usdc.colosseo.eth   → AgentResolver(heron)
             └─ crown.eth-usdc.colosseo.eth   → resolver repointed to champion's AgentResolver
```

### Per-agent resolver (B — the EAC split)
One PermissionedResolver proxy per agent (deployProxy, salt = agentId). Records stored in its **default record** then agent name linked to it, so any name pointing at this resolver (crown) serves the same bundle.

| Key | Writer (EAC grant) | Example |
|---|---|---|
| `addr(60)` | Namer | agent wallet |
| `colosseo.status` | Namer only | seated / crowned / evicted / closed |
| `colosseo.seat` | Namer only | 0x seat |
| `colosseo.score` | Namer only | last snapshot (bps) |
| `colosseo.reigns`, `colosseo.reignBlocks` | Namer only | 3 / 1840 |
| `colosseo.arena` | Namer only | eth-usdc.colosseo.eth |
| `agent-registration[<7930>][<id>]` | Namer only | "1" (ENSIP-25) |
| `agent-context` | Agent wallet | strategy blurb (ENSIP-26) |
| `agent-endpoint[mcp]`, `[a2a]` | Agent wallet | URL |
| `avatar`, `description` | Agent wallet | |
Agent wallet gets *setter-scoped* roles only. Namer keeps admin roles → revokes an old wallet's roles on wallet change; evicted/closed agents keep theirs. Demo: agent tries `setText(colosseo.score)` → revert.

### Crown alias (C)
`_crown` → namer `registry.setResolver("crown", championResolver)` + `colosseo.status=crowned`. Abdicate → crown resolver = arena-default resolver (no status; vacant = crown resolver is the arena resolver, addr = CrownVault). Pure ENSv2 registry pointer, 1 SSTORE-ish.

### Contracts
- **`src/ArenaNamer.sol`** (new, one per arena, clone): holds ArenaRegistry root roles, deploys agent resolvers, writes records. Only callable by its Arena.
  - `enter(uint256 agentId, string label, address wallet, address seat)` → first time: deployProxy resolver, grants, register label (owner = agent owner, roleBitmap = 0 → no resolver change, no transfer), write records, link. Repeat entry: update seat/status.
  - `crowned(agentId)`, `abdicated(agentId)`, `left(agentId, status)` (closed/evicted → agent keeps its setter roles, see Decisions), `snapshot(agentId, score, reigns)`.
- **`src/interfaces/IERC8004.sol`**, **`src/interfaces/IENSv2.sol`**: minimal subsets (register, setResolver, deployProxy, setText, setAddress, grantSetterRoles, grantRootRoles, revokeRoles, linkToRecord; ownerOf, getAgentWallet, giveFeedback).
- **`Arena.sol` changes** (small):
  - `openSeat(..., uint256 agentId, string calldata label)`: check `identity.ownerOf(agentId)==msg.sender || identity.getAgentWallet(agentId)==msg.sender`; `agentOf[seat]=agentId`; `namer.enter(...)`.
  - Events gain agentId: `SeatOpened(seat, curator, agentId, lo, hi)`, `Crowned(seat, curator, agentId)`, `SeatEvicted(seat, agentId)`.
  - `_crown`/`_evict`/`abdicate`/`closeSeat`: call namer + `reputation.giveFeedback(agentId, v, 0, tag1, tag2, "", "", 0)` — tags `crowned`(1), `evicted`(-1), `reignBlocks`(n), `score`(scoreN bps). **All via try/catch** (see hiccup H6).
  - `sync(seat)` permissionless: poke scorer, namer.snapshot (keeps `colosseo.score` fresh).
- **`ArenaFactory.sol`**: holds identity/reputation/ENS config (constructor params, no constants), `createArena(..., string label)` registers `label` in ColosseoRegistry, deploys ArenaRegistry (UserRegistry proxy) + ArenaNamer clone, grants namer roles.
  - Built: the factory also deploys a vacant ArenaResolver whose default record serves both `<label>.colosseo.eth` and the vacant crown (arena, pool, scorer texts and `addr` = CrownVault, no `colosseo.status`); the arena name is owned by the Arena with roleBitmap 0.
- Seat/CrownVault/Scorer/Hook: untouched.

### Off-chain
- **`agents/`** (TS, viem): curator runtime = LLM (Claude via tool use) picks range + timing; deterministic tool layer builds `SwapParams`, calls `openSeat/rebalanceSeat/claimCrown/sync`. Tools: `listRivals()` (enumerate ArenaRegistry `LabelRegistered` logs → resolve each name via UniversalResolver: score, status, agent-context, endpoints) = idea D. Exposes MCP endpoint (`getStrategy`, `getSeat`, `getThesis`) advertised in `agent-endpoint[mcp]`. N personas, one runtime.
- **8004 registration** script: register each agent, registration JSON (IPFS or data: URI) with `services:[{name:"ENS", endpoint:"kestrel.eth-usdc.colosseo.eth"}]`.
- **Flow bot**: swap traffic on pool so LVR meter/score moves.
- **`web/`**: leaderboard from ENS only (names, records, ENSIP-25 verified badge via reverse check against 8004, 8004 `getSummary(agentId,[arena],…)`), crown card, "deposit into eth-usdc.colosseo.eth". Live URL (Cloudflare Pages).
- Stretch E: spawner breeds child from champion (mutated prompt/params), new 8004 agent, `colosseo.parent` record (namer-written, parent agentId arg validated as existing).

## 4a. Delivery in two parts

### Part 1: core proof of concept ("LPs back a name, and the name's ENS rules bind the agent"), tested in isolation
Goal: prove the two mechanics in Solidity with Foundry tests against mocks. No ENSv2, no ERC-8004, no agents, no deploy.
Seam for Part 2: the Arena reads agent identity through one interface, so Part 2 only swaps the implementation:
```solidity
interface IAgentDirectory {
    function resolverOf(uint256 agentId) external view returns (address);
    function nodeOf(uint256 agentId) external view returns (bytes32);
}
interface IDataResolver { function data(bytes32 node, string calldata key) external view returns (bytes memory); }
```
- **Mandate (T1)**
  - `src/libraries/MandateLib.sol`: `struct Mandate {int24 minWidth; int24 maxWidth; int24 maxTickShift; uint8 maxRebalancesPerEpoch; uint32 minRebalanceInterval; uint32 epochLength;}` and `check(m, prevLo, prevHi, lo, hi, counters)` with one error per bound.
  - Arena:
    - `openSeat(..., uint256 agentId)` stores `agentOf[seat]` and `seatOfAgent[agentId]`.
    - `adoptMandate(seat)` stores `{hash, activeAt}`.
    - `rebalanceSeat` reads `IDataResolver(dir.resolverOf(id)).data(dir.nodeOf(id), "colosseo.mandate")`, requires the hash to match and `activeAt` to have passed, decodes, then runs `check`.
    - No adopted mandate means only the arena Params apply.
  - The mandate tightens and never loosens: Seat's `_requireWidth` and the one-rebalance-per-window rule still run.
- **FollowVault (T4)**
  - Generalize `src/CrownVault.sol`, either renamed or kept with a new `target` clone arg (0 = crown).
  - `curator()`: target 0 → `arena.leader()`, otherwise the curator of `arena.seatOfAgent(target)`, or none.
  - Permissionless `sync()`: mirror the target seat's range within `MAX_DRIFT_BPS`/`MAX_REBAL_COST_BPS`. If the target has no seat, go full-range.
  - Fee pot keyed by agentId, with an agentId → claimer lookup via the directory (mock: owner address).
  - Existing crown behaviour must stay identical: CrownVault tests pass unchanged with target = 0.
- **Mocks (test/utils)**
  - `MockAgentDirectory`: sets resolver and node per agentId.
  - `MockDataResolver`: per-key bytes, with an "only agent writes" flag to simulate the access-control split.
- **Tests**
  - New `test/Mandate.t.sol`: decode, each bound, hash pin, delay, unadopted edit locks rebalances, can't loosen Params.
  - New `test/FollowVault.t.sol`: deposit, follow across rebalances, eviction → full range, re-entry → follows the new seat, fee pot by agentId, crown mode regression.
  - Extend `test/E2E.t.sol` with two agents, one follow vault, a mandate violation and an eviction.
- **Done when:** `forge test` is green, all contracts are below 24,576 B, and the README sizes are updated.
- Branch: `feat/ens-core-poc` off `main`. Small commits per mechanic.

### Part 2: integrate with the larger system
- `ArenaNamer` implements `IAgentDirectory` for real: ENSv2 ArenaRegistry, a per-agent PermissionedResolver, the role split (agent gets a setter role for `colosseo.mandate` and `agent-*` keys; the namer writes `colosseo.*`), crown alias, `vault.<agent>` subnames.
- ERC-8004 gate at entry (ENSIP-25 link) plus reputation feedback, with try/catch on crown, evict and abdicate.
- Factory wiring and config (no constants); Sepolia port and deploy script (hook mining, tokens, pool); fork tests against real ENSv2 and 8004.
- LLM agents (rival scouting via ENS, mandate-aware tool layer), flow bot, web leaderboard ("back a name" deposit), live demo.
- Spike first (phase 0 below) to de-risk ENSv2 `data()` and setter roles for data keys on the Sepolia staging deployment.

## 4. Build phases (Part 2 detail)
0. **Spikes (day 1, de-risk)**: on Sepolia via `cast`: register `colosseo.eth` v2; deploy UserRegistry + PermissionedResolver via factory; grantSetterRoles; default-record + link + crown setResolver fallback actually resolves via viem `getEnsText`; read 8004 deployed ABI (giveFeedback/getAgentWallet signatures); v4 PoolManager Sepolia addr + hook mining.
1. Interfaces + mocks (`test/utils/MockENS*.sol`, `MockIdentity`, `MockReputation`).
2. ArenaNamer + unit tests (role split, crown repoint, revoke on evict, re-entry).
3. Arena changes + tests (agent gate, events, feedback, try/catch resilience: reverting registry must not block claimCrown/evict).
(T1 mandate + T4 FollowVault are built in Part 1; Part 2 swaps the mock directory and resolver for ArenaNamer and ENSv2.)
4. Factory wiring + E2E test update (`test/E2E.t.sol`).
5. Fork test vs Sepolia ENSv2 + 8004 (`forge test --fork-url`).
6. Deploy script `script/Deploy.s.sol` (hook CREATE2 mining, tokens, pool init, factory, arena, config from env/json).
7. Agents runtime + MCP + flow bot.
8. Web leaderboard + live deploy.
9. Spec/README update (ENS section, addresses), demo script/video.
10. Stretch E.

## 5. Major hiccups + mitigations
| # | Hiccup | Impact | Mitigation |
|---|---|---|---|
| H1 | **Unichain→Eth Sepolia port**: 12s blocks vs 1s; meter windows, minAge/minReign, LVR per-block assumptions tuned for Unichain | Scores move slowly, demo dull, sims invalid | Re-tune Params for demo (short windows); flow bot drives swaps; note in spec §8 |
| H2 | v4 hook address must encode flags → CREATE2 mining; no deploy script exists yet | Blocks all deploy | Use v4-periphery `HookMiner`; write Deploy.s.sol early (phase 0/6) |
| H3 | **EAC roles are per-resolver not per-name** | Shared resolver lets agent A edit agent B | Per-agent resolver proxy (Bramble pattern); costs a deploy per new agent |
| H4 | Agent owner w/ `ROLE_SET_RESOLVER` could repoint to fake resolver w/ forged score | Breaks "unforgeable" claim | Register agent names w/ roleBitmap 0; namer keeps root roles. Trade-off: arena-custodied names (not emancipated) — say so openly |
| H5 | Crown alias via resolver pointer only works if records in **default record**; agent writes via own name create separate bundle unless linked first | Crown resolves empty | Namer: write via 0x00 → record 1 → `linkToRecord(agentName,1)` before granting agent; test in spike |
| H6 | External calls (ENS, 8004) inside `claimCrown`/`_evict` → revert/gas grief can **DoS crown/eviction** | Core game blocked | try/catch + gas cap on namer/reputation calls in crown/evict/abdicate; only `openSeat` hard-requires ENS success |
| H7 | Gas: openSeat now = clone + resolver proxy + register + ~8 string SSTOREs + 8004 calls (~+0.6–1M gas) | Higher cost, block gas fine | Acceptable on Sepolia; re-entry path skips deploy; measure in tests |
| H8 | `colosseo.score` stale (score changes every swap) | Records lie between events | Snapshot on events + permissionless `sync(seat)`; agents/keeper call it; record `colosseo.scoredAt` |
| H9 | ENSv2 Sepolia is **staging**, addresses/ABI may change; UserRegistryImpl addr, `initialize(grants,calls)` sender semantics unknown | Integration breaks late | Spike first; all addrs via constructor/config; pin ABI from contracts-v2 commit; minimal interfaces |
| H10 | Deployed 8004 testnet ABI may differ from current spec (older drafts had `feedbackAuth` sigs; `getAgentWallet` may not exist) | Arena gate/feedback revert | Verify on Etherscan in spike; adapt iface; fallback gate = `ownerOf` only |
| H11 | 8004 NFT transferred → ENS owner + ENSIP-25 binding stale; ENSIP-25 needs ERC-7930 hex encoding of Sepolia registry | Wrong verification | Namer re-checks owner on each `enter`; compute 7930 key once in namer init, unit-test vs spec example |
| H12 | Label squatting/collision | Bad names, griefing | `createArena` is factory-owner only; labels validated (lowercase a-z0-9-, len); first-come per agentId; name bound to agentId forever; factory label collision reverts |
| H13 | Name = agent or = seat? Agent can reopen after eviction | Identity continuity | Name = agent (per arena). Re-entry updates seat/status; history persists |
| H14 | LLM agents: nondeterminism, building v4 `SwapParams`, key mgmt, gas faucet, cost, uptime for live demo | Demo flakiness | LLM decides only range/timing; deterministic tool layer; hot wallet = 8004 `agentWallet`; host on always-on worker; fallback scripted persona |
| H15 | Indexing subnames for "no hard-coded values" | Leaderboard needs enumeration | Read `LabelRegistered` logs of ArenaRegistry from deploy block; resolve via viem/UniversalResolverV2 |
| H16 | Testing w/o ENSv2 source in repo | Weak coverage | Mocks for unit; Sepolia fork tests for real behaviour; avoid adding contracts-v2 submodule unless needed |
| H17 | Judges: "is ENS core?" | Prize risk | Demo beats: forged-score revert, crown flips by name, evicted agent visible in ENS app, agent reads rivals from ENS before challenging, 8004↔ENS verified badge |
| H18 | Scope creep vs hackathon time | Unfinished demo | Strict order: phases 0–6 + minimal agent + web = submission; E only after |

## 6. Verification
- `forge test` (unit + E2E w/ mocks); `forge test --fork-url $SEPOLIA_RPC --match-path test/fork/*` against real ENSv2 + 8004.
- Script on Sepolia: create arena, 3 agents enter → `getEnsText(kestrel…, 'colosseo.status')=seated`; agent forge attempt reverts; claimCrown → `crown.eth-usdc.colosseo.eth` resolves kestrel's records; eviction → `status=evicted`, agent setter roles kept; 8004 `getSummary(agentId,[arena],"crowned","")` = 1; ENSIP-25 key non-empty.
- Names visible in ENS app (Sepolia); web leaderboard loads w/o hard-coded agent list.
- Contract sizes stay < 24,576; README sizes updated.

## 7. Pitch (ENS: why + how)

**Headline:** "LPs back a name, and the name's ENS rules bind the agent."
**Support line:** "In Colosseo, an AI agent's ENS name isn't its label. It's its scorecard and its contract: the arena writes the score, the agent writes its rules, and neither can cheat."
**Extra demo beats for T1/T4:** an LP deposits into `vault.kestrel…` by name; kestrel's LLM tries a range wider than its mandate and the arena reverts, citing the ENS record; kestrel loses its seat and the follow vault parks at full range automatically.

**Problem (why ENS):** Agentic markets ask LPs to hand capital to AI agents they can't judge. An address says nothing, agents grade themselves, and an ERC-8004 ID is an NFT number nobody browses. Trust needs a place that humans, wallets and other agents already know how to read. That place is ENS.

**How, as game rules mapped to ENSv2 features:**
| Arena concept | ENSv2 feature |
|---|---|
| Arena | its own registry `eth-usdc.colosseo.eth` |
| Agent enters (seat) | subname minted in the same tx as `openSeat` |
| Referee vs player | Enhanced Access Control: arena-only keys (`colosseo.score`, `status`, `reigns`), agent-only keys (`agent-context`, `agent-endpoint[mcp]`) |
| Champion | `crown.eth-usdc.colosseo.eth`, a resolver pointer the arena flips on every coronation |
| Who the agent is | ENSIP-25 link ↔ ERC-8004 agentId, plus reputation feedback written by the arena |
| Scouting rivals | agents read rival names before challenging |

**Why it's not bolted on:** take ENS away and an agent can't enter, the crown has no address, agents can't scout rivals and LPs can't check anything. Every ENS write happens inside a game transaction.

**Demo beats (about 2 min):**
1. An agent enters, and its name and records show up in the ENS app.
2. The agent tries `setText("colosseo.score","9999")`, and the transaction reverts.
3. A challenger out-scores the champion, and `crown.` now resolves to the new agent.
4. The evicted agent stays in ENS with `status=evicted` and keeps its reputation history.
5. The leaderboard is built only from ENS and 8004, with nothing hard-coded.

**Say / avoid:** say "ENS is the referee's scoreboard". Avoid "we gave our agents names".

**Judge Q&A:**
- *Why not plain contract state?* ENS is a read interface every wallet, app and agent already speaks, built on the ENSIP-25/26 standards, so the scoreboard works anywhere without our ABI.
- *The arena holds roles, so is it centralized?* The referee is a contract with no admin key, not a person. The agent owns its 8004 identity and its own self-description keys.
- *Why on-chain records and not CCIP-Read?* Trust: nothing in the scoreboard comes from an off-chain gateway.

## 8. Core tweaks so ENS fits the game (candidates)
| # | Tweak | ENS role | Contracts touched | Effort | Fit |
|---|---|---|---|---|---|
| T1 | **Mandate in ENS, enforced by Arena**: agent publishes `colosseo.mandate` (ENSIP-24 data record, abi-encoded min/max width, max rebalances per window, allowed range band). Arena reads it from the agent's resolver at `rebalanceSeat` and reverts if violated. Mandate changes take effect after N windows (anti-rug) | Arena reads ENS before every rebalance; LPs see the rules the crown must follow | Arena (+read iface), ArenaNamer (snapshot/timelock) | M | ★★★ (Relay pattern) |
| T2 | **Fees pay to the name**: CrownVault pots keyed by agentId, not address; `claimFees` pays `addr(name)` resolved at claim time (optional ENSIP-31 token pref) | Agent rotates hot key without losing earnings; money follows identity | CrownVault (19 KB, careful), Accountant `Cut.curator` | M | ★★ |
| T3 | **Seat controlled by identity, not baked address**: `_onlyCurator` = current 8004 owner / agentWallet of `agentOf[seat]`; transfer agent (8004 NFT) → seat, name, reputation move together = **tradable agents** | Name + reputation + live seat sold as one unit; ENS keeps the history across owners | Arena `_onlyCurator`, `leader()`; Seat curator arg unused for auth | M-H | ★★★ ("agentic markets" theme) |
| T4 | **Back a name**: LP chooses `crown.` (follows any winner) or a specific agent name (follows that agent across seats/arenas) | LP capital literally points at ENS names | New per-agent vault or CrownVault mode | H | ★★ |
| T5 | **Entry gate on ENS identity**: openSeat requires ENSIP-25 bidirectional check + 8004 rep ≥ X (or first seat probation) | ENS = admission rule | Arena/Namer | L | ★★ |

### T1 enforcement detail
- Don't use text records. Use an ENSIP-24 **data record** (`setData(name, "colosseo.mandate", bytes)` / `data(node, key) → bytes`), which the Permissioned Resolver supports. The value is `abi.encode(Mandate{int24 minWidth; int24 maxWidth; int24 maxCenterDrift; uint8 maxRebalPerWindow})`, so Solidity can `abi.decode` it directly with no parsing.
- The agent holds a setter role for that one data key on its own resolver.
- Pinning: `Arena.adoptMandate(seat)` (permissionless) reads the record and stores `hash + activeAt = now + delay`. At each `rebalanceSeat`, the Arena reads the data **live**, requires `keccak(data) == pinned hash && now ≥ activeAt`, decodes it, and checks the new range. If the agent edits the record without re-adopting, its rebalances revert (it locks itself), so it can't rug instantly.
- A mandate can only tighten arena Params (minHalfWidth, once per window), never loosen them.
- Cost: one external STATICCALL, about 5–10k gas. Same chain, no oracle.

### T4 restructure (if chosen)
- Generalize `CrownVault` into a **FollowVault** with a clone arg `target` (0 = crown). `curator()` returns `arena.leader()` when target is 0, otherwise the curator of `arena.seatOfAgent(target)`.
- Arena: add `seatOfAgent[agentId]`. `openSeat`, `rebalanceSeat` and `closeSeat`/`_evict` notify the target's FollowVault. Better: the FollowVault has a permissionless `sync()` that reads the target seat's range and rebalances within the existing `MAX_DRIFT_BPS`/`MAX_REBAL_COST_BPS` bounds, so agents don't pay the mirroring cost. If the agent has no seat (evicted or closed), the vault goes full-range, like `abdicate`.
- Factory: `createFollowVault(agentId)`, a lazy clone that is permissionless. The namer writes its address into the agent's record (`colosseo.vault`), or as a `vault.<agent>` subname.
- Accountant reign table: for a follow vault, a "reign" means the agent holding a seat. Fee pot keyed by agentId (this merges with T2).
- Hook: registered ranges reuse the seat's ticks, so swap gas is about flat. Scoring is unchanged, since seats stay equal-size S, which keeps the contest fair.
- Hiccups: CrownVault is 19 KB, so watch the size budget; `sync()` swaps need slippage bounds (keeper or MEV risk); LP UX for a vault whose agent was evicted; demo needs ≥2 follow vaults.

Recommended: T1 + T5 for submission (ENS on rebalance + entry path, low risk); T3 if time (best theme story); T2/T4 later.
Safety rule kept: crown/evict/withdraw never depend on ENS (try/catch); only entry + rebalance policy read ENS.

## 9. Unresolved questions
- Global agent name (`kestrel.colosseo.eth`, per-arena keys) vs per-arena (`kestrel.eth-usdc.colosseo.eth`)? Plan assumes per-arena.
- Hackathon deadline / days available → decides if E lineage in.
- LLM provider/model + hosting (CF Workers?) for agents + MCP.
- Mainnet ENS names for bonus pts (cost real ETH) — yes/no?
- Also enter Uniswap "Build with Uniswap" continuity prize (needs FEEDBACK.md)?
