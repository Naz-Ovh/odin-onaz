use alloy::consensus::{Signed, TxEip1559, TxEip7702, TxEnvelope};
use alloy::dyn_abi::eip712::TypedData;
use alloy::dyn_abi::DynSolValue;
use alloy::eips::eip7702::{Authorization, SignedAuthorization};
use alloy::primitives::{Address, Bytes, TxKind, B256, U256};
use std::collections::HashMap;
use std::str::FromStr;

use crate::common::POOL_N;

pub const FIXTURES_TEXT: &str = include_str!("../../fixtures.txt");

#[derive(Clone)]
pub struct NestedItem {
    pub addr: Address,
    pub amount: U256,
    pub data: Vec<u8>,
}

pub struct Ctx {
    pub sections: HashMap<String, String>,
    pub addr_lower: Vec<String>,
    pub addr_checksum: Vec<String>,
    pub u256_dec_str: Vec<String>,
    pub u256_hex_str: Vec<String>,
    pub u256_dec_vals: Vec<U256>,
    pub u256_hex_vals: Vec<U256>,
    pub keccak_inputs: Vec<Vec<u8>>,
    pub transfer_sig: String,
    pub transfer_addr: Vec<Address>,
    pub transfer_amount: Vec<U256>,
    pub transfer_calldata: Vec<Vec<u8>>,
    pub nested_type: String,
    pub nested_items: Vec<NestedItem>,
    pub nested_encoded: Vec<u8>,
    pub nested_value: DynSolValue,
    pub tx1559_env: Option<TxEnvelope>,
    pub tx1559_raw: Vec<u8>,
    pub tx1559_expected_hash: B256,
    pub tx7702_env: Option<TxEnvelope>,
    pub tx7702_raw: Vec<u8>,
    pub tx7702_expected_hash: B256,
    pub permit_td: Option<TypedData>,
    pub permit_json: String,
    pub permit_expected_hash: B256,
    pub mail_td: Option<TypedData>,
    pub mail_json: String,
    pub mail_expected_hash: B256,
    pub secp_priv: B256,
    pub secp_payload: B256,
    pub secp_expected_sig: [u8; 65],
    pub secp_expected_addr: Address,
    pub rpc_logs_1: String,
    pub rpc_logs_1000: String,
    pub rpc_logs_4000: String,
    pub rpc_receipt: String,
    pub rpc_block: String,
    pub balance_id: u64,
    pub balance_addr: Address,
    pub balance_block: String,
    pub balance_canonical: String,
    pub pool_lower: Vec<String>,
    pub pool_checksum: Vec<String>,
    pub pool_addr: Vec<Address>,
}

fn parse_sections(raw: &str) -> HashMap<String, String> {
    let mut out = HashMap::new();
    let mut pos = 0usize;
    let bytes = raw.as_bytes();
    while pos < bytes.len() {
        assert!(raw[pos..].starts_with("== "), "fixtures: bad section header");
        let name_start = pos + 3;
        let nl = raw[name_start..].find('\n').expect("fixtures: header newline");
        let name_end = name_start + nl;
        let name = raw[name_start..name_end].to_string();
        let val_start = name_end + 1;
        let next = raw[val_start..].find("\n== ").map(|i| val_start + i);
        let mut val_end = next.unwrap_or(raw.len());
        if val_end > val_start && bytes[val_end - 1] == b'\n' {
            val_end -= 1;
        }
        out.insert(name, raw[val_start..val_end].to_string());
        pos = match next {
            Some(i) => i + 1,
            None => raw.len(),
        };
    }
    out
}

fn sec<'a>(ctx: &'a Ctx, name: &str) -> &'a str {
    ctx.sections.get(name).unwrap_or_else(|| panic!("fixtures: missing {name}")).as_str()
}

fn lines(s: &str) -> Vec<&str> {
    s.split('\n').collect()
}

fn parse_hex_bytes(s: &str) -> Vec<u8> {
    let body = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")).unwrap_or(s);
    assert!(!body.is_empty() || s.len() >= 2, "fixtures: bad hex");
    assert!(body.len() % 2 == 0, "fixtures: odd hex");
    let mut out = Vec::with_capacity(body.len() / 2);
    let b = body.as_bytes();
    let mut i = 0;
    while i < b.len() {
        let hi = crate::common::hex_nibble(b[i]).expect("hex hi");
        let lo = crate::common::hex_nibble(b[i + 1]).expect("hex lo");
        out.push((hi << 4) | lo);
        i += 2;
    }
    out
}

