use alloy::primitives::{Address, B256, U256};
use alloy::providers::{Provider, ProviderBuilder};
use alloy::sol;
use anyhow::Result;

sol! {
    #[sol(rpc)]
    contract Escrow {
        function transactions(uint256 id) external view returns (
            address buyer,
            address seller,
            uint256 amount,
            uint8 state,
            uint256 shipDeadline,
            uint256 confirmDeadline,
            address inviteSigner,
            bytes32 termsHash
        );
    }
}

pub struct OnChainEscrow {
    pub buyer: Address,
    pub seller: Address,
    pub terms_hash: B256,
}

pub async fn escrow_record(rpc_url: &str, contract: Address, id: u64) -> Result<OnChainEscrow> {
    let provider = ProviderBuilder::new().on_http(rpc_url.parse()?);
    let escrow = Escrow::new(contract, provider);
    let t = escrow.transactions(U256::from(id)).call().await?;
    Ok(OnChainEscrow { buyer: t.buyer, seller: t.seller, terms_hash: t.termsHash })
}

pub async fn chain_id(rpc_url: &str) -> Result<u64> {
    let provider = ProviderBuilder::new().on_http(rpc_url.parse()?);
    Ok(provider.get_chain_id().await?)
}
