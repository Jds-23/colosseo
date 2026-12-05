use alloy::contract::{CallBuilder, CallDecoder};
use alloy::network::EthereumWallet;
use alloy::primitives::aliases::{I24, U160};
use alloy::primitives::{Address, Bytes, I256, U256, keccak256};
use alloy::providers::{DynProvider, Provider, ProviderBuilder};
use alloy::rpc::types::TransactionReceipt;
use alloy::signers::local::PrivateKeySigner;
use alloy::sol_types::{SolEvent, SolValue};
use alloy::transports::http::reqwest::Url;
use eyre::{Result, eyre};
use serde_json::{Value, json};

use crate::anvil;
use crate::bindings::{
    Arena, ArenaFactory, ArenaNamer, ColosseoHook, Errors, FollowVault, Identity, Mandate,
    MockERC20, PoolSwapTest, Reputation, Scorer, Seat, StateView, SwapParams, TestSettings,
};
use crate::deployment::Deployment;
use crate::ens::{self, Ens};

const MIN_PRICE_LIMIT: u128 = 4295128739 + 1;
const MAX_PRICE_LIMIT: &str = "1461446703485210103287273052203988822378723970341";

#[derive(Clone)]
pub struct Colosseo {
    pub provider: DynProvider,
    pub signer: PrivateKeySigner,
    pub me: Address,
    pub d: Deployment,
    pub rpc: Url,
}

pub fn provider(rpc: &Url, signer: &PrivateKeySigner) -> DynProvider {
    ProviderBuilder::new()
        .wallet(EthereumWallet::from(signer.clone()))
        .connect_http(rpc.clone())
        .erased()
}

pub async fn send<D: CallDecoder>(
    call: CallBuilder<&DynProvider, D>,
) -> Result<TransactionReceipt> {
    let gas = call.estimate_gas().await.map_err(explain)?;
    let r = call
        .gas(gas * 3 / 2 + 100_000)
        .send()
        .await
        .map_err(explain)?
        .get_receipt()
        .await?;
    if !r.status() {
        return Err(eyre!("transaction {} reverted", r.transaction_hash));
    }
    Ok(r)
}

fn explain(e: alloy::contract::Error) -> eyre::Report {
    match e.as_decoded_interface_error::<Errors::ErrorsErrors>() {
        Some(x) => eyre!("reverted: {x:?}"),
        None => eyre!(e),
    }
}

fn logs<E: SolEvent>(r: &TransactionReceipt, from: Address) -> Vec<E> {
    r.inner
        .logs()
        .iter()
        .filter(|l| l.address() == from)
        .filter_map(|l| l.log_decode::<E>().ok().map(|x| x.inner.data))
        .collect()
}

pub fn none() -> SwapParams {
    SwapParams::default()
}

fn i24(v: i32) -> Result<I24> {
    I24::try_from(v).map_err(|e| eyre!("tick {v}: {e}"))
}

fn tx(r: &TransactionReceipt) -> Value {
    json!({ "tx": r.transaction_hash.to_string(), "block": r.block_number, "gasUsed": r.gas_used })
}

impl Colosseo {
    pub fn new(rpc: Url, signer: PrivateKeySigner, d: Deployment) -> Self {
        let provider = provider(&rpc, &signer);
        let me = signer.address();
        Self {
            provider,
            signer,
            me,
            d,
            rpc,
        }
    }

    pub fn with_signer(&self, signer: PrivateKeySigner) -> Self {
        Self::new(self.rpc.clone(), signer, self.d.clone())
    }

    fn arena(&self) -> Arena::ArenaInstance<DynProvider> {
        Arena::new(self.d.fork.arena, self.provider.clone())
    }

    fn namer(&self) -> ArenaNamer::ArenaNamerInstance<DynProvider> {
        ArenaNamer::new(self.d.fork.namer, self.provider.clone())
    }

    fn scorer(&self) -> Scorer::ScorerInstance<DynProvider> {
        Scorer::new(self.d.fork.scorer, self.provider.clone())
    }

    pub fn ens(&self) -> Ens {
        Ens::new(self.d.sepolia.ens.universal_resolver, self.provider.clone())
    }

