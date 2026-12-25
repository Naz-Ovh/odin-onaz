package evm_frame_tx

import "core:crypto/shake"
import keccak256 "onaz:crypto/keccak256"
import types "onaz:chain/evm/types"

// Hashing for EIP-8141. The signature hash is SHAKE256 of the type byte and
// the elided RLP payload, streamed directly into the XOF with no copy of any
// proof. The payload hash is keccak256 of the full typed payload.

@(private)
Emit :: struct {
	buf:    []u8,
	pos:    int,
	shake:  ^shake.Context,
	keccak: ^keccak256.Context,
}

@(private)
emit_bytes :: proc(e: ^Emit, data: []u8) {
	if len(data) == 0 {
		return
	}
	if e.shake != nil {
		shake.write(e.shake, data)
		return
	}
	if e.keccak != nil {
		keccak256.update(e.keccak, data)
		return
	}
	copy(e.buf[e.pos:], data)
	e.pos += len(data)
}

@(private)
emit_header :: proc(e: ^Emit, is_list: bool, payload_len: int) {
	tmp: [9]u8 = ---
	base: u8 = 0xc0 if is_list else 0x80
	n := 0
	if payload_len < 56 {
		tmp[0] = base + u8(payload_len)
		n = 1
	} else {
		v := u64(payload_len)
		ll := 1
		for v > 0xff {
			v >>= 8
			ll += 1
		}
		tmp[0] = base + 0x37 + u8(ll)
		for i in 0 ..< ll {
			tmp[1 + i] = u8(u64(payload_len) >> uint((ll - 1 - i) * 8))
		}
		n = 1 + ll
	}
	emit_bytes(e, tmp[:n])
}

@(private)
emit_u8 :: proc(e: ^Emit, v: u8) {
	tmp: [2]u8 = ---
	w := Writer{buf = tmp[:]}
	w_u8(&w, v)
	emit_bytes(e, tmp[:w.pos])
}

@(private)
emit_u64 :: proc(e: ^Emit, v: u64) {
	tmp: [9]u8 = ---
	w := Writer{buf = tmp[:]}
	w_u64(&w, v)
	emit_bytes(e, tmp[:w.pos])
}

@(private)
emit_u256 :: proc(e: ^Emit, v: types.U256) {
	tmp: [33]u8 = ---
	w := Writer{buf = tmp[:]}
	w_u256(&w, v)
	emit_bytes(e, tmp[:w.pos])
}

@(private)
emit_rlp_bytes :: proc(e: ^Emit, data: []u8) {
	if len(data) == 1 && data[0] < 0x80 {
		emit_bytes(e, data)
		return
	}
	emit_header(e, false, len(data))
	emit_bytes(e, data)
}

@(private)
emit_tx :: proc(e: ^Emit, tx: ^Frame_Tx, layout: ^Encode_Layout, eliding: bool) -> Error {
	emit_u8(e, FRAME_TX_TYPE)
	emit_header(e, true, layout.payload_len)
	emit_u256(e, tx.chain_id)
	nonce_keys := [1]u8{0xc0}
	emit_bytes(e, nonce_keys[:])
	emit_u64(e, tx.nonce)
	sender := tx.sender
	emit_rlp_bytes(e, sender[:])
	emit_header(e, true, layout.frames_payload_len)
	for i in 0 ..< len(tx.frames) {
		frame := &tx.frames[i]
		plan, perr := plan_frame(frame, eliding)
		if perr != .None {
			return perr
		}
		emit_header(e, true, plan.payload_len)
		emit_u8(e, u8(frame.mode))
		emit_u8(e, plan.flags_raw)
		if addr, ok := frame.target.?; ok {
			a := addr
			emit_rlp_bytes(e, a[:])
		} else {
			zero := [1]u8{0x80}
			emit_bytes(e, zero[:])
		}
		limits_payload := u64_enc_len(frame.limits.execution) + u64_enc_len(frame.limits.state)
		emit_header(e, true, limits_payload)
		emit_u64(e, frame.limits.execution)
		emit_u64(e, frame.limits.state)
		emit_u256(e, frame.value)
		if plan.elided {
			emit_header(e, false, plan.data_len)
			emit_bytes(e, frame.data[:plan.claim_len])
			plen := u32(plan.proof_len)
			tail := [4]u8{u8(plen >> 24), u8(plen >> 16), u8(plen >> 8), u8(plen)}
			emit_bytes(e, tail[:])
		} else {
			emit_rlp_bytes(e, frame.data)
		}
	}
	emit_header(e, true, layout.fees_payload_len)
	emit_u256(e, tx.max_fee)
	emit_u256(e, tx.max_priority_fee_per_gas)
	emit_header(e, true, layout.blobs_payload_len)
	for h in tx.blob_versioned_hashes {
		hash := h
		emit_rlp_bytes(e, hash[:])
	}
	return .None
}

@(private, require_results)
hash_elided_into :: proc(tx: ^Frame_Tx, out: []u8) -> Error {
	layout, lerr := layout_tx(tx, true)
	if lerr != .None {
		return lerr
	}
	ctx: shake.Context
	shake.init_256(&ctx)
	defer shake.reset(&ctx)
	e := Emit{shake = &ctx}
	if werr := emit_tx(&e, tx, &layout, true); werr != .None {
		return werr
	}
	shake.read(&ctx, out)
	return .None
}

// sig_hashes returns the 32-byte canonical signature hash and the 40-byte
// wide signature hash.
@(require_results)
sig_hashes :: proc(tx: ^Frame_Tx) -> (Sig_Hashes, Error) {
	res: Sig_Hashes
	if err := hash_elided_into(tx, res.wide_sig_hash[:]); err != .None {
		return res, err
	}
	copy(res.sig_hash[:], res.wide_sig_hash[:SIG_HASH_LEN])
	return res, .None
}

// tx_hash returns the identifying transaction hash: the first 32 bytes of
// SHAKE256 over the elided transaction.
@(require_results)
tx_hash :: proc(tx: ^Frame_Tx) -> (types.Hash, Error) {
	h: types.Hash
	if err := hash_elided_into(tx, h[:]); err != .None {
		return {}, err
	}
	return h, .None
}

// payload_hash returns keccak256 of the full typed payload, proofs included.
@(require_results)
payload_hash :: proc(tx: ^Frame_Tx) -> (types.Hash, Error) {
	layout, lerr := layout_tx(tx, false)
	if lerr != .None {
		return {}, lerr
	}
	ctx: keccak256.Context
	e := Emit{keccak = &ctx}
	if werr := emit_tx(&e, tx, &layout, false); werr != .None {
		return {}, werr
	}
	digest: keccak256.Digest
	keccak256.final(&ctx, &digest)
	return types.Hash(digest), .None
}

// elided_preimage_buf writes type_byte || rlp(elided_tx) into dst.
@(private, require_results)
elided_preimage_buf :: proc(tx: ^Frame_Tx, dst: []u8) -> ([]u8, Error) {
	layout, lerr := layout_tx(tx, true)
	if lerr != .None {
		return nil, lerr
	}
	if len(dst) < layout.total {
		return nil, .Buffer_Too_Small
	}
	out := dst[:layout.total]
	e := Emit{buf = out}
	if werr := emit_tx(&e, tx, &layout, true); werr != .None {
		return nil, werr
	}
	if e.pos != layout.total {
		return nil, .Invalid_Rlp
	}
	return out, .None
}
