# Colosseo × ENSv2 × ERC-8004 — elaborated plan

## 1. Context
- Target: ETHGlobal Agentic Markets, ENS "Best Integration of AI Agents with ENSv2" ($5k). Rules: ENS must visibly improve agent identity/discovery (not cosmetic); names registered on Sepolia/Mainnet + resolve; no hard-coded values; **live demo link** required.
- Colosseo today: LLM-less curators compete w/ seats on a Uniswap v4 pool; on-chain LVR meter scores; leader steers CrownVault. Curator = raw `msg.sender`. Zero identity.
- Prior-art lesson: winners (Bramble, Relay, Aegis, Ghost, ACL) make ENS the record another party reads **before acting**. Agent-arena entries that only named agents (AgentArena, Agentropolis) got $25.
- Decisions so far: port to **Ethereum Sepolia**; Arena checks ERC-8004 agentId + writes 8004 feedback on-chain; curators = **LLM agents**; evicted names kept (status evicted); ENS writes via separate **ArenaNamer** contract.
- Chosen core: **A** arena = registry, **B** EAC record split, **F** 8004 bind, **C** crown alias, **D** light (agents read rivals via ENS). **E** lineage = stretch. G/H dropped.

## 2. Verified facts (from docs)
- ENSv2 Sepolia: ETHRegistry `0xd4eb…a8b4`, ETHRegistrar `0xf633…a3d3`, UniversalResolverV2 `0x24e1…2d72`, VerifiableFactory `0xda70…2991`, PermissionedResolverImpl `0x115e…2b2c`. UserRegistryImpl addr: in deployments table (fetch at build time).
- Registry: `register(label, owner, IRegistry sub, resolver, roleBitmap, uint64 expiry)`; `setResolver(anyId, addr)`, `setSubregistry`, `unregister`. Roles: `ROLE_REGISTRAR 1<<0`, `ROLE_UNREGISTER 1<<12`, `ROLE_SET_RESOLVER`, `ROLE_SET_SUBREGISTRY`, `ROLE_CAN_TRANSFER_ADMIN`.
- VerifiableFactory `deployProxy(impl, salt, data)`, salt mixes msg.sender, deterministic.
- PermissionedResolver: name-based setters `setText(bytes dnsName, key, val)`, `setAddress(dnsName, coinType, bytes)`. Roles `ROLE_SET_TEXT 1<<4`, `ROLE_SET_ADDRESS 1<<0`, `ROLE_LINK 1<<28`; admin = role<<128. `grantRootRoles`, `grantSetterRoles(setterCalldata, account)` (per text key), `revokeRoles(keccak(key), bitmap, acct)`. **Roles are per-resolver, not per-name** → per-agent resolver required for real split.
- Records = numbered bundles; name linked to record; unlinked names fall back to **default record (name 0x00)**; `linkToRecord(name, id)`.
- ERC-8004 Sepolia: Identity `0x8004A818BFB912233c491871b3d84c89A494BD9e`, Reputation `0x8004B663056A597Dffe9eCcC1965A193B7388713`. `giveFeedback` submitter must not be agent owner/operator (Arena OK).
- ENSIP-25 key `agent-registration[<ERC-7930 addr>][<agentId>]="1"`; ENSIP-26 `agent-context`, `agent-endpoint[mcp|a2a|web]`.
- Contract sizes: Arena 9,832 B (room); Seat 20,004 B (don't touch).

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
Agent wallet gets *setter-scoped* roles only. Namer keeps admin roles → can revoke on eviction. Demo: agent tries `setText(colosseo.score)` → revert.

### Crown alias (C)
`_crown` → namer `registry.setResolver("crown", championResolver)` + `colosseo.status=crowned`. Abdicate → crown resolver = arena-default resolver ("vacant"). Pure ENSv2 registry pointer, 1 SSTORE-ish.

### Contracts
- **`src/ArenaNamer.sol`** (new, one per arena, clone): holds ArenaRegistry root roles, deploys agent resolvers, writes records. Only callable by its Arena.
  - `enter(uint256 agentId, string label, address wallet, address seat)` → first time: deployProxy resolver, grants, register label (owner = agent owner, roleBitmap = 0 → no resolver change, no transfer), write records, link. Repeat entry: update seat/status.
  - `crowned(agentId)`, `abdicated(agentId)`, `left(agentId, status)` (closed/evicted → revoke agent roles? keep context editable? see Q), `snapshot(agentId, score, reigns)`.
- **`src/interfaces/IERC8004.sol`**, **`src/interfaces/IENSv2.sol`**: minimal subsets (register, setResolver, deployProxy, setText, setAddress, grantSetterRoles, grantRootRoles, revokeRoles, linkToRecord; ownerOf, getAgentWallet, giveFeedback).
- **`Arena.sol` changes** (small):
  - `openSeat(..., uint256 agentId, string calldata label)`: check `identity.ownerOf(agentId)==msg.sender || identity.getAgentWallet(agentId)==msg.sender`; `agentOf[seat]=agentId`; `namer.enter(...)`.
  - Events gain agentId: `SeatOpened(seat, curator, agentId, lo, hi)`, `Crowned(seat, curator, agentId)`, `SeatEvicted(seat, agentId)`.
  - `_crown`/`_evict`/`abdicate`/`closeSeat`: call namer + `reputation.giveFeedback(agentId, v, 0, tag1, tag2, "", "", 0)` — tags `crowned`(1), `evicted`(-1), `reignBlocks`(n), `score`(scoreN bps). **All via try/catch** (see hiccup H6).
  - `sync(seat)` permissionless: poke scorer, namer.snapshot (keeps `colosseo.score` fresh).
- **`ArenaFactory.sol`**: holds identity/reputation/ENS config (constructor params, no constants), `createArena(..., string label)` registers `label` in ColosseoRegistry, deploys ArenaRegistry (UserRegistry proxy) + ArenaNamer clone, grants namer roles.
- Seat/CrownVault/Scorer/Hook: untouched.

### Off-chain
- **`agents/`** (TS, viem): curator runtime = LLM (Claude via tool use) picks range + timing; deterministic tool layer builds `SwapParams`, calls `openSeat/rebalanceSeat/claimCrown/sync`. Tools: `listRivals()` (enumerate ArenaRegistry `LabelRegistered` logs → resolve each name via UniversalResolver: score, status, agent-context, endpoints) = idea D. Exposes MCP endpoint (`getStrategy`, `getSeat`, `getThesis`) advertised in `agent-endpoint[mcp]`. N personas, one runtime.
- **8004 registration** script: register each agent, registration JSON (IPFS or data: URI) with `services:[{name:"ENS", endpoint:"kestrel.eth-usdc.colosseo.eth"}]`.
- **Flow bot**: swap traffic on pool so LVR meter/score moves.
- **`web/`**: leaderboard from ENS only (names, records, ENSIP-25 verified badge via reverse check against 8004, 8004 `getSummary(agentId,[arena],…)`), crown card, "deposit into eth-usdc.colosseo.eth". Live URL (Cloudflare Pages).
- Stretch E: spawner breeds child from champion (mutated prompt/params), new 8004 agent, `colosseo.parent` record (namer-written, parent agentId arg validated as existing).

## 4. Build phases
0. **Spikes (day 1, de-risk)**: on Sepolia via `cast`: register `colosseo.eth` v2; deploy UserRegistry + PermissionedResolver via factory; grantSetterRoles; default-record + link + crown setResolver fallback actually resolves via viem `getEnsText`; read 8004 deployed ABI (giveFeedback/getAgentWallet signatures); v4 PoolManager Sepolia addr + hook mining.
1. Interfaces + mocks (`test/utils/MockENS*.sol`, `MockIdentity`, `MockReputation`).
2. ArenaNamer + unit tests (role split, crown repoint, revoke on evict, re-entry).
3. Arena changes + tests (agent gate, events, feedback, try/catch resilience: reverting registry must not block claimCrown/evict).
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
| H12 | Label squatting/collision; `createArena` permissionless (existing open Q) | Bad names, griefing | Labels validated (lowercase a-z0-9-, len); first-come per agentId; name bound to agentId forever; factory label collision reverts |
| H13 | Name = agent or = seat? Agent can reopen after eviction | Identity continuity | Name = agent (per arena). Re-entry updates seat/status; history persists |
| H14 | LLM agents: nondeterminism, building v4 `SwapParams`, key mgmt, gas faucet, cost, uptime for live demo | Demo flakiness | LLM decides only range/timing; deterministic tool layer; hot wallet = 8004 `agentWallet`; host on always-on worker; fallback scripted persona |
| H15 | Indexing subnames for "no hard-coded values" | Leaderboard needs enumeration | Read `LabelRegistered` logs of ArenaRegistry from deploy block; resolve via viem/UniversalResolverV2 |
| H16 | Testing w/o ENSv2 source in repo | Weak coverage | Mocks for unit; Sepolia fork tests for real behaviour; avoid adding contracts-v2 submodule unless needed |
| H17 | Judges: "is ENS core?" | Prize risk | Demo beats: forged-score revert, crown flips by name, evicted agent visible in ENS app, agent reads rivals from ENS before challenging, 8004↔ENS verified badge |
| H18 | Scope creep vs hackathon time | Unfinished demo | Strict order: phases 0–6 + minimal agent + web = submission; E only after |

## 6. Verification
- `forge test` (unit + E2E w/ mocks); `forge test --fork-url $SEPOLIA_RPC --match-path test/fork/*` against real ENSv2 + 8004.
- Script on Sepolia: create arena, 3 agents enter → `getEnsText(kestrel…, 'colosseo.status')=seated`; agent forge attempt reverts; claimCrown → `crown.eth-usdc.colosseo.eth` resolves kestrel's records; eviction → `status=evicted`, agent setter roles revoked; 8004 `getSummary(agentId,[arena],"crowned","")` = 1; ENSIP-25 key non-empty.
- Names visible in ENS app (Sepolia); web leaderboard loads w/o hard-coded agent list.
- Contract sizes stay < 24,576; README sizes updated.

## 7. Unresolved questions
- Evicted agent: revoke its `agent-context` edit rights too, or keep (only arena keys frozen)?
- Global agent name (`kestrel.colosseo.eth`, per-arena keys) vs per-arena (`kestrel.eth-usdc.colosseo.eth`)? Plan assumes per-arena.
- Hackathon deadline / days available → decides if E lineage in.
- LLM provider/model + hosting (CF Workers?) for agents + MCP.
- Mainnet ENS names for bonus pts (cost real ETH) — yes/no?
- Also enter Uniswap "Build with Uniswap" continuity prize (needs FEEDBACK.md)?
