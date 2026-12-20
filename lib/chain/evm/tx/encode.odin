package tx

import types "onaz:chain/evm/types"
import rlp "onaz:encoding/rlp"

// unsigned/signed EIP-2718 encoding and hashing. All returned []u8
// slices are owned by the caller and must be released with
// delete(result, allocator) using the same allocator. The _buf forms
// write into caller storage without allocating and return the written
// prefix; a short buffer returns .Buffer_Too_Small and is untouched.
// Allocating forms make exactly one exact-size allocation after the
// checked length pass.

@(private, require_results)
map_encode_err :: proc(err: rlp.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Alloc_Failed:
		return .Alloc_Failed
	case:
		return .Invalid_Rlp
	}
}

@(private, require_results)
finish_encoder :: proc(e: ^rlp.Encoder, allocator := context.allocator) -> ([]u8, Error) {
	src := rlp.encoder_bytes(e)
	out, oerr := make([]u8, len(src), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, src)
	return out, .None
}

@(private, require_results)
prepend_type_byte :: proc(data: []u8, ty: Tx_Type, allocator := context.allocator) -> ([]u8, Error) {
	// Takes ownership of data in all cases.
	out, oerr := make([]u8, len(data) + 1, allocator)
	if oerr != nil {
		delete(data, allocator)
		return nil, .Alloc_Failed
	}
	out[0] = u8(ty)
	copy(out[1:], data)
	delete(data, allocator)
	return out, .None
}

@(private)
Encode_Layout :: struct {
	total:       int,
	payload_len: int,
	type_byte:   u8,
	legacy_v:    u64,
}

@(private, require_results)
legacy_unsigned_payload_len :: proc(t: Legacy_Tx) -> (out: int, err_: Error) {
	payload := 0
	sum_u64(&payload, t.nonce) or_return
	sum_u256(&payload, t.gas_price) or_return
	sum_u64(&payload, t.gas_limit) or_return
	sum_to_field(&payload, t.to) or_return
	sum_u256(&payload, t.value) or_return
	sum_bytes(&payload, t.input) or_return
	if chain_id, ok := t.chain_id.?; ok {
		sum_u64(&payload, chain_id) or_return
		sum_u64(&payload, 0) or_return
		sum_u64(&payload, 0) or_return
	}
	return payload, .None
}

@(private, require_results)
legacy_signed_payload_len :: proc(t: Legacy_Tx, sig: types.Signature, v: u64) -> (out: int, err_: Error) {
	payload := 0
	sum_u64(&payload, t.nonce) or_return
	sum_u256(&payload, t.gas_price) or_return
	sum_u64(&payload, t.gas_limit) or_return
	sum_to_field(&payload, t.to) or_return
	sum_u256(&payload, t.value) or_return
	sum_bytes(&payload, t.input) or_return
	sum_u64(&payload, v) or_return
	sum_u256(&payload, sig.r) or_return
	sum_u256(&payload, sig.s) or_return
	return payload, .None
}

@(private, require_results)
payload_2930_len :: proc(t: Eip2930_Tx, signed: bool, sig: types.Signature) -> (out: int, err_: Error) {
	payload := 0
	sum_u64(&payload, t.chain_id) or_return
	sum_u64(&payload, t.nonce) or_return
	sum_u256(&payload, t.gas_price) or_return
	sum_u64(&payload, t.gas_limit) or_return
	sum_to_field(&payload, t.to) or_return
	sum_u256(&payload, t.value) or_return
	sum_bytes(&payload, t.input) or_return
	sum_access_list(&payload, t.access_list) or_return
	if signed {
		if sig.y_parity > 1 {
			return 0, .Invalid_V
		}
		sum_u8(&payload, sig.y_parity) or_return
		sum_u256(&payload, sig.r) or_return
		sum_u256(&payload, sig.s) or_return
	}
	return payload, .None
}

@(private, require_results)
payload_1559_len :: proc(t: Eip1559_Tx, signed: bool, sig: types.Signature) -> (out: int, err_: Error) {
	payload := 0
	sum_u64(&payload, t.chain_id) or_return
	sum_u64(&payload, t.nonce) or_return
	sum_u256(&payload, t.max_priority_fee_per_gas) or_return
	sum_u256(&payload, t.max_fee_per_gas) or_return
	sum_u64(&payload, t.gas_limit) or_return
	sum_to_field(&payload, t.to) or_return
	sum_u256(&payload, t.value) or_return
	sum_bytes(&payload, t.input) or_return
	sum_access_list(&payload, t.access_list) or_return
	if signed {
		if sig.y_parity > 1 {
			return 0, .Invalid_V
		}
		sum_u8(&payload, sig.y_parity) or_return
		sum_u256(&payload, sig.r) or_return
		sum_u256(&payload, sig.s) or_return
	}
	return payload, .None
}