    fn token(&self, i: usize) -> MockERC20::MockERC20Instance<DynProvider> {
        let t = if i == 0 {
            self.d.fork.tokens.currency0
        } else {
            self.d.fork.tokens.currency1
        };
        MockERC20::new(t, self.provider.clone())
    }

    async fn approve(&self, spender: Address) -> Result<()> {
        for i in 0..2 {
            let t = self.token(i);
            if t.allowance(self.me, spender).call().await? < U256::MAX >> 1 {
                send(t.approve(spender, U256::MAX)).await?;
            }
        }
        Ok(())
    }

    pub async fn faucet(&self, who: Address, eth: U256, amount: U256) -> Result<Value> {
        anvil::set_balance(&self.provider, who, eth).await?;
        for i in 0..2 {
            send(self.token(i).mint(who, amount)).await?;
        }
        Ok(json!({
            "address": who.to_string(),
            "eth": eth.to_string(),
            "token0": self.token(0).balanceOf(who).call().await?.to_string(),
            "token1": self.token(1).balanceOf(who).call().await?.to_string(),
        }))
    }

    pub async fn agent_register(&self, uri: &str) -> Result<Value> {
        let id = self.d.sepolia.erc8004.identity;
        let r = send(Identity::new(id, self.provider.clone()).register(uri.to_string())).await?;
        let agent = logs::<Identity::Transfer>(&r, id)
            .into_iter()
            .find(|t| t.to == self.me)
            .ok_or_else(|| eyre!("no Transfer event in receipt"))?
            .tokenId;
        Ok(
            json!({ "agentId": agent.to_string(), "owner": self.me.to_string(), "uri": uri, "receipt": tx(&r) }),
        )
    }

    pub async fn seat_open(
        &self,
        agent: Option<(U256, String)>,
        lo: i32,
        hi: i32,
        amt0: U256,
        amt1: U256,
    ) -> Result<Value> {
        self.approve(self.d.fork.arena).await?;
        let a = self.arena();
        let r = match &agent {
            Some((id, label)) => {
                send(a.openAgentSeat(
                    *id,
                    label.clone(),
                    i24(lo)?,
                    i24(hi)?,
                    amt0,
                    amt1,
                    U256::ZERO,
                ))
                .await?
            }
            None => send(a.openSeat(i24(lo)?, i24(hi)?, amt0, amt1, U256::ZERO)).await?,
        };
        let seat = logs::<Arena::SeatOpened>(&r, self.d.fork.arena)
            .first()
            .ok_or_else(|| eyre!("no SeatOpened event"))?
            .seat;
        let mut out = json!({ "seat": seat.to_string(), "curator": self.me.to_string(), "tickLower": lo, "tickUpper": hi, "receipt": tx(&r) });
        if let Some((id, label)) = agent {
            out["agentId"] = json!(id.to_string());
            out["name"] = json!(self.d.agent_name(&label));
        }
        Ok(out)
    }

    pub async fn seat_rebalance(&self, seat: Address, lo: i32, hi: i32) -> Result<Value> {
        let r = send(
            self.arena()
                .rebalanceSeat(seat, i24(lo)?, i24(hi)?, none(), none()),
        )
        .await?;
        Ok(json!({ "seat": seat.to_string(), "tickLower": lo, "tickUpper": hi, "receipt": tx(&r) }))
    }

    pub async fn seat_close(&self, seat: Address) -> Result<Value> {
        let r = send(self.arena().closeSeat(seat)).await?;
        Ok(json!({ "seat": seat.to_string(), "closed": true, "receipt": tx(&r) }))
    }

    async fn agent_record(&self, agent: U256) -> Result<(Address, Bytes)> {
        let n = self.namer();
        let r = n.resolverOf(agent).call().await?;
        if r == Address::ZERO {
            return Err(eyre!("agent {agent} has not entered this arena"));
        }
        Ok((r, n.nameOf(agent).call().await?))
    }

