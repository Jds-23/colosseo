use alloy::primitives::{Address, U64, U256};
use alloy::providers::ext::AnvilApi;
use alloy::providers::{DynProvider, Provider};
use eyre::Result;
use serde_json::Value;

pub async fn increase_time(p: &DynProvider, secs: u64) -> Result<()> {
    p.raw_request::<_, Value>("evm_increaseTime".into(), (U64::from(secs),))
        .await?;
    Ok(())
}

pub async fn mine(p: &DynProvider, n: u64) -> Result<()> {
    for _ in 0..n {
        p.raw_request::<_, Value>("evm_mine".into(), ()).await?;
    }
    Ok(())
}

pub async fn skip(p: &DynProvider, secs: u64) -> Result<()> {
    increase_time(p, secs).await?;
    mine(p, 1).await
}

pub async fn set_balance(p: &DynProvider, who: Address, wei: U256) -> Result<()> {
    if p.anvil_set_balance(who, wei).await.is_err() {
        p.raw_request::<_, Value>("tenderly_setBalance".into(), (vec![who], wei))
            .await?;
    }
    Ok(())
}

pub async fn impersonate(p: &DynProvider, who: Address) -> Result<()> {
    p.anvil_impersonate_account(who).await?;
    Ok(())
}

pub async fn stop_impersonating(p: &DynProvider, who: Address) -> Result<()> {
    p.anvil_stop_impersonating_account(who).await?;
    Ok(())
}