fn parse_addr(s: &str) -> Address {
    Address::from_str(s).expect("fixtures: address")
}

fn parse_hash(s: &str) -> B256 {
    B256::from_str(s).expect("fixtures: hash")
}

fn parse_dec(s: &str) -> U256 {
    U256::from_str_radix(s, 10).expect("fixtures: decimal")
}

fn parse_hex_u256(s: &str) -> U256 {
    let body = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")).unwrap_or(s);
    U256::from_str_radix(body, 16).expect("fixtures: hex u256")
}

fn parse_u64(s: &str) -> u64 {
    s.parse::<u64>().expect("fixtures: u64")
}

fn init_basic(ctx: &mut Ctx) {
    let lower_text = sec(ctx, "addresses_lower").to_string();
    let checksum_text = sec(ctx, "addresses_checksum").to_string();
    let dec_text = sec(ctx, "u256_dec").to_string();
    let hex_text = sec(ctx, "u256_hex").to_string();
    let k32 = sec(ctx, "keccak_32").to_string();
    let k68 = sec(ctx, "keccak_68").to_string();
    let k4096 = sec(ctx, "keccak_4096").to_string();
    ctx.addr_lower = lines(&lower_text).iter().map(|s| s.to_string()).collect();
    ctx.addr_checksum = lines(&checksum_text).iter().map(|s| s.to_string()).collect();
    assert_eq!(ctx.addr_lower.len(), 8);
    assert_eq!(ctx.addr_checksum.len(), 8);
    for s in lines(&dec_text) {
        ctx.u256_dec_str.push(s.to_string());
        ctx.u256_dec_vals.push(parse_dec(s));
    }
    for s in lines(&hex_text) {
        ctx.u256_hex_str.push(s.to_string());
        ctx.u256_hex_vals.push(parse_hex_u256(s));
    }
    assert_eq!(ctx.u256_dec_str.len(), 8);
    assert_eq!(ctx.u256_hex_str.len(), 8);
    ctx.keccak_inputs.push(parse_hex_bytes(&k32));
    ctx.keccak_inputs.push(parse_hex_bytes(&k68));
    ctx.keccak_inputs.push(parse_hex_bytes(&k4096));
    assert_eq!(ctx.keccak_inputs[0].len(), 32);
    assert_eq!(ctx.keccak_inputs[1].len(), 68);
    assert_eq!(ctx.keccak_inputs[2].len(), 4096);
}

fn init_abi(ctx: &mut Ctx) {
    ctx.transfer_sig = sec(ctx, "transfer_sig").to_string();
    let addrs_text = sec(ctx, "transfer_addresses").to_string();
    let amts_text = sec(ctx, "transfer_amounts").to_string();
    let calls_text = sec(ctx, "transfer_calldatas").to_string();
    let addrs = lines(&addrs_text);
    let amts = lines(&amts_text);
    let calls = lines(&calls_text);
    for i in 0..8 {
        ctx.transfer_addr.push(parse_addr(addrs[i]));
        ctx.transfer_amount.push(parse_dec(amts[i]));
        ctx.transfer_calldata.push(parse_hex_bytes(calls[i]));
    }
    ctx.nested_type = sec(ctx, "nested_type").to_string();
    let naddr_text = sec(ctx, "nested_addresses").to_string();
    let namt_text = sec(ctx, "nested_amounts").to_string();
    let ndata_text = sec(ctx, "nested_bytes").to_string();
    let nenc_text = sec(ctx, "nested_encoded").to_string();
    let naddr = lines(&naddr_text);
    let namt = lines(&namt_text);
    let ndata = lines(&ndata_text);
    for i in 0..3 {
        ctx.nested_items.push(NestedItem {
            addr: parse_addr(naddr[i]),
            amount: parse_dec(namt[i]),
            data: parse_hex_bytes(ndata[i]),
        });
    }
    ctx.nested_encoded = parse_hex_bytes(&nenc_text);
    let items: Vec<DynSolValue> = ctx
        .nested_items
        .iter()
        .map(|it| {
            DynSolValue::Tuple(vec![
                DynSolValue::Address(it.addr),
                DynSolValue::Uint(it.amount, 256),
                DynSolValue::Bytes(it.data.clone()),
            ])
        })
        .collect();
    ctx.nested_value = DynSolValue::Array(items);
}