@(private, require_results)
payload_7702_len :: proc(t: Eip7702_Tx, signed: bool, sig: types.Signature) -> (out: int, err_: Error) {
	payload := 0
	sum_u64(&payload, t.chain_id) or_return
	sum_u64(&payload, t.nonce) or_return
	sum_u256(&payload, t.max_priority_fee_per_gas) or_return
	sum_u256(&payload, t.max_fee_per_gas) or_return
	sum_u64(&payload, t.gas_limit) or_return
	a := t.to
	sum_bytes(&payload, a[:]) or_return
	sum_u256(&payload, t.value) or_return
	sum_bytes(&payload, t.input) or_return
	sum_access_list(&payload, t.access_list) or_return
	sum_auth_list(&payload, t.authorization_list) or_return
	if signed {
		if sig.y_parity > 1 {
			return 0, .Invalid_V
		}
		sum_u8(&payload, sig.y_parity) or_return
		sum_u256(&payload, sig.r) or_return
		sum_u256(&payload, sig.s) or_return
	}
	return payload, .None
}

@(private, require_results)
typed_layout :: proc(payload_len: int, ty: Tx_Type) -> (out: Encode_Layout, err_: Error) {
	body_len := checked_list_len(payload_len) or_return
	total := add_len(1, body_len) or_return
	return Encode_Layout{
		total = total,
		payload_len = payload_len,
		type_byte = u8(ty),
	}, .None
}

@(private, require_results)
unsigned_tx_layout :: proc(t: Tx) -> (out: Encode_Layout, err_: Error) {
	switch v in t {
	case Legacy_Tx:
		payload := legacy_unsigned_payload_len(v) or_return
		total := checked_list_len(payload) or_return
		return Encode_Layout{total = total, payload_len = payload}, .None
	case Eip2930_Tx:
		payload := payload_2930_len(v, false, {}) or_return
		return typed_layout(payload, .Eip_2930)
	case Eip1559_Tx:
		payload := payload_1559_len(v, false, {}) or_return
		return typed_layout(payload, .Eip_1559)
	case Eip7702_Tx:
		payload := payload_7702_len(v, false, {}) or_return
		return typed_layout(payload, .Eip_7702)
	}
	return {}, .Invalid_Rlp
}

@(private, require_results)
signed_tx_layout :: proc(stx: Signed_Tx) -> (out: Encode_Layout, err_: Error) {
	switch v in stx.tx {
	case Legacy_Tx:
		if stx.signature.y_parity > 1 {
			return {}, .Invalid_V
		}
		legacy_v: u64
		if chain_id, ok := v.chain_id.?; ok {
			vv, verr := types.signature_to_eip155_v(stx.signature.y_parity, chain_id)
			if verr == .Overflow {
				return {}, .Invalid_Chain_Id
			}
			if verr != .None {
				return {}, .Invalid_V
			}
			legacy_v = vv
		} else {
			legacy_v = 27 + u64(stx.signature.y_parity)
		}
		payload := legacy_signed_payload_len(v, stx.signature, legacy_v) or_return
		total := checked_list_len(payload) or_return
		return Encode_Layout{
			total = total,
			payload_len = payload,
			legacy_v = legacy_v,
		}, .None
	case Eip2930_Tx:
		payload := payload_2930_len(v, true, stx.signature) or_return
		return typed_layout(payload, .Eip_2930)
	case Eip1559_Tx:
		payload := payload_1559_len(v, true, stx.signature) or_return
		return typed_layout(payload, .Eip_1559)
	case Eip7702_Tx:
		payload := payload_7702_len(v, true, stx.signature) or_return
		return typed_layout(payload, .Eip_7702)
	}
	return {}, .Invalid_Rlp
}

@(private)
write_to_field :: proc(w: ^RLP_Writer, to: Maybe(types.Address)) {
	addr, ok := to.?
	if !ok {
		rlp_write_bytes(w, nil)
		return
	}
	a := addr
	rlp_write_bytes(w, a[:])
}

