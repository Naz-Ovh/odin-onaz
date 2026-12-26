use alloy::dyn_abi::{DynSolCall, DynSolType, DynSolValue, Specifier};
use alloy::json_abi::Function;
use alloy::sol_types::SolCall;
use std::str::FromStr;

use crate::common::*;
use crate::fixtures::Ctx;

alloy::sol! {
    function transfer(address to, uint256 value);
}

fn make_transfer_call(sig: &str) -> DynSolCall {
    let func = Function::parse(sig).expect("parse function");
    Specifier::<DynSolCall>::resolve(&func).expect("resolve function")
}

pub fn row_erc20_encode_static(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for i in 0..8 {
            let call = transferCall { to: ctx.transfer_addr[i], value: ctx.transfer_amount[i] };
            let out = call.abi_encode();
            assert_eq!(out, ctx.transfer_calldata[i], "static encode fixture mismatch");
            h = fnv_bytes(h, &out);
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let idx = i & 7;
        let call = transferCall {
            to: std::hint::black_box(ctx.transfer_addr[idx]),
            value: std::hint::black_box(ctx.transfer_amount[idx]),
        };
        let out = std::hint::black_box(call.abi_encode());
        consume_bytes(&mut sink, &out);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_erc20_encode_generated(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_erc20_encode_static(ctx, mode, iters)
}

pub fn row_erc20_decode_direct(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_erc20_decode_static(ctx, mode, iters)
}

pub fn row_erc20_encode_dynamic(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for i in 0..8 {
            let call = make_transfer_call(&ctx.transfer_sig);
            let values = [
                DynSolValue::Address(ctx.transfer_addr[i]),
                DynSolValue::Uint(ctx.transfer_amount[i], 256),
            ];
            let out = call.abi_encode_input(&values).expect("dynamic encode");
            assert_eq!(out, ctx.transfer_calldata[i], "dynamic encode fixture mismatch");
            h = fnv_bytes(h, &out);
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let idx = i & 7;
        let call = make_transfer_call(&ctx.transfer_sig);
        let values = [
            DynSolValue::Address(std::hint::black_box(ctx.transfer_addr[idx])),
            DynSolValue::Uint(std::hint::black_box(ctx.transfer_amount[idx]), 256),
        ];
        if let Ok(out) = call.abi_encode_input(&values) {
            consume_bytes(&mut sink, &out);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

fn feed_transfer(vals: &[DynSolValue], mut h: u64) -> u64 {
    match &vals[0] {
        DynSolValue::Address(a) => h = fnv_addr(h, *a),
        _ => panic!("expected address"),
    }
    match &vals[1] {
        DynSolValue::Uint(v, _) => h = fnv_u256(h, *v),
        _ => panic!("expected uint"),
    }
    h
}

fn consume_transfer(vals: &[DynSolValue], sink: &mut u64) {
    if let DynSolValue::Address(a) = &vals[0] {
        *sink ^= (a.0[0] as u64) | ((a.0[19] as u64) << 8);
    }
    if let DynSolValue::Uint(v, _) = &vals[1] {
        *sink ^= v.as_limbs()[0] ^ (v.as_limbs()[3] << 1);
    }
}

fn row_erc20_decode_common(ctx: &mut Ctx, is_dynamic: bool, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for i in 0..8 {
            let data = &ctx.transfer_calldata[i];
            let vals: Vec<DynSolValue> = if is_dynamic {
                let call = make_transfer_call(&ctx.transfer_sig);
                assert!(data.len() >= 4 && data[..4] == call.selector()[..]);
                call.abi_decode_input(&data[4..]).expect("dynamic decode")
            } else {
                let call = transferCall::abi_decode(data).expect("static decode");
                vec![DynSolValue::Address(call.to), DynSolValue::Uint(call.value, 256)]
            };
            h = feed_transfer(&vals, h);
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let idx = i & 7;
        let data = &ctx.transfer_calldata[idx];
        if is_dynamic {
            let call = make_transfer_call(&ctx.transfer_sig);
            if data.len() >= 4 && data[..4] == call.selector()[..] {
                if let Ok(vals) = call.abi_decode_input(&data[4..]) {
                    consume_transfer(&vals, &mut sink);
                }
            }
        } else {
            if let Ok(call) = transferCall::abi_decode(data) {
                sink ^= (call.to.0[0] as u64)
                    | ((call.to.0[19] as u64) << 8)
                    | (call.value.as_limbs()[0] << 16);
            }
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_erc20_decode_static(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_erc20_decode_common(ctx, false, mode, iters)
}

pub fn row_erc20_decode_dynamic(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_erc20_decode_common(ctx, true, mode, iters)
}

fn feed_nested(value: &DynSolValue, mut h: u64) -> u64 {
    match value {
        DynSolValue::Array(items) => {
            h = fnv_u64(h, items.len() as u64);
            for item in items {
                if let DynSolValue::Tuple(fields) = item {
                    if let DynSolValue::Address(a) = &fields[0] {
                        h = fnv_addr(h, *a);
                    }
                    if let DynSolValue::Uint(v, _) = &fields[1] {
                        h = fnv_u256(h, *v);
                    }
                    if let DynSolValue::Bytes(b) = &fields[2] {
                        h = fnv_u64(h, b.len() as u64);
                        h = fnv_bytes(h, b);
                    }
                }
            }
        }
        _ => panic!("expected array"),
    }
    h
}

pub fn row_tuple_array_encode(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let _ty = DynSolType::from_str(&ctx.nested_type).expect("nested parse");
        let out = ctx.nested_value.abi_encode_params();
        assert_eq!(out, ctx.nested_encoded, "nested encode fixture mismatch");
        return fnv_bytes(FNV_OFFSET, &out);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let _ty = std::hint::black_box(DynSolType::from_str(&ctx.nested_type).unwrap());
        let out = std::hint::black_box(ctx.nested_value.abi_encode_params());
        consume_bytes(&mut sink, &out);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_tuple_array_decode(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let ty = DynSolType::from_str(&ctx.nested_type).expect("nested parse");
        let val = ty.abi_decode_params(&ctx.nested_encoded).expect("nested decode");
        return feed_nested(&val, FNV_OFFSET);
    }
    let mut sink = 0u64;
    let data = &mut ctx.nested_encoded;
    let dlen = data.len();
    for i in 0..iters {
        data[dlen - 1] = i as u8;
        let ty = std::hint::black_box(DynSolType::from_str(&ctx.nested_type).unwrap());
        if let Ok(val) = ty.abi_decode_params(std::hint::black_box(data.as_slice())) {
            match &val {
                DynSolValue::Array(items) => {
                    sink ^= items.len() as u64;
                    if let DynSolValue::Tuple(fields) = &items[0] {
                        if let DynSolValue::Address(a) = &fields[0] {
                            sink ^= (a.0[0] as u64) | ((a.0[19] as u64) << 8);
                        }
                        if let DynSolValue::Bytes(b) = &fields[2] {
                            sink ^= b.len() as u64;
                        }
                    }
                }
                _ => {}
            }
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