fn init_tx(ctx: &mut Ctx) {
    let data1559 = parse_hex_bytes(sec(ctx, "tx1559_data"));
    let tx1559 = TxEip1559 {
        chain_id: parse_u64(sec(ctx, "tx1559_chain_id")),
        nonce: parse_u64(sec(ctx, "tx1559_nonce")),
        gas_limit: parse_u64(sec(ctx, "tx1559_gas_limit")),
        max_fee_per_gas: parse_dec(sec(ctx, "tx1559_max_fee")).to::<u128>(),
        max_priority_fee_per_gas: parse_dec(sec(ctx, "tx1559_max_priority_fee")).to::<u128>(),
        to: TxKind::Call(parse_addr(sec(ctx, "tx1559_to"))),
        value: parse_dec(sec(ctx, "tx1559_value")),
        access_list: Default::default(),
        input: Bytes::from(data1559),
    };
    let sig1559 = alloy::primitives::Signature::new(
        parse_hex_u256(sec(ctx, "tx1559_r")),
        parse_hex_u256(sec(ctx, "tx1559_s")),
        parse_u64(sec(ctx, "tx1559_y_parity")) != 0,
    );
    ctx.tx1559_env = Some(Signed::new_unhashed(tx1559, sig1559).into());
    ctx.tx1559_raw = parse_hex_bytes(sec(ctx, "tx1559_raw"));
    ctx.tx1559_expected_hash = parse_hash(sec(ctx, "tx1559_hash"));

    let auth = Authorization {
        chain_id: parse_dec(sec(ctx, "tx7702_auth_chain_id")),
        address: parse_addr(sec(ctx, "tx7702_auth_address")),
        nonce: parse_u64(sec(ctx, "tx7702_auth_nonce")),
    };
    let sauth = SignedAuthorization::new_unchecked(
        auth,
        parse_u64(sec(ctx, "tx7702_auth_y_parity")) as u8,
        parse_hex_u256(sec(ctx, "tx7702_auth_r")),
        parse_hex_u256(sec(ctx, "tx7702_auth_s")),
    );
    let tx7702 = TxEip7702 {
        chain_id: parse_u64(sec(ctx, "tx7702_chain_id")),
        nonce: parse_u64(sec(ctx, "tx7702_nonce")),
        gas_limit: parse_u64(sec(ctx, "tx7702_gas_limit")),
        max_fee_per_gas: parse_dec(sec(ctx, "tx7702_max_fee")).to::<u128>(),
        max_priority_fee_per_gas: parse_dec(sec(ctx, "tx7702_max_priority_fee")).to::<u128>(),
        to: parse_addr(sec(ctx, "tx7702_to")),
        value: parse_dec(sec(ctx, "tx7702_value")),
        access_list: Default::default(),
        authorization_list: vec![sauth],
        input: Bytes::from(parse_hex_bytes(sec(ctx, "tx7702_data"))),
    };
    let sig7702 = alloy::primitives::Signature::new(
        parse_hex_u256(sec(ctx, "tx7702_r")),
        parse_hex_u256(sec(ctx, "tx7702_s")),
        parse_u64(sec(ctx, "tx7702_y_parity")) != 0,
    );
    ctx.tx7702_env = Some(Signed::new_unhashed(tx7702, sig7702).into());
    ctx.tx7702_raw = parse_hex_bytes(sec(ctx, "tx7702_raw"));
    ctx.tx7702_expected_hash = parse_hash(sec(ctx, "tx7702_hash"));
}

fn init_eip712(ctx: &mut Ctx) {
    ctx.permit_json = sec(ctx, "eip712_permit").to_string();
    ctx.permit_td = Some(serde_json::from_str(&ctx.permit_json).expect("fixtures: permit typed data"));
    ctx.permit_expected_hash = parse_hash(sec(ctx, "eip712_permit_hash"));
    ctx.mail_json = sec(ctx, "eip712_mail").to_string();
    ctx.mail_td = Some(serde_json::from_str(&ctx.mail_json).expect("fixtures: mail typed data"));
    ctx.mail_expected_hash = parse_hash(sec(ctx, "eip712_mail_hash"));
}

