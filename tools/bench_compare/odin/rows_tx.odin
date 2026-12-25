package bench_compare

import eip712 "onaz:chain/evm/eip712"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"

@(private)
set_tx1559_nonce :: proc(stx: ^tx.Signed_Tx, nonce: u64) {
	#partial switch &v in stx.tx {
	case tx.Eip1559_Tx:
		v.nonce = nonce
	case:
	}
}

row_tx1559_encode :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		raw, err := tx.signed_tx_encode(ctx.tx1559, context.allocator)
		assert(err == .None, "tx1559 encode failed")
		assert(len(raw) == len(ctx.tx1559_raw))
		for j in 0 ..< len(raw) {
			assert(raw[j] == ctx.tx1559_raw[j], "tx1559 encode fixture mismatch")
		}
		h := fnv_bytes(FNV_OFFSET, raw)
		delete(raw, context.allocator)
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		set_tx1559_nonce(&ctx.tx1559, u64(i))
		raw, err := tx.signed_tx_encode(ctx.tx1559, context.allocator)
		if err == .None {
			consume_bytes(&sink, raw)
			delete(raw, context.allocator)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_tx1559_hash :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h, err := tx.signed_tx_hash(ctx.tx1559, context.allocator)
		assert(err == .None, "tx1559 hash failed")
		assert(h == ctx.tx1559_expected_hash, "tx1559 hash fixture mismatch")
		return fnv_hash(FNV_OFFSET, h)
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		set_tx1559_nonce(&ctx.tx1559, u64(i))
		h, err := tx.signed_tx_hash(ctx.tx1559, context.allocator)
		if err == .None {
			consume_hash(&sink, h)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_tx1559_decode :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		decoded, err := tx.signed_tx_decode(ctx.tx1559_raw, context.allocator)
		assert(err == .None, "tx1559 decode failed")
		defer tx.signed_tx_destroy(&decoded, context.allocator)
		raw, rerr := tx.signed_tx_encode(decoded, context.allocator)
		assert(rerr == .None, "tx1559 re-encode failed")
		defer delete(raw, context.allocator)
		assert(len(raw) == len(ctx.tx1559_raw))
		for j in 0 ..< len(raw) {
			assert(raw[j] == ctx.tx1559_raw[j], "tx1559 roundtrip mismatch")
		}
		return fnv_bytes(FNV_OFFSET, raw)
	}
	sink: u64 = 0
	raw_in := ctx.tx1559_raw
	for i in 0 ..< iters {
		raw_in[len(raw_in) - 1] = u8(i)
		decoded, err := tx.signed_tx_decode(raw_in, context.allocator)
		if err == .None {
			raw, rerr := tx.signed_tx_encode(decoded, context.allocator)
			if rerr == .None {
				consume_bytes(&sink, raw)
				delete(raw, context.allocator)
			}
			tx.signed_tx_destroy(&decoded, context.allocator)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_tx7702_encode :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		raw, err := tx.signed_tx_encode(ctx.tx7702, context.allocator)
		assert(err == .None, "tx7702 encode failed")
		assert(len(raw) == len(ctx.tx7702_raw))
		for j in 0 ..< len(raw) {
			assert(raw[j] == ctx.tx7702_raw[j], "tx7702 encode fixture mismatch")
		}
		h := fnv_bytes(FNV_OFFSET, raw)
		delete(raw, context.allocator)
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		#partial switch &v in ctx.tx7702.tx {
		case tx.Eip7702_Tx:
			v.nonce = u64(i)
		case:
		}
		raw, err := tx.signed_tx_encode(ctx.tx7702, context.allocator)
		if err == .None {
			consume_bytes(&sink, raw)
			delete(raw, context.allocator)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

@(private)
row_eip712_hash :: proc(ctx: ^Ctx, permit: bool, mode: Row_Mode, iters: int) -> u64 {
	td := ctx.permit_td if permit else ctx.mail_td
	want := ctx.permit_expected_hash if permit else ctx.mail_expected_hash
	if mode == .Verify {
		h, err := eip712.typed_data_signing_hash(td, context.allocator)
		assert(err == .None, "eip712 hash failed")
		assert(h == want, "eip712 hash fixture mismatch")
		return fnv_hash(FNV_OFFSET, h)
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		h, err := eip712.typed_data_signing_hash(td, context.allocator)
		if err == .None {
			consume_hash(&sink, h)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_eip712_permit_hash :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_eip712_hash(ctx, true, mode, iters)
}

row_eip712_mail_hash :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_eip712_hash(ctx, false, mode, iters)
}

row_secp_sign :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		rs, err := secp256k1.sign_recoverable(&ctx.secp_ctx, ctx.secp_payload, ctx.secp_priv)
		assert(err == .None, "secp sign failed")
		sig: [65]u8
		copy(sig[0:32], rs.r[:])
		copy(sig[32:64], rs.s[:])
		sig[64] = rs.recovery_id
		for j in 0 ..< 65 {
			assert(sig[j] == ctx.secp_expected_sig[j], "secp signature fixture mismatch")
		}
		return fnv_bytes(FNV_OFFSET, sig[:])
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		rs, err := secp256k1.sign_recoverable(&ctx.secp_ctx, ctx.secp_payload, ctx.secp_priv)
		if err == .None {
			sink ~= u64(rs.recovery_id) | (u64(rs.r[31]) << 8) | (u64(rs.s[31]) << 16)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_secp_recover :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	sig := secp256k1.Recoverable_Signature{}
	copy(sig.r[:], ctx.secp_expected_sig[0:32])
	copy(sig.s[:], ctx.secp_expected_sig[32:64])
	sig.recovery_id = ctx.secp_expected_sig[64]
	if mode == .Verify {
		xy, err := secp256k1.recover_xy(&ctx.secp_ctx, ctx.secp_payload, sig)
		assert(err == .None, "secp recover failed")
		addr := types.address_from_uncompressed_pubkey(xy)
		assert(addr == ctx.secp_expected_addr, "secp recover fixture mismatch")
		return fnv_addr(FNV_OFFSET, addr)
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		xy, err := secp256k1.recover_xy(&ctx.secp_ctx, ctx.secp_payload, sig)
		if err == .None {
			addr := types.address_from_uncompressed_pubkey(xy)
			sink ~= u64(addr[0]) | (u64(addr[19]) << 8)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}