@(private)
write_legacy_unsigned_body :: proc(w: ^RLP_Writer, t: Legacy_Tx, payload_len: int) {
	rlp_writer_header(w, true, payload_len)
	rlp_write_u64(w, t.nonce)
	rlp_write_u256(w, t.gas_price)
	rlp_write_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	rlp_write_u256(w, t.value)
	rlp_write_bytes(w, t.input)
	if chain_id, ok := t.chain_id.?; ok {
		rlp_write_u64(w, chain_id)
		rlp_write_u64(w, 0)
		rlp_write_u64(w, 0)
	}
}

@(private)
write_legacy_signed_body :: proc(
	w: ^RLP_Writer,
	t: Legacy_Tx,
	sig: types.Signature,
	payload_len: int,
	v: u64,
) {
	rlp_writer_header(w, true, payload_len)
	rlp_write_u64(w, t.nonce)
	rlp_write_u256(w, t.gas_price)
	rlp_write_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	rlp_write_u256(w, t.value)
	rlp_write_bytes(w, t.input)
	rlp_write_u64(w, v)
	rlp_write_u256(w, sig.r)
	rlp_write_u256(w, sig.s)
}

@(private)
write_2930_body :: proc(
	w: ^RLP_Writer,
	t: Eip2930_Tx,
	payload_len: int,
	signed: bool,
	sig: types.Signature,
) {
	rlp_writer_header(w, true, payload_len)
	rlp_write_u64(w, t.chain_id)
	rlp_write_u64(w, t.nonce)
	rlp_write_u256(w, t.gas_price)
	rlp_write_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	rlp_write_u256(w, t.value)
	rlp_write_bytes(w, t.input)
	write_access_list(w, t.access_list)
	if signed {
		rlp_write_u8(w, sig.y_parity)
		rlp_write_u256(w, sig.r)
		rlp_write_u256(w, sig.s)
	}
}

@(private)
write_1559_body :: proc(
	w: ^RLP_Writer,
	t: Eip1559_Tx,
	payload_len: int,
	signed: bool,
	sig: types.Signature,
) {
	rlp_writer_header(w, true, payload_len)
	rlp_write_u64(w, t.chain_id)
	rlp_write_u64(w, t.nonce)
	rlp_write_u256(w, t.max_priority_fee_per_gas)
	rlp_write_u256(w, t.max_fee_per_gas)
	rlp_write_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	rlp_write_u256(w, t.value)
	rlp_write_bytes(w, t.input)
	write_access_list(w, t.access_list)
	if signed {
		rlp_write_u8(w, sig.y_parity)
		rlp_write_u256(w, sig.r)
		rlp_write_u256(w, sig.s)
	}
}

@(private)
write_7702_body :: proc(
	w: ^RLP_Writer,
	t: Eip7702_Tx,
	payload_len: int,
	signed: bool,
	sig: types.Signature,
) {
	rlp_writer_header(w, true, payload_len)
	rlp_write_u64(w, t.chain_id)
	rlp_write_u64(w, t.nonce)
	rlp_write_u256(w, t.max_priority_fee_per_gas)
	rlp_write_u256(w, t.max_fee_per_gas)
	rlp_write_u64(w, t.gas_limit)
	a := t.to
	rlp_write_bytes(w, a[:])
	rlp_write_u256(w, t.value)
	rlp_write_bytes(w, t.input)
	write_access_list(w, t.access_list)
	write_auth_list(w, t.authorization_list)
	if signed {
		rlp_write_u8(w, sig.y_parity)
		rlp_write_u256(w, sig.r)
		rlp_write_u256(w, sig.s)
	}
}

@(private, require_results)
write_unsigned_tx :: proc(out: []u8, t: Tx, layout: Encode_Layout) -> Error {
	w := rlp_writer_init(out)
	if layout.type_byte != 0 {
		rlp_writer_byte(&w, layout.type_byte)
	}
	switch v in t {
	case Legacy_Tx:
		write_legacy_unsigned_body(&w, v, layout.payload_len)
	case Eip2930_Tx:
		write_2930_body(&w, v, layout.payload_len, false, {})
	case Eip1559_Tx:
		write_1559_body(&w, v, layout.payload_len, false, {})
	case Eip7702_Tx:
		write_7702_body(&w, v, layout.payload_len, false, {})
	}
	if w.failed || w.pos != layout.total {
		return .Invalid_Rlp
	}
	return .None
}