    pub async fn mandate_set(&self, agent: U256, m: Mandate) -> Result<Value> {
        let (r, name) = self.agent_record(agent).await?;
        let data = m.abi_encode();
        let res = crate::bindings::PermissionedResolver::new(r, self.provider.clone());
        let rc =
            send(res.setData(name.clone(), ens::MANDATE.to_string(), data.clone().into())).await?;
        Ok(json!({
            "agentId": agent.to_string(),
            "name": ens::dns_decode(&name),
            "resolver": r.to_string(),
            "mandate": mandate_json(&m),
            "hash": keccak256(&data).to_string(),
            "receipt": tx(&rc),
        }))
    }

    pub async fn mandate_adopt(&self, agent: U256) -> Result<Value> {
        let r = send(self.arena().adoptMandate(agent)).await?;
        let p = self.arena().mandateOf(agent).call().await?;
        Ok(
            json!({ "agentId": agent.to_string(), "hash": p.hash.to_string(), "activeAt": p.activeAt, "receipt": tx(&r) }),
        )
    }

    pub async fn text_set(&self, agent: U256, key: &str, value: &str) -> Result<Value> {
        let (r, name) = self.agent_record(agent).await?;
        let res = crate::bindings::PermissionedResolver::new(r, self.provider.clone());
        let rc = send(res.setText(name.clone(), key.to_string(), value.to_string())).await?;
        Ok(
            json!({ "agentId": agent.to_string(), "name": ens::dns_decode(&name), "key": key, "value": value, "receipt": tx(&rc) }),
        )
    }

    async fn swap(&self, zero_for_one: bool, amount: I256, limit: U160) -> Result<()> {
        let p = PoolSwapTest::new(self.d.fork.pool_swap_test, self.provider.clone());
        let params = SwapParams {
            zeroForOne: zero_for_one,
            amountSpecified: amount,
            sqrtPriceLimitX96: limit,
        };
        let s = TestSettings {
            takeClaims: false,
            settleUsingBurn: false,
        };
        send(p.swap(self.d.pool_key(), params, s, Bytes::new())).await?;
        Ok(())
    }

    pub async fn slot(&self) -> Result<u64> {
        Ok(self.scorer().slot().call().await? as u64)
    }

    pub async fn noise(&self, rounds: u64, amount: U256) -> Result<Value> {
        self.approve(self.d.fork.pool_swap_test).await?;
        let w = self.slot().await?;
        let amt = I256::from_raw(amount);
        let min = U160::from(MIN_PRICE_LIMIT);
        let max: U160 = MAX_PRICE_LIMIT.parse()?;
        for _ in 0..rounds {
            anvil::skip(&self.provider, w / rounds.max(1)).await?;
            self.swap(true, -amt, min).await?;
            self.swap(false, amt, max).await?;
        }
        Ok(
            json!({ "rounds": rounds, "amount": amount.to_string(), "secondsAdvanced": w / rounds.max(1) * rounds, "clock": self.clock().await? }),
        )
    }

    pub async fn align(&self) -> Result<Value> {
        let hook = ColosseoHook::new(self.d.fork.hook, self.provider.clone());
        let h = hook
            .closeState(self.d.fork.pool_id)
            .call()
            .await?
            .lastMeanSqrtPX96;
        let sv = StateView::new(self.d.sepolia.uniswap.state_view, self.provider.clone());
        let s = sv.getSlot0(self.d.fork.pool_id).call().await?.sqrtPriceX96;
        if s != h {
            self.approve(self.d.fork.pool_swap_test).await?;
            let big = I256::from_raw(U256::from(10).pow(U256::from(30)));
            self.swap(s > h, -big, h).await?;
        }
        Ok(json!({ "sqrtPriceX96": h.to_string(), "moved": s != h }))
    }

    pub async fn windows(&self, n: u64, amount: U256) -> Result<Value> {
        for _ in 0..n {
            self.noise(10, amount).await?;
        }
        self.align().await?;
        Ok(json!({ "windows": n, "clock": self.clock().await? }))
    }

