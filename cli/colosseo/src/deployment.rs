use std::path::{Path, PathBuf};

use alloy::primitives::{Address, B256, U256};
use eyre::{Result, WrapErr, eyre};
use serde::{Deserialize, Deserializer};

use crate::bindings::PoolKey;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Fork {
    #[serde(default, deserialize_with = "opt_u64")]
    pub chain_id: Option<u64>,
    #[serde(default)]
    pub deployer: Option<Address>,
    pub tokens: Tokens,
    pub hook: Address,
    pub pool_key: ForkPoolKey,
    pub pool_id: B256,
    pub pool_swap_test: Address,
    #[serde(default)]
    pub modify_liquidity_test: Option<Address>,
    pub factory: Address,
    pub arena: Address,
    pub crown_vault: Address,
    pub scorer: Address,
    pub namer: Address,
    pub arena_label: String,
    #[serde(default)]
    pub params: serde_json::Value,
}

#[derive(Debug, Clone, Deserialize)]
pub struct Tokens {
    pub currency0: Address,
    pub currency1: Address,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ForkPoolKey {
    pub currency0: Address,
    pub currency1: Address,
    #[serde(deserialize_with = "int")]
    pub fee: i64,
    #[serde(deserialize_with = "int")]
    pub tick_spacing: i64,
    pub hooks: Address,
}

#[derive(Debug, Clone, Deserialize)]
pub struct Sepolia {
    pub ens: SepoliaEns,
    pub erc8004: SepoliaAgents,
    pub uniswap: SepoliaUniswap,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SepoliaEns {
    pub universal_resolver: Address,
}

#[derive(Debug, Clone, Deserialize)]
pub struct SepoliaAgents {
    pub identity: Address,
    pub reputation: Address,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SepoliaUniswap {
    pub pool_manager: Address,
    pub state_view: Address,
}

#[derive(Debug, Clone)]
pub struct Deployment {
    pub fork: Fork,
    pub sepolia: Sepolia,
}

impl Deployment {
    pub fn load(fork: &Path, sepolia: &Path) -> Result<Self> {
        Ok(Self {
            fork: read(fork)?,
            sepolia: read(sepolia)?,
        })
    }

    pub fn pool_key(&self) -> PoolKey {
        let k = &self.fork.pool_key;
        PoolKey {
            currency0: k.currency0,
            currency1: k.currency1,
            fee: alloy::primitives::Uint::from(k.fee as u32),
            tickSpacing: alloy::primitives::aliases::I24::try_from(k.tick_spacing)
                .unwrap_or_default(),
            hooks: k.hooks,
        }
    }

    pub fn arena_name(&self) -> String {
        format!("{}.colosseo.eth", self.fork.arena_label)
    }

    pub fn agent_name(&self, label: &str) -> String {
        format!("{label}.{}", self.arena_name())
    }

    pub fn crown_name(&self) -> String {
        self.agent_name("crown")
    }
}

fn read<T: for<'de> Deserialize<'de>>(p: &Path) -> Result<T> {
    let s = std::fs::read_to_string(p).wrap_err_with(|| format!("reading {}", p.display()))?;
    serde_json::from_str(&s).wrap_err_with(|| format!("parsing {}", p.display()))
}

pub fn repo_root() -> Result<PathBuf> {
    let mut d = std::env::current_dir()?;
    loop {
        if d.join("foundry.toml").exists() {
            return Ok(d);
        }
        if !d.pop() {
            return Err(eyre!("foundry.toml not found in any parent directory"));
        }
    }
}

pub fn parse_u256(s: &str) -> Result<U256> {
    let s = s.trim();
    if let Some(h) = s.strip_prefix("0x") {
        return U256::from_str_radix(h, 16).map_err(|e| eyre!("bad number {s}: {e}"));
    }
    if let Some((m, e)) = s.split_once('e') {
        let m = U256::from_str_radix(m, 10).map_err(|x| eyre!("bad number {s}: {x}"))?;
        let e: usize = e.parse()?;
        return Ok(m * U256::from(10).pow(U256::from(e)));
    }
    U256::from_str_radix(s, 10).map_err(|e| eyre!("bad number {s}: {e}"))
}

fn value_i64(v: serde_json::Value) -> Result<i64, String> {
    match v {
        serde_json::Value::Number(n) => n.as_i64().ok_or_else(|| format!("bad integer {n}")),
        serde_json::Value::String(s) => {
            if let Some(h) = s.strip_prefix("0x") {
                i64::from_str_radix(h, 16).map_err(|e| e.to_string())
            } else {
                s.parse()
                    .map_err(|e: std::num::ParseIntError| e.to_string())
            }
        }
        o => Err(format!("expected number, got {o}")),
    }
}

fn int<'de, D: Deserializer<'de>>(d: D) -> Result<i64, D::Error> {
    value_i64(serde_json::Value::deserialize(d)?).map_err(serde::de::Error::custom)
}

fn opt_u64<'de, D: Deserializer<'de>>(d: D) -> Result<Option<u64>, D::Error> {
    match serde_json::Value::deserialize(d)? {
        serde_json::Value::Null => Ok(None),
        v => value_i64(v)
            .map(|x| Some(x as u64))
            .map_err(serde::de::Error::custom),
    }
}