@(private, require_results)
write_signed_tx :: proc(out: []u8, stx: Signed_Tx, layout: Encode_Layout) -> Error {
	w := rlp_writer_init(out)
	if layout.type_byte != 0 {
		rlp_writer_byte(&w, layout.type_byte)
	}
	switch v in stx.tx {
	case Legacy_Tx:
		write_legacy_signed_body(&w, v, stx.signature, layout.payload_len, layout.legacy_v)
	case Eip2930_Tx:
		write_2930_body(&w, v, layout.payload_len, true, stx.signature)
	case Eip1559_Tx:
		write_1559_body(&w, v, layout.payload_len, true, stx.signature)
	case Eip7702_Tx:
		write_7702_body(&w, v, layout.payload_len, true, stx.signature)
	}
	if w.failed || w.pos != layout.total {
		return .Invalid_Rlp
	}
	return .None
}

// tx_encode_unsigned returns the exact signing preimage: rlp([...]) for
// Legacy, type_byte || rlp([...]) for 0x01/0x02/0x04. The result is
// owned by the caller (delete with allocator) and allocated once.
@(require_results)
tx_encode_unsigned :: proc(t: Tx, allocator := context.allocator) -> ([]u8, Error) {
	layout, lerr := unsigned_tx_layout(t)
	if lerr != .None {
		return nil, lerr
	}
	out, oerr := make([]u8, layout.total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if werr := write_unsigned_tx(out, t, layout); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// tx_encode_unsigned_buf writes the exact signing preimage into dst
// without allocating and returns the written prefix. A short destination
// yields .Buffer_Too_Small without touching dst. dst must be disjoint
// from all borrowed transaction inputs, including calldata, access lists
// and authorizations.
@(require_results)
tx_encode_unsigned_buf :: proc(t: Tx, dst: []u8) -> ([]u8, Error) {
	layout, lerr := unsigned_tx_layout(t)
	if lerr != .None {
		return nil, lerr
	}
	if len(dst) < layout.total {
		return nil, .Buffer_Too_Small
	}
	out := dst[:layout.total]
	if werr := write_unsigned_tx(out, t, layout); werr != .None {
		return nil, werr
	}
	return out, .None
}

// tx_signing_hash is keccak256(tx_encode_unsigned(t)).
@(require_results)
tx_signing_hash :: proc(t: Tx, allocator := context.allocator) -> (types.Hash, Error) {
	preimage, err := tx_encode_unsigned(t, allocator)
	if err != .None {
		return {}, err
	}
	defer delete(preimage, allocator)
	return types.keccak256(preimage), .None
}

// signed_tx_encode returns the exact EIP-2718 raw transaction bytes
// ready for eth_sendRawTransaction. The result is owned by the caller
// (delete with allocator) and allocated once. y_parity > 1 is
// .Invalid_V; r/s ranges are not validated here (high-S or out-of-range
// signatures encode as-is and are rejected by signed_tx_recover_sender
// / signed_tx_decode).
@(require_results)
signed_tx_encode :: proc(stx: Signed_Tx, allocator := context.allocator) -> ([]u8, Error) {
	layout, lerr := signed_tx_layout(stx)
	if lerr != .None {
		return nil, lerr
	}
	out, oerr := make([]u8, layout.total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if werr := write_signed_tx(out, stx, layout); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// signed_tx_encode_buf writes the exact EIP-2718 raw transaction bytes
// into dst without allocating and returns the written prefix. A short
// destination yields .Buffer_Too_Small without touching dst. dst must be
// disjoint from all borrowed transaction inputs, including calldata,
// access lists and authorizations.
@(require_results)
signed_tx_encode_buf :: proc(stx: Signed_Tx, dst: []u8) -> ([]u8, Error) {
	layout, lerr := signed_tx_layout(stx)
	if lerr != .None {
		return nil, lerr
	}
	if len(dst) < layout.total {
		return nil, .Buffer_Too_Small
	}
	out := dst[:layout.total]
	if werr := write_signed_tx(out, stx, layout); werr != .None {
		return nil, werr
	}
	return out, .None
}

// signed_tx_hash is the canonical transaction hash:
// keccak256(signed_tx_encode(stx)).
@(require_results)
signed_tx_hash :: proc(stx: Signed_Tx, allocator := context.allocator) -> (types.Hash, Error) {
	raw, err := signed_tx_encode(stx, allocator)
	if err != .None {
		return {}, err
	}
	defer delete(raw, allocator)
	return types.keccak256(raw), .None
}
