use alloy::primitives::{Address, B256};
use alloy::rpc::json_rpc::{Id, Request, Response, ResponsePayload};
use alloy::rpc::types::{Block, Log, TransactionReceipt};
use alloy::rpc::types::BlockTransactions;

use crate::common::*;
use crate::fixtures::Ctx;

fn feed_opt_u64(h: u64, v: Option<u64>) -> u64 {
    match v {
        Some(x) => fnv_u64(fnv_u8(h, 1), x),
        None => fnv_u8(h, 0),
    }
}

fn feed_opt_hash(h: u64, v: Option<B256>) -> u64 {
    match v {
        Some(x) => fnv_hash(fnv_u8(h, 1), x),
        None => fnv_u8(h, 0),
    }
}

fn feed_opt_addr(h: u64, v: Option<Address>) -> u64 {
    match v {
        Some(x) => fnv_addr(fnv_u8(h, 1), x),
        None => fnv_u8(h, 0),
    }
}


fn feed_log(mut h: u64, l: &Log) -> u64 {
    h = fnv_addr(h, l.inner.address);
    let topics = l.inner.data.topics();
    h = fnv_u64(h, topics.len() as u64);
    for t in topics {
        h = fnv_hash(h, *t);
    }
    let data = &l.inner.data.data;
    h = fnv_u64(h, data.len() as u64);
    h = fnv_bytes(h, data);
    h = feed_opt_u64(h, l.block_number);
    h = feed_opt_hash(h, l.block_hash);
    h = feed_opt_hash(h, l.transaction_hash);
    h = feed_opt_u64(h, l.transaction_index);
    h = feed_opt_u64(h, l.log_index);
    h = fnv_u8(h, if l.removed { 1 } else { 0 });
    h
}

fn consume_log(sink: &mut u64, l: &Log) {
    *sink ^= (l.inner.address.0[0] as u64) | ((l.inner.address.0[19] as u64) << 8);
    if let Some(idx) = l.log_index {
        *sink ^= idx;
    }
    *sink ^= l.inner.data.data.len() as u64;
}

fn decode_response<T: serde::de::DeserializeOwned>(raw: &str) -> T {
    let resp: Response<T> = serde_json::from_str(raw).expect("response decode");
    match resp.payload {
        ResponsePayload::Success(v) => v,
        ResponsePayload::Failure(e) => panic!("rpc error: {e:?}"),
    }
}

fn row_rpc_logs(raw: &str, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let logs: Vec<Log> = decode_response(raw);
        let mut h = FNV_OFFSET;
        for l in logs.iter() {
            h = feed_log(h, l);
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let logs: Vec<Log> = decode_response(std::hint::black_box(raw));
        sink ^= logs.len() as u64;
        if let Some(first) = logs.first() {
            consume_log(&mut sink, first);
        }
        if let Some(last) = logs.last() {
            consume_log(&mut sink, last);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_rpc_logs_1(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_rpc_logs(&ctx.rpc_logs_1, mode, iters)
}

pub fn row_rpc_logs_1000(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_rpc_logs(&ctx.rpc_logs_1000, mode, iters)
}

pub fn row_rpc_logs_4000(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_rpc_logs(&ctx.rpc_logs_4000, mode, iters)
}

fn feed_receipt(mut h: u64, r: &TransactionReceipt) -> u64 {
    h = fnv_hash(h, r.transaction_hash);
    h = fnv_u64(h, r.transaction_index.unwrap_or(0));
    h = feed_opt_hash(h, r.block_hash);
    h = feed_opt_u64(h, r.block_number);
    h = fnv_addr(h, r.from);
    h = feed_opt_addr(h, r.to);
    h = feed_opt_addr(h, r.contract_address);
    h = fnv_u64(h, r.inner.cumulative_gas_used());
    h = fnv_u64(h, r.gas_used);
    h = fnv_u64(fnv_u8(h, 1), r.effective_gas_price as u64);
    h = fnv_u64(fnv_u8(h, 1), if r.inner.status() { 1 } else { 0 });
    h = fnv_u64(fnv_u8(h, 1), u8::from(r.inner.tx_type()) as u64);
    let logs = r.inner.logs();
    h = fnv_u64(h, logs.len() as u64);
    for l in logs {
        h = feed_log(h, l);
    }
    h
}

pub fn row_rpc_receipt(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    let raw = &ctx.rpc_receipt;
    if mode == Mode::Verify {
        let r: TransactionReceipt = decode_response(raw);
        return feed_receipt(FNV_OFFSET, &r);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let r: TransactionReceipt = decode_response(std::hint::black_box(raw.as_str()));
        sink ^= (r.transaction_hash.0[0] as u64)
            | (r.gas_used << 8)
            | (r.inner.logs().len() as u64);
        if let Some(first) = r.inner.logs().first() {
            consume_log(&mut sink, first);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

fn feed_block(mut h: u64, b: &Block) -> u64 {
    h = feed_opt_u64(h, Some(b.header.inner.number));
    h = feed_opt_hash(h, Some(b.header.hash));
    h = fnv_hash(h, b.header.inner.parent_hash);
    h = fnv_u64(h, b.header.inner.timestamp);
    h = fnv_u64(h, b.header.inner.gas_limit);
    h = fnv_u64(h, b.header.inner.gas_used);
    h = match b.header.inner.base_fee_per_gas {
        Some(x) => fnv_u64(fnv_u8(h, 1), x),
        None => fnv_u8(h, 0),
    };
    h = fnv_addr(h, b.header.inner.beneficiary);
    match &b.transactions {
        BlockTransactions::Hashes(hashes) => {
            h = fnv_u64(h, hashes.len() as u64);
            for t in hashes {
                h = fnv_hash(h, *t);
            }
        }
        _ => panic!("expected hashes"),
    }
    h
}

pub fn row_rpc_block(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    let raw = &ctx.rpc_block;
    if mode == Mode::Verify {
        let b: Block = decode_response(raw);
        return feed_block(FNV_OFFSET, &b);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let b: Block = decode_response(std::hint::black_box(raw.as_str()));
        sink ^= b.header.inner.timestamp | (b.header.inner.gas_used << 8);
        if let BlockTransactions::Hashes(hashes) = &b.transactions {
            sink ^= hashes.len() as u64;
            if let Some(h0) = hashes.first() {
                sink ^= h0.0[0] as u64;
            }
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_rpc_get_balance_request(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let req = Request::new(
            "eth_getBalance",
            Id::Number(ctx.balance_id),
            (ctx.balance_addr, ctx.balance_block.as_str()),
        );
        let s = serde_json::to_string(&req).expect("serialize request");
        let canon = canonical_json(&s).expect("canonical json");
        assert_eq!(canon, ctx.balance_canonical, "balance request fixture mismatch");
        return fnv_bytes(FNV_OFFSET, canon.as_bytes());
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let req = Request::new(
            "eth_getBalance",
            Id::Number(ctx.balance_id + (i & 7) as u64),
            (ctx.balance_addr, ctx.balance_block.as_str()),
        );
        let s = std::hint::black_box(serde_json::to_string(&req).expect("serialize request"));
        consume_bytes(&mut sink, s.as_bytes());
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}
