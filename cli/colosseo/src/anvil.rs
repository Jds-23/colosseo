use alloy::primitives::{Address, U256};
use alloy::providers::DynProvider;
use alloy::providers::ext::AnvilApi;
use eyre::Result;

pub async fn increase_time(p: &DynProvider, secs: u64) -> Result<()> {
    p.anvil_increase_time(secs).await?;
    Ok(())
}

pub async fn mine(p: &DynProvider, n: u64) -> Result<()> {
    p.anvil_mine(Some(n), None).await?;
    Ok(())
}

pub async fn skip(p: &DynProvider, secs: u64) -> Result<()> {
    increase_time(p, secs).await?;
    mine(p, 1).await
}

pub async fn set_balance(p: &DynProvider, who: Address, wei: U256) -> Result<()> {
    p.anvil_set_balance(who, wei).await?;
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