    pub async fn clock(&self) -> Result<Value> {
        let b = self
            .provider
            .get_block_by_number(alloy::eips::BlockNumberOrTag::Latest)
            .await?
            .ok_or_else(|| eyre!("no latest block"))?;
        Ok(json!({ "block": b.header.number, "timestamp": b.header.timestamp }))
    }

    pub async fn time_skip(&self, secs: u64) -> Result<Value> {
        anvil::skip(&self.provider, secs).await?;
        Ok(json!({ "skipped": secs, "clock": self.clock().await? }))
    }

    pub async fn mine(&self, n: u64) -> Result<Value> {
        anvil::mine(&self.provider, n).await?;
        Ok(json!({ "mined": n, "clock": self.clock().await? }))
    }

    pub async fn poke(&self, seat: Address) -> Result<Value> {
        let r = send(self.scorer().poke(seat)).await?;
        let s = self.scorer().scoreN(seat, Address::ZERO).call().await?;
        Ok(
            json!({ "seat": seat.to_string(), "score": s.sSeat.to_string(), "scoreOk": s.ok, "receipt": tx(&r) }),
        )
    }

    pub async fn crown_claim(&self, seat: Address) -> Result<Value> {
        let r = send(self.arena().claimCrown(seat, none())).await?;
        Ok(
            json!({ "seat": seat.to_string(), "crowned": true, "crown": self.crown().await?, "receipt": tx(&r) }),
        )
    }

    pub async fn crown_abdicate(&self) -> Result<Value> {
        let r = send(self.arena().abdicate(none())).await?;
        Ok(json!({ "abdicated": true, "crown": self.crown().await?, "receipt": tx(&r) }))
    }

    pub async fn sync(&self, seat: Address) -> Result<Value> {
        let r = send(self.arena().sync(seat)).await?;
        Ok(json!({ "seat": seat.to_string(), "synced": true, "receipt": tx(&r) }))
    }

    pub async fn follow_create(&self, agent: U256) -> Result<Value> {
        let f = ArenaFactory::new(self.d.fork.factory, self.provider.clone());
        let r = send(f.createFollowVault(self.d.fork.pool_id, agent)).await?;
        let vault = f.followVaultOf(self.d.fork.pool_id, agent).call().await?;
        Ok(json!({ "agentId": agent.to_string(), "vault": vault.to_string(), "receipt": tx(&r) }))
    }

    pub async fn follow_sync(&self, vault: Address) -> Result<Value> {
        let v = FollowVault::new(vault, self.provider.clone());
        let r = send(v.sync(none())).await?;
        Ok(json!({
            "vault": vault.to_string(),
            "curator": v.curator().call().await?.to_string(),
            "tickLower": v.tickLower().call().await?.as_i32(),
            "tickUpper": v.tickUpper().call().await?.as_i32(),
            "receipt": tx(&r),
        }))
    }

    pub async fn crown(&self) -> Result<Value> {
        let name = self.d.crown_name();
        let e = self.ens();
        let vacant = self.namer().vacantResolver().call().await?;
        let (addr, resolver) = e.addr(&name).await?;
        Ok(json!({
            "name": name,
            "resolver": resolver.to_string(),
            "vacant": resolver == vacant,
            "addr": addr.to_string(),
            "status": e.text(&name, ens::STATUS).await.unwrap_or_default(),
            "agentContext": e.text(&name, ens::CONTEXT).await.unwrap_or_default(),
            "reigns": e.text(&name, ens::REIGNS).await.unwrap_or_default(),
        }))
    }

    pub async fn reputation(&self, agent: U256) -> Value {
        let rep = Reputation::new(self.d.sepolia.erc8004.reputation, self.provider.clone());
        let mut out = json!({});
        for tag in ["crowned", "reignBlocks", "evicted"] {
            let r = rep
                .getSummary(
                    agent,
                    vec![self.d.fork.arena],
                    tag.to_string(),
                    String::new(),
                )
                .call()
                .await;
            out[tag] = match r {
                Ok(s) => json!({ "count": s.count, "value": s.summaryValue.to_string() }),
                Err(_) => Value::Null,
            };
        }
        out
    }

