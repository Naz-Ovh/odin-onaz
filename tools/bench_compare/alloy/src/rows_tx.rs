use alloy::consensus::crypto::secp256k1::{recover_signer, sign_message};
use alloy::consensus::TxEnvelope;
use alloy::eips::eip2718::{Decodable2718, Encodable2718};
use alloy::primitives::{keccak256, Signature, U256};

use crate::common::*;
use crate::fixtures::Ctx;

pub fn row_tx1559_encode(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    let env = ctx.tx1559_env.as_ref().unwrap();
    if mode == Mode::Verify {
        let raw = env.encoded_2718();
        assert_eq!(raw, ctx.tx1559_raw, "tx1559 encode fixture mismatch");
        return fnv_bytes(FNV_OFFSET, &raw);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let _ = std::hint::black_box(env);
        let raw = std::hint::black_box(env.encoded_2718());
        consume_bytes(&mut sink, &raw);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_tx1559_hash(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    let env = ctx.tx1559_env.as_ref().unwrap();
    if mode == Mode::Verify {
        let raw = env.encoded_2718();
        let h = keccak256(&raw);
        assert_eq!(h, ctx.tx1559_expected_hash, "tx1559 hash fixture mismatch");
        return fnv_hash(FNV_OFFSET, h);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let _ = std::hint::black_box(env);
        let raw = std::hint::black_box(env.encoded_2718());
        let h = keccak256(&raw);
        consume_hash(&mut sink, h);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_tx1559_decode(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let env = TxEnvelope::decode_2718_exact(&ctx.tx1559_raw).expect("tx1559 decode");
        let raw = env.encoded_2718();
        assert_eq!(raw, ctx.tx1559_raw, "tx1559 roundtrip mismatch");
        return fnv_bytes(FNV_OFFSET, &raw);
    }
    let mut sink = 0u64;
    let len = ctx.tx1559_raw.len();
    for i in 0..iters {
        ctx.tx1559_raw[len - 1] = i as u8;
        if let Ok(env) = TxEnvelope::decode_2718_exact(std::hint::black_box(&ctx.tx1559_raw)) {
            let raw = env.encoded_2718();
            consume_bytes(&mut sink, &raw);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_tx7702_encode(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    let env = ctx.tx7702_env.as_ref().unwrap();
    if mode == Mode::Verify {
        let raw = env.encoded_2718();
        assert_eq!(raw, ctx.tx7702_raw, "tx7702 encode fixture mismatch");
        return fnv_bytes(FNV_OFFSET, &raw);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let _ = std::hint::black_box(env);
        let raw = std::hint::black_box(env.encoded_2718());
        consume_bytes(&mut sink, &raw);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

fn eip712_row(ctx: &mut Ctx, permit: bool, mode: Mode, iters: usize) -> u64 {
    let td = if permit { ctx.permit_td.as_ref().unwrap() } else { ctx.mail_td.as_ref().unwrap() };
    let want = if permit { ctx.permit_expected_hash } else { ctx.mail_expected_hash };
    if mode == Mode::Verify {
        let h = td.eip712_signing_hash().expect("eip712 hash");
        assert_eq!(h, want, "eip712 hash fixture mismatch");
        return fnv_hash(FNV_OFFSET, h);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        let h = td.eip712_signing_hash().expect("eip712 hash");
        consume_hash(&mut sink, h);
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_eip712_permit_hash(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    eip712_row(ctx, true, mode, iters)
}

pub fn row_eip712_mail_hash(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    eip712_row(ctx, false, mode, iters)
}

fn signature_bytes(sig: &Signature) -> [u8; 65] {
    let mut out = [0u8; 65];
    out[..32].copy_from_slice(&sig.r().to_be_bytes::<32>());
    out[32..64].copy_from_slice(&sig.s().to_be_bytes::<32>());
    out[64] = sig.v() as u8;
    out
}

pub fn row_secp_sign(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    if mode == Mode::Verify {
        let sig = sign_message(ctx.secp_priv, ctx.secp_payload).expect("secp sign");
        let bytes = signature_bytes(&sig);
        assert_eq!(bytes, ctx.secp_expected_sig, "secp signature fixture mismatch");
        return fnv_bytes(FNV_OFFSET, &bytes);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        if let Ok(sig) = sign_message(
            std::hint::black_box(ctx.secp_priv),
            std::hint::black_box(ctx.secp_payload),
        ) {
            let r = sig.r().to_be_bytes::<32>();
            let s = sig.s().to_be_bytes::<32>();
            sink ^= (sig.v() as u64) | ((r[31] as u64) << 8) | ((s[31] as u64) << 16);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

pub fn row_secp_recover(ctx: &mut Ctx, mode: Mode, iters: usize) -> u64 {
    let r = U256::from_be_slice(&ctx.secp_expected_sig[..32]);
    let s = U256::from_be_slice(&ctx.secp_expected_sig[32..64]);
    let sig = Signature::new(r, s, ctx.secp_expected_sig[64] != 0);
    if mode == Mode::Verify {
        let addr = recover_signer(&sig, ctx.secp_payload).expect("secp recover");
        assert_eq!(addr, ctx.secp_expected_addr, "secp recover fixture mismatch");
        return fnv_addr(FNV_OFFSET, addr);
    }
    let mut sink = 0u64;
    for i in 0..iters {
        if let Ok(addr) = recover_signer(
            std::hint::black_box(&sig),
            std::hint::black_box(ctx.secp_payload),
        ) {
            sink ^= (addr.0[0] as u64) | ((addr.0[19] as u64) << 8);
        }
        sink = sink.wrapping_mul(FNV_PRIME) ^ (i as u64);
    }
    sink
}

