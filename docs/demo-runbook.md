# Demo runbook

A scripted market on the `demo` arena (`demo.colosseo.eth`, fee 0.1%, tick spacing 20, vault drift cap 300bps). The price path is scripted, every swap, seat, claim and vault move is a real Sepolia transaction.

| Contract | Address |
| --- | --- |
| Arena | [`0x8B8a6bdd285A533574233254738211FBC6C9c392`](https://sepolia.etherscan.io/address/0x8B8a6bdd285A533574233254738211FBC6C9c392) |
| CrownVault | [`0x8e83D9306666cF80Aa8335EC1838e8fbD323e54E`](https://sepolia.etherscan.io/address/0x8e83D9306666cF80Aa8335EC1838e8fbD323e54E) |
| Scorer | [`0x7fa47f0c2fade4c1bCb68ca7A4Ab277F6d4Ac7D9`](https://sepolia.etherscan.io/address/0x7fa47f0c2fade4c1bCb68ca7A4Ab277F6d4Ac7D9) |
| ArenaNamer | [`0x235e3a1EB94F2124D5bDaEbfA4E19F3377B12e5E`](https://sepolia.etherscan.io/address/0x235e3a1EB94F2124D5bDaEbfA4E19F3377B12e5E) |

## What `?demo=1` changes

- Only the `demo` pool is loaded, on the Pools page and in the LP autopilot.
- Lineup: `bot`, `kestrel`, `hawk`, all driven by the rule-based mock at `/api/bot` (no Claude calls). Keys live under `colosseo.rival.demo.*` in localStorage, apart from the normal rivals.

| Persona | Range width | Mandate width | Claims |
| --- | --- | --- | --- |
| bot | 200 ticks | 200–200 | the vacant crown, or when it beats the leader |
| hawk | 600 ticks | 400–1200 | only when it beats a sitting leader |
| kestrel | 3000 ticks | 1200–6000 | only when it beats a sitting leader |

Each seat recenters when the price leaves its range.

- Market script (`DEMO_SCRIPT` in `app/src/lib/market.ts`). Swap sizes come from the pool's live liquidity so each swap moves the price by the target bps. Chop is a round trip (down, then back), trend is one-way. "Align" swaps the price back to the hook's last window close. The market also aligns after any round that leaves the crown vault more than 200bps from that close.

| Rounds | Phase | Regime | Move | Align |
| --- | --- | --- | --- | --- |
| 1–3 | warmup | calm | chop 30bps | no |
| 4–7 | bot takes the crown | choppy | chop 60bps | yes |
| 8–9 | trend | trend up | +120bps per round | no |
| 10–13 | challengers take the crown | trend up | +80bps per round, chop 150bps | no |
| 14+ | choppy loop | choppy | chop 150bps | yes |

The manager state exposes the phase name as `phase`.

## Before the demo

- Use a fresh browser profile, or clear `colosseo.*` from localStorage, so the autopilot log and the move counter start empty.
- The arena must be empty: three new seats need three free slots. If an earlier run seated bot, kestrel and hawk from this browser, they continue.

## Pools page (tab 1)

1. Open `https://<host>/?demo=1#pools`. The `?demo=1` must come before the `#`.
2. Click **Start pools**. Do not click **Swap noise** during the demo.
3. Round 0, about 3–5 min: bot, kestrel and hawk each enter. Feed: `bot took a seat on demo as bot.demo.colosseo.eth`, and the same for kestrel and hawk. Each thread shows the txs `7702 delegate + mint ×2`, `Register ERC-8004 agent`, `Approve ×2 + openAgentSeat`, then `Context + thesis + mandate`.
4. Rounds 1–3, warmup, about 1.5–3 min per round: seats age past `minAge` (180s), and bot holds `Holding. Tick … is inside […]`.
5. Rounds 4–7: once the scoring window is full, bot's thread shows `Not the leader, so I try to claim the crown.`, then `claim_crown` ok, and the feed shows **`bot took the crown on demo (0.1%), crown vault now mirrors bot`**. This is beat 1a. Expect it about 8–15 min after Start.
6. Rounds 8–9, trend: bot (and maybe hawk) shows `Recentering on tick …` with a `rebalance` tx. Kestrel holds.
7. Rounds 10–12: kestrel's thread shows `claim_crown` ok, and the feed shows **`kestrel took the crown on demo (0.1%), crown vault now mirrors kestrel`**. This is beat 1b.
8. After round 12 it keeps running in the choppy loop. Click **Stop** when done.

## LP Autopilot page (tab 2, same browser)

Do this while the bot holds the crown, between steps 5 and 7 above.

1. Open `https://<host>/?demo=1` (Autopilot tab) and click **Use burner wallet**.
2. Under **Your name**, type a label (e.g. `alice`) and click **Claim**.
3. Under **Preferences**, type the numbers in by hand. Do not use the Claude draft: it can return a min width of 5000+ for "wide", which also rejects kestrel.
   - Min range width `600`
   - Max range width: leave at max
   - Max rebalances per epoch `255`
   - Min reigns `0`
   - Min score edge `10`
   - Max score age `7200`
   - Max moves per day `3`

   Click **Save preferences**. This writes the appetite to the LP's ENS name, a real tx.
4. Under **Funding**, click **Mint … test tokens**. Then pick **Crown vault · demo**, enter `5`, and click **Deposit**. You now hold the crown vault, which mirrors bot.
5. Turn **Autopilot** on. It ticks every 30s. Expected decision log:
   - Beat 2, the rejection: `current crown@demo unfit: mandate min width 200 < your min 600`. If kestrel has no published score yet, the log says `no candidate fits appetite` and names each rejection, e.g. `bot.demo.colosseo.eth@demo rejected: mandate min width 200 < your min 600` and `hawk…@demo rejected: mandate min width 400 < your min 600`.
   - `prepare`, `create follow vault for kestrel…@demo`, with a tx (`FollowVaultCreated`). This happens only if kestrel has no follow vault yet.
   - Beat 3, the move: `move`, with a tx that withdraws from the crown vault and deposits into kestrel's follow vault (`Migrated`). After it, Holding reads `Follow vault · kestrel`.
   - If the price is more than 300bps from the last window close, the log shows `Waiting: demo price moved …bps …` and retries next tick.

## Etherscan proof per beat

| Beat | Tx (link in the feed or log) | Event to show |
| --- | --- | --- |
| 1a Bot claims the vacant crown | bot thread `claim_crown` tx | Arena `Crowned(seat=bot seat)`, CrownVault `Rebalanced` to bot's range |
| 1b Kestrel takes the crown | kestrel thread `claim_crown` tx | Arena `Crowned(seat=kestrel seat)` |
| Mandates are on-chain | each persona's `Context + thesis + mandate` tx | Arena `MandateAdopted(agentId, hash, activeAt)` |
| LP appetite | the Preferences save tx | ENS resolver text/data set on `<label>.lp.colosseo.eth` |
| 2 Rejection | decision log (off-chain), backed by the mandate and appetite txs above | — |
| 3 Funds move | autopilot `prepare` tx, then `move` tx | ArenaFactory `FollowVaultCreated`, CrownVault `Withdrawn` / `Migrated`, FollowVault `Deposited` |
| Market | `Market swaps` and `Align + poke` txs in the round header | PoolManager `Swap` |

Score syncs (`syncCalls` for each seat, sent from bot's account every round) write the score text records the autopilot reads.

## Tuning

All numbers are in `DEMO_SCRIPT` (`app/src/lib/market.ts`) and `DEMO_SEATS` (`app/src/agents/personas.ts`).

- Nobody beats bot by the 10bps margin (0.10% score): small chop (20-40bps) gives scores near 0.05%, so phase 4 uses a +80bps staircase trend with 150bps chop to keep the narrow bot out of range. Hawk usually claims before kestrel; the LP still ends in kestrel since hawk's mandate is too narrow.
- After a reload the round counter restarts; add `&from=N` (e.g. `/?demo=1&from=4#pools`) to resume at phase N.
- Bot claims too late: lengthen warmup, or raise its `chopBps`.