    async fn seat_status(&self, seat: Address) -> Result<Value> {
        let a = self.arena();
        let s = Seat::new(seat, self.provider.clone());
        let score = self.scorer().scoreN(seat, Address::ZERO).call().await?;
        let mut out = json!({
            "seat": seat.to_string(),
            "curator": s.curator().call().await?.to_string(),
            "tickLower": s.tickLower().call().await?.as_i32(),
            "tickUpper": s.tickUpper().call().await?.as_i32(),
            "liquidity": s.liquidity().call().await?.to_string(),
            "totalSupply": s.totalSupply().call().await?.to_string(),
            "fundedAt": s.fundedAt().call().await?,
            "score": score.sSeat.to_string(),
            "scoreOk": score.ok,
        });
        if a.isAgentSeat(seat).call().await? {
            let id = a.agentOf(seat).call().await?;
            let name = ens::dns_decode(&self.namer().nameOf(id).call().await?);
            let e = self.ens();
            let mut texts = json!({});
            for k in ens::AGENT_KEYS {
                texts[k] = json!(e.text(&name, k).await.ok());
            }
            let tally = a.tallyOf(id).call().await?;
            let pin = a.mandateOf(id).call().await?;
            out["agentId"] = json!(id.to_string());
            out["name"] = json!(name);
            out["resolver"] = json!(self.namer().resolverOf(id).call().await?.to_string());
            out["addr"] = json!(e.addr(&name).await.ok().map(|x| x.0.to_string()));
            out["texts"] = texts;
            out["mandate"] = match e.data(&name, ens::MANDATE).await {
                Ok(d) if !d.is_empty() => Mandate::abi_decode(&d)
                    .map(|m| mandate_json(&m))
                    .unwrap_or(Value::Null),
                _ => Value::Null,
            };
            out["mandatePin"] = json!({ "hash": pin.hash.to_string(), "activeAt": pin.activeAt });
            out["tally"] = json!({ "reigns": tally.reigns.to_string(), "reignBlocks": tally.reignBlocks.to_string() });
            out["reputation"] = self.reputation(id).await;
        }
        Ok(out)
    }

    pub async fn status(&self) -> Result<Value> {
        let a = self.arena();
        let n = a.seatCount().call().await?;
        let mut seats = Vec::new();
        for i in 0..n.to::<u64>() {
            let s = a.seats(U256::from(i)).call().await?;
            seats.push(self.seat_status(s).await?);
        }
        let p = a.params().call().await?;
        let e = self.ens();
        let arena_name = self.d.arena_name();
        Ok(json!({
            "arena": self.d.fork.arena.to_string(),
            "name": arena_name,
            "nameArena": e.text(&arena_name, "colosseo.arena").await.ok(),
            "clock": self.clock().await?,
            "leader": a.leader().call().await?.to_string(),
            "leaderSeat": a.leaderSeat().call().await?.to_string(),
            "reignStart": a.reignStart().call().await?,
            "params": {
                "seatSize": p.seatSize.to_string(),
                "maxSeats": p.maxSeats,
                "window": p.window,
                "minAge": p.minAge,
                "minReign": p.minReign,
                "marginBps": p.marginBps,
                "minHalfWidth": p.minHalfWidth.as_i32(),
                "perfBps": p.perfBps,
            },
            "seatCount": n.to::<u64>(),
            "seats": seats,
            "crown": self.crown().await.unwrap_or_else(|e| json!({ "error": e.to_string() })),
        }))
    }

    pub async fn label_taken(&self, label: &str) -> Result<bool> {
        Ok(self.namer().labelTaken(keccak256(label)).call().await?)
    }

    pub async fn leader_seat(&self) -> Result<Address> {
        Ok(self.arena().leaderSeat().call().await?)
    }

    pub async fn score(&self, seat: Address, other: Address) -> Result<(I256, I256, bool)> {
        let s = self.scorer().scoreN(seat, other).call().await?;
        Ok((s.sSeat, s.sOther, s.ok))
    }
}

pub fn agent_key(name: &str, arena: Address) -> Result<PrivateKeySigner> {
    let seed = keccak256([name.as_bytes(), arena.as_slice()].concat());
    Ok(PrivateKeySigner::from_bytes(&seed)?)
}