fn init_secp(ctx: &mut Ctx) {
    let priv_bytes = parse_hex_bytes(sec(ctx, "secp_private_key"));
    ctx.secp_priv = B256::from_slice(&priv_bytes);
    let payload = parse_hex_bytes(sec(ctx, "secp_payload"));
    ctx.secp_payload = B256::from_slice(&payload);
    let sig = parse_hex_bytes(sec(ctx, "secp_signature"));
    assert_eq!(sig.len(), 65);
    ctx.secp_expected_sig.copy_from_slice(&sig);
    ctx.secp_expected_addr = parse_addr(sec(ctx, "secp_address"));
}

fn init_rpc(ctx: &mut Ctx) {
    ctx.rpc_logs_1 = sec(ctx, "rpc_logs_1_response").to_string();
    ctx.rpc_logs_1000 = sec(ctx, "rpc_logs_1000_response").to_string();
    ctx.rpc_logs_4000 = sec(ctx, "rpc_logs_4000_response").to_string();
    ctx.rpc_receipt = sec(ctx, "rpc_receipt_response").to_string();
    ctx.rpc_block = sec(ctx, "rpc_block_response").to_string();
    ctx.balance_id = parse_u64(sec(ctx, "balance_id"));
    ctx.balance_addr = parse_addr(sec(ctx, "balance_address"));
    ctx.balance_block = sec(ctx, "balance_block").to_string();
    ctx.balance_canonical = sec(ctx, "balance_request_canonical").to_string();
}

fn init_pools(ctx: &mut Ctx) {
    let base = ctx.addr_lower[0].as_bytes().to_vec();
    assert_eq!(base.len(), 42);
    let digits = b"0123456789abcdef";
    ctx.pool_lower.reserve(POOL_N);
    ctx.pool_checksum.reserve(POOL_N);
    ctx.pool_addr.reserve(POOL_N);
    for i in 0..POOL_N {
        let mut buf = base.clone();
        for j in 0..8 {
            let shift = 4 * (7 - j);
            buf[34 + j] = digits[((i >> shift) & 0xf) as usize];
        }
        let s = String::from_utf8(buf).expect("pool lower utf8");
        let addr = Address::from_str(&s).expect("pool address");
        let mut cbuf = [0u8; 42];
        let cs = addr.to_checksum_raw(&mut cbuf, None).to_string();
        ctx.pool_addr.push(addr);
        ctx.pool_lower.push(s);
        ctx.pool_checksum.push(cs);
    }
}

pub fn init_fixtures(with_pools: bool) -> Ctx {
    let sections = parse_sections(FIXTURES_TEXT);
    let mut ctx = Ctx {
        sections,
        addr_lower: Vec::new(),
        addr_checksum: Vec::new(),
        u256_dec_str: Vec::new(),
        u256_hex_str: Vec::new(),
        u256_dec_vals: Vec::new(),
        u256_hex_vals: Vec::new(),
        keccak_inputs: Vec::new(),
        transfer_sig: String::new(),
        transfer_addr: Vec::new(),
        transfer_amount: Vec::new(),
        transfer_calldata: Vec::new(),
        nested_type: String::new(),
        nested_items: Vec::new(),
        nested_encoded: Vec::new(),
        nested_value: DynSolValue::Bool(false),
        tx1559_env: None,
        tx1559_raw: Vec::new(),
        tx1559_expected_hash: B256::ZERO,
        tx7702_env: None,
        tx7702_raw: Vec::new(),
        tx7702_expected_hash: B256::ZERO,
        permit_td: None,
        permit_json: String::new(),
        permit_expected_hash: B256::ZERO,
        mail_td: None,
        mail_json: String::new(),
        mail_expected_hash: B256::ZERO,
        secp_priv: B256::ZERO,
        secp_payload: B256::ZERO,
        secp_expected_sig: [0u8; 65],
        secp_expected_addr: Address::ZERO,
        rpc_logs_1: String::new(),
        rpc_logs_1000: String::new(),
        rpc_logs_4000: String::new(),
        rpc_receipt: String::new(),
        rpc_block: String::new(),
        balance_id: 0,
        balance_addr: Address::ZERO,
        balance_block: String::new(),
        balance_canonical: String::new(),
        pool_lower: Vec::new(),
        pool_checksum: Vec::new(),
        pool_addr: Vec::new(),
    };
    init_basic(&mut ctx);
    init_abi(&mut ctx);
    init_tx(&mut ctx);
    init_eip712(&mut ctx);
    init_secp(&mut ctx);
    init_rpc(&mut ctx);
    if with_pools {
        init_pools(&mut ctx);
    }
    ctx
}
