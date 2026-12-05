use alloy::primitives::{Address, B256, Bytes, keccak256};
use alloy::providers::DynProvider;
use alloy::sol_types::{SolCall, SolValue};
use eyre::{Result, eyre};

use crate::bindings::{Records, UniversalResolver};

pub const STATUS: &str = "colosseo.status";
pub const SEAT: &str = "colosseo.seat";
pub const SCORE: &str = "colosseo.score";
pub const REIGNS: &str = "colosseo.reigns";
pub const REIGN_BLOCKS: &str = "colosseo.reignBlocks";
pub const SCORED_AT: &str = "colosseo.scoredAt";
pub const CONTEXT: &str = "agent-context";
pub const MANDATE: &str = "colosseo.mandate";

pub const AGENT_KEYS: [&str; 7] = [
    STATUS,
    SEAT,
    SCORE,
    REIGNS,
    REIGN_BLOCKS,
    SCORED_AT,
    CONTEXT,
];

pub fn dns_encode(name: &str) -> Result<Bytes> {
    let mut out = Vec::new();
    for label in name.split('.').filter(|l| !l.is_empty()) {
        if label.len() > 255 {
            return Err(eyre!("label too long: {label}"));
        }
        out.push(label.len() as u8);
        out.extend_from_slice(label.as_bytes());
    }
    out.push(0);
    Ok(out.into())
}

pub fn dns_decode(name: &[u8]) -> String {
    let mut labels = Vec::new();
    let mut i = 0;
    while i < name.len() {
        let n = name[i] as usize;
        if n == 0 || i + 1 + n > name.len() {
            break;
        }
        labels.push(String::from_utf8_lossy(&name[i + 1..i + 1 + n]).into_owned());
        i += 1 + n;
    }
    labels.join(".")
}

pub fn namehash(dns: &[u8]) -> B256 {
    let n = dns.first().copied().unwrap_or(0) as usize;
    if n == 0 {
        return B256::ZERO;
    }
    let parent = namehash(&dns[1 + n..]);
    let label = keccak256(&dns[1..1 + n]);
    keccak256([parent.as_slice(), label.as_slice()].concat())
}

pub struct Ens {
    pub ur: UniversalResolver::UniversalResolverInstance<DynProvider>,
}

impl Ens {
    pub fn new(ur: Address, provider: DynProvider) -> Self {
        Self {
            ur: UniversalResolver::new(ur, provider),
        }
    }

    async fn resolve(&self, name: &str, data: Vec<u8>) -> Result<(Bytes, Address)> {
        let r = self
            .ur
            .resolve(dns_encode(name)?, data.into())
            .call()
            .await?;
        Ok((r._0, r._1))
    }

    pub async fn text(&self, name: &str, key: &str) -> Result<String> {
        let node = namehash(&dns_encode(name)?);
        let call = Records::textCall {
            node,
            key: key.to_string(),
        }
        .abi_encode();
        let (r, _) = self.resolve(name, call).await?;
        Ok(String::abi_decode(&r)?)
    }

    pub async fn data(&self, name: &str, key: &str) -> Result<Bytes> {
        let node = namehash(&dns_encode(name)?);
        let call = Records::dataCall {
            node,
            key: key.to_string(),
        }
        .abi_encode();
        let (r, _) = self.resolve(name, call).await?;
        Ok(Bytes::abi_decode(&r)?)
    }

    pub async fn addr(&self, name: &str) -> Result<(Address, Address)> {
        let node = namehash(&dns_encode(name)?);
        let call = Records::addrCall { node }.abi_encode();
        let (r, resolver) = self.resolve(name, call).await?;
        Ok((Address::abi_decode(&r)?, resolver))
    }
}
