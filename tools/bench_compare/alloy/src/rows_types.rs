use alloy::primitives::{keccak256, Address, U256};
use std::str::FromStr;

use crate::common::*;
use crate::fixtures::Ctx;

fn row_keccak(ctx: &mut Ctx, which: usize, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let buf = &mut ctx.keccak_inputs[which];
        let mut h = FNV_OFFSET;
        let last = buf.len() - 1;
        for i in 0..8usize {
            let orig = buf[last];
            buf[last] = (i + 1) as u8;
            let d = keccak256(&buf[..]);
            h = fnv_hash(h, d);
            buf[last] = orig;
        }
        return h;
    }
    let mut sink = 0u64;
    let buf = &mut ctx.keccak_inputs[which];
    let last = buf.len() - 1;
    for i in 0..iters {
        buf[last] = i as u8;
        let d = keccak256(std::hint::black_box(&buf[..]));
        consume_hash(&mut sink, d);
    }
    sink
}

pub fn row_keccak_32(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_keccak(ctx, 0, mode, iters)
}

pub fn row_keccak_68(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_keccak(ctx, 1, mode, iters)
}

pub fn row_keccak_4096(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_keccak(ctx, 2, mode, iters)
}

fn row_addr_parse(ctx: &mut Ctx, checksummed: bool, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        let list = if checksummed { &ctx.addr_checksum } else { &ctx.addr_lower };
        for s in list.iter() {
            let a = if checksummed {
                Address::parse_checksummed(s, None).map_err(|_| ()).expect("checksum fixture")
            } else {
                Address::from_str(s).map_err(|_| ()).expect("lower fixture")
            };
            h = fnv_addr(h, a);
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let idx = i % POOL_N;
        let s = if checksummed { &ctx.pool_checksum[idx] } else { &ctx.pool_lower[idx] };
        let s = std::hint::black_box(s.as_str());
        let a = if checksummed {
            Address::parse_checksummed(s, None).ok()
        } else {
            Address::from_str(s).ok()
        };
        if let Some(a) = a {
            sink ^= (a.0[0] as u64) | ((a.0[19] as u64) << 8) | ((a.0[10] as u64) << 16);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_address_parse_lower(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_addr_parse(ctx, false, mode, iters)
}

pub fn row_address_parse_checksum(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    row_addr_parse(ctx, true, mode, iters)
}

pub fn row_address_checksum_write(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for i in 0..8 {
            let a = Address::from_str(&ctx.addr_lower[i]).expect("checksum fixture");
            let mut buf = [0u8; 42];
            let s = a.to_checksum_raw(&mut buf, None);
            assert_eq!(&*s, ctx.addr_checksum[i].as_str(), "checksum fixture mismatch");
            h = fnv_bytes(h, s.as_bytes());
        }
        return h;
    }
    let mut sink = 0u64;
    let mut buf = [0u8; 42];
    for i in 0..iters {
        let idx = i % POOL_N;
        let a = std::hint::black_box(ctx.pool_addr[idx]);
        let s = a.to_checksum_raw(&mut buf, None);
        sink ^= (s.as_bytes()[0] as u64)
            | ((s.as_bytes()[41] as u64) << 8)
            | ((s.as_bytes()[20] as u64) << 16);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_u256_dec_read(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for s in ctx.u256_dec_str.iter() {
            let v = s.parse::<U256>().expect("decimal fixture");
            h = fnv_u256(h, v);
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let s = std::hint::black_box(ctx.u256_dec_str[i & 7].as_str());
        if let Ok(v) = s.parse::<U256>() {
            let be = v.to_be_bytes::<32>();
            sink ^= (be[0] as u64) | ((be[31] as u64) << 8) | ((be[15] as u64) << 16);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_u256_hex_read(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for s in ctx.u256_hex_str.iter() {
            let body = s.trim_start_matches("0x");
            let v = U256::from_str_radix(body, 16).expect("hex fixture");
            h = fnv_u256(h, v);
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let s = std::hint::black_box(ctx.u256_hex_str[i & 7].as_str());
        let body = s.strip_prefix("0x").unwrap_or(s);
        if let Ok(v) = U256::from_str_radix(body, 16) {
            let be = v.to_be_bytes::<32>();
            sink ^= (be[0] as u64) | ((be[31] as u64) << 8) | ((be[15] as u64) << 16);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_u256_dec_write(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for i in 0..8 {
            let s = ctx.u256_dec_vals[i].to_string();
            assert_eq!(s, ctx.u256_dec_str[i], "decimal write mismatch");
            h = fnv_bytes(h, s.as_bytes());
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let v = std::hint::black_box(ctx.u256_dec_vals[i & 7]);
        let s = v.to_string();
        let b = s.as_bytes();
        sink ^= (b[0] as u64) | ((b[b.len() - 1] as u64) << 8) | ((b.len() as u64) << 16);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_u256_hex_write(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let mut h = FNV_OFFSET;
        for i in 0..8 {
            let s = format!("0x{:x}", ctx.u256_hex_vals[i]);
            assert_eq!(s, ctx.u256_hex_str[i], "hex write mismatch");
            h = fnv_bytes(h, s.as_bytes());
        }
        return h;
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let v = std::hint::black_box(ctx.u256_hex_vals[i & 7]);
        let s = format!("0x{v:x}");
        let b = s.as_bytes();
        sink ^= (b[0] as u64) | ((b[b.len() - 1] as u64) << 8) | ((b.len() as u64) << 16);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}