pub fn mandate_json(m: &Mandate) -> Value {
    json!({
        "minWidth": m.minWidth.as_i32(),
        "maxWidth": m.maxWidth.as_i32(),
        "maxTickShift": m.maxTickShift.as_i32(),
        "maxRebalancesPerEpoch": m.maxRebalancesPerEpoch,
        "minRebalanceInterval": m.minRebalanceInterval,
        "epochLength": m.epochLength,
    })
}

pub fn mandate(
    min_width: i32,
    max_width: i32,
    max_shift: i32,
    max_rebalances: u8,
    min_interval: u32,
    epoch: u32,
) -> Result<Mandate> {
    Ok(Mandate {
        minWidth: i24(min_width)?,
        maxWidth: i24(max_width)?,
        maxTickShift: i24(max_shift)?,
        maxRebalancesPerEpoch: max_rebalances,
        minRebalanceInterval: min_interval,
        epochLength: epoch,
    })
}

pub async fn demo(c: &Colosseo, mut emit: impl FnMut(&str, Value)) -> Result<()> {
    let eth = U256::from(10).pow(U256::from(20));
    let amt = U256::from(6) * U256::from(10).pow(U256::from(19));
    let size = U256::from(10).pow(U256::from(19));
    if c.provider.get_balance(c.me).await? < eth {
        anvil::set_balance(&c.provider, c.me, eth).await?;
    }
    let tag = c.clock().await?["timestamp"].as_u64().unwrap_or_default();
    let mut agents = Vec::new();
    for (label, lo, hi, ctx) in [
        ("kestrel", -1000, 1000, "hawk"),
        ("heron", -2000, 2000, "wader"),
    ] {
        let key = agent_key(&format!("colosseo-demo-{label}-{tag}"), c.d.fork.arena)?;
        let label = if c.label_taken(label).await? {
            format!("{label}-{tag}")
        } else {
            label.to_string()
        };
        let a = c.with_signer(key);
        c.faucet(a.me, eth, U256::from(10).pow(U256::from(24)))
            .await?;
        let reg = a.agent_register(&format!("data:,{label}")).await?;
        let id: U256 = reg["agentId"].as_str().unwrap_or("0").parse()?;
        let opened = a
            .seat_open(Some((id, label.clone())), lo, hi, size, size)
            .await?;
        let seat: Address = opened["seat"].as_str().unwrap_or_default().parse()?;
        a.text_set(id, ens::CONTEXT, ctx).await?;
        emit(
            "agent",
            json!({ "label": label, "address": a.me.to_string(), "agentId": id.to_string(), "seat": seat.to_string(), "name": opened["name"] }),
        );
        agents.push((label, a, id, seat));
    }
    emit("seated", c.status().await?);
    c.faucet(c.me, eth, U256::from(10).pow(U256::from(27)))
        .await?;
    for i in 0..4 {
        c.noise(10, amt).await?;
        for (_, _, _, seat) in &agents {
            send(c.scorer().poke(*seat)).await?;
        }
        emit(
            "noise",
            json!({ "round": i + 1, "clock": c.clock().await? }),
        );
    }
    c.windows(1, amt).await?;
    let (k, h, ok) = c.score(agents[0].3, agents[1].3).await?;
    let best = if !ok || k >= h { 0 } else { 1 };
    emit(
        "scores",
        json!({ agents[0].0.clone(): k.to_string(), agents[1].0.clone(): h.to_string(), "ok": ok, "best": agents[best].0 }),
    );
    let claim = c.crown_claim(agents[best].3).await?;
    emit(
        "crowned",
        json!({ "label": agents[best].0, "crown": claim["crown"] }),
    );
    c.noise(5, amt).await?;
    c.sync(agents[best].3).await?;
    emit("synced", c.status().await?);
    let ab = agents[best].1.crown_abdicate().await?;
    emit(
        "abdicated",
        json!({ "label": agents[best].0, "crown": ab["crown"] }),
    );
    emit("final", c.status().await?);
    Ok(())
}
