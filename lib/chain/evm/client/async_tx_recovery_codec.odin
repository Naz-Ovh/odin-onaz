package client

import "core:encoding/endian"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// OZAT pending-attempt record codec. Bytes hold only scope, local signed hash
// and identity: never signatures, raw transactions or approval material.

ASYNC_TX_ATTEMPT_MAGIC :: [4]u8{'O', 'Z', 'A', 'T'}
ASYNC_TX_ATTEMPT_VERSION :: u16(1)
ASYNC_TX_ATTEMPT_FIXED_BYTES :: 76
ASYNC_TX_ATTEMPT_MAX_ORIGIN :: 1024
ASYNC_TX_ATTEMPT_MAX_BYTES :: 1100

// Async_Tx_Attempt is the durable key and identity for one pending broadcast.
// Decoded origin aliases the input record until that record is released.
Async_Tx_Attempt :: struct {
	version:  u16,
	hash:     types.Hash,
	chain_id: u64,
	signer:   types.Address,
	nonce:    u64,
	origin:   string,
}

@(private, require_results)
async_tx_recovery_ranges_overlap :: proc(
	a0: uintptr,
	a_len: int,
	b0: uintptr,
	b_len: int,
) -> bool {
	if a_len <= 0 || b_len <= 0 {
		return false
	}
	if a0 <= b0 {
		return b0 - a0 < uintptr(a_len)
	}
	return a0 - b0 < uintptr(b_len)
}

@(private, require_results)
async_tx_attempt_is_valid :: proc(a: Async_Tx_Attempt) -> bool {
	if a.version != ASYNC_TX_ATTEMPT_VERSION || a.chain_id == 0 {
		return false
	}
	if a.signer == (types.Address{}) || a.hash == (types.Hash{}) {
		return false
	}
	return origin_is_valid(a.origin)
}

// async_tx_attempt_encode writes the canonical record into dst. dst must not
// overlap a.origin, and callers keep the encoded bytes stable while referenced.
@(require_results)
async_tx_attempt_encode :: proc(a: Async_Tx_Attempt, dst: []u8) -> ([]u8, Error) {
	if !async_tx_attempt_is_valid(a) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	origin_len := len(a.origin)
	need := ASYNC_TX_ATTEMPT_FIXED_BYTES + origin_len
	if len(dst) < need {
		return nil, Error(Client_Error.Invalid_Params)
	}
	if async_tx_recovery_ranges_overlap(
		uintptr(raw_data(a.origin)), len(a.origin), uintptr(raw_data(dst)), len(dst),
	) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	out := dst[:need]
	out[0] = ASYNC_TX_ATTEMPT_MAGIC[0]
	out[1] = ASYNC_TX_ATTEMPT_MAGIC[1]
	out[2] = ASYNC_TX_ATTEMPT_MAGIC[2]
	out[3] = ASYNC_TX_ATTEMPT_MAGIC[3]
	if !endian.put_u16(out[4:6], .Little, ASYNC_TX_ATTEMPT_VERSION) ||
		!endian.put_u16(out[6:8], .Little, u16(origin_len)) ||
		!endian.put_u64(out[60:68], .Little, a.chain_id) ||
		!endian.put_u64(out[68:76], .Little, a.nonce) {
		return nil, Error(Client_Error.Internal)
	}
	for i in 0 ..< 32 {
		out[8+i] = a.hash[i]
	}
	for i in 0 ..< 20 {
		out[40+i] = a.signer[i]
	}
	copy(out[76:], a.origin)
	return out, nil
}

// async_tx_attempt_decode validates src and borrows src for attempt.origin.
@(require_results)
async_tx_attempt_decode :: proc(src: []u8) -> (Async_Tx_Attempt, Error) {
	if len(src) < ASYNC_TX_ATTEMPT_FIXED_BYTES {
		return {}, Error(rpc.Decode_Error.Invalid_Envelope)
	}
	if src[0] != ASYNC_TX_ATTEMPT_MAGIC[0] || src[1] != ASYNC_TX_ATTEMPT_MAGIC[1] ||
		src[2] != ASYNC_TX_ATTEMPT_MAGIC[2] || src[3] != ASYNC_TX_ATTEMPT_MAGIC[3] {
		return {}, Error(rpc.Decode_Error.Invalid_Envelope)
	}
	version, version_ok := endian.get_u16(src[4:6], .Little)
	if !version_ok || version != ASYNC_TX_ATTEMPT_VERSION {
		return {}, Error(rpc.Decode_Error.Invalid_Envelope)
	}
	origin_len_u16, len_ok := endian.get_u16(src[6:8], .Little)
	origin_len := int(origin_len_u16)
	if !len_ok || origin_len == 0 || origin_len > ASYNC_TX_ATTEMPT_MAX_ORIGIN ||
		len(src) != ASYNC_TX_ATTEMPT_FIXED_BYTES+origin_len {
		return {}, Error(rpc.Decode_Error.Invalid_Envelope)
	}
	chain_id, chain_ok := endian.get_u64(src[60:68], .Little)
	nonce, nonce_ok := endian.get_u64(src[68:76], .Little)
	if !chain_ok || !nonce_ok {
		return {}, Error(rpc.Decode_Error.Invalid_Envelope)
	}
	a := Async_Tx_Attempt{
		version  = version,
		chain_id = chain_id,
		nonce    = nonce,
		origin   = string(src[76:]),
	}
	for i in 0 ..< 32 {
		a.hash[i] = src[8+i]
	}
	for i in 0 ..< 20 {
		a.signer[i] = src[40+i]
	}
	if !async_tx_attempt_is_valid(a) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	return a, nil
}
