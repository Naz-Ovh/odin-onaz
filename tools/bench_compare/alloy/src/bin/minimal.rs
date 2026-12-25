use alloy::consensus::crypto::secp256k1::sign_message;
use alloy::consensus::{SignableTransaction, Signed, TxEip1559, TxEnvelope};
use alloy::eips::eip2718::Encodable2718;
use alloy::primitives::{Address, B256, TxKind, U256};

fn main() {
    let to: Address = "0x70997970c51812dc3a010c7d01b50e0d17dc79c8".parse().unwrap();
    let key: B256 = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80".parse().unwrap();
    let tx = TxEip1559 {
        chain_id: 1,
        nonce: 0,
        gas_limit: 21000,
        max_fee_per_gas: 20_000_000_000,
        max_priority_fee_per_gas: 1_000_000_000,
        to: TxKind::Call(to),
        value: U256::from(1),
        access_list: Default::default(),
        input: Default::default(),
    };
    let hash = tx.signature_hash();
    let sig = sign_message(key, hash).unwrap();
    let env: TxEnvelope = Signed::new_unhashed(tx, sig).into();
    let raw = env.encoded_2718();
    println!("{}", raw.len());
}
