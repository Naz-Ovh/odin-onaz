package tx

import types "onaz:chain/evm/types"

// Unsigned and signed EIP-2718 encoding. All returned []u8
// slices are owned by the caller and must be released with
// delete(result, allocator) using the same allocator. The _buf forms
// write into caller storage without allocating and return the written
// prefix; a short buffer returns .Buffer_Too_Small and is untouched.
// Allocating forms make exactly one exact-size allocation after the
// checked length pass.

// Encode_Layout is the result of the checked length pass: the exact output size
// and the integer widths the write pass needs.
@(private)
Encode_Layout :: struct {
	total:       int,
	payload_len: int,
	type_byte:   u8,
	legacy_v:    u64,
	n_gas_price: u8,
	n_priority:  u8,
	n_max_fee:   u8,
	n_value:     u8,
	n_r:         u8,
	n_s:         u8,
}

@(private, require_results)
to_enc_len :: #force_inline proc(to: Maybe(types.Address)) -> int {
	_, ok := to.?
	return 21 if ok else 1
}

@(private, require_results)
layout_legacy_unsigned :: proc(t: ^Legacy_Tx, l: ^Encode_Layout) -> Error {
	l^ = Encode_Layout{}
	ng := u256_byte_len(t.gas_price)
	nv := u256_byte_len(t.value)
	l.n_gas_price = u8(ng)
	l.n_value = u8(nv)
	payload := u64_enc_len(t.nonce) +
		int_enc_len(ng, u8(t.gas_price.limbs[0])) +
		u64_enc_len(t.gas_limit) +
		to_enc_len(t.to) +
		int_enc_len(nv, u8(t.value.limbs[0]))
	in_len := checked_bytes_len(t.input) or_return
	len_accum(&payload, in_len) or_return
	if chain_id, ok := t.chain_id.?; ok {
		len_accum(&payload, u64_enc_len(chain_id) + 2) or_return
	}
	total := checked_list_len(payload) or_return
	l.total = total
	l.payload_len = payload
	return .None
}

@(private, require_results)
layout_legacy_signed :: proc(t: ^Legacy_Tx, sig: ^types.Signature, v: u64, l: ^Encode_Layout) -> Error {
	l^ = Encode_Layout{}
	ng := u256_byte_len(t.gas_price)
	nv := u256_byte_len(t.value)
	nr := u256_byte_len(sig.r)
	ns := u256_byte_len(sig.s)
	l.n_gas_price = u8(ng)
	l.n_value = u8(nv)
	l.n_r = u8(nr)
	l.n_s = u8(ns)
	payload := u64_enc_len(t.nonce) +
		int_enc_len(ng, u8(t.gas_price.limbs[0])) +
		u64_enc_len(t.gas_limit) +
		to_enc_len(t.to) +
		int_enc_len(nv, u8(t.value.limbs[0]))
	sig_len := u64_enc_len(v) +
		int_enc_len(nr, u8(sig.r.limbs[0])) +
		int_enc_len(ns, u8(sig.s.limbs[0]))
	in_len := checked_bytes_len(t.input) or_return
	len_accum(&payload, in_len) or_return
	len_accum(&payload, sig_len) or_return
	total := checked_list_len(payload) or_return
	l.total = total
	l.payload_len = payload
	l.legacy_v = v
	return .None
}

@(private, require_results)
layout_2930 :: proc(t: ^Eip2930_Tx, signed: bool, sig: ^types.Signature, l: ^Encode_Layout) -> Error {
	l^ = Encode_Layout{}
	ng := u256_byte_len(t.gas_price)
	nv := u256_byte_len(t.value)
	l.n_gas_price = u8(ng)
	l.n_value = u8(nv)
	payload := u64_enc_len(t.chain_id) +
		u64_enc_len(t.nonce) +
		int_enc_len(ng, u8(t.gas_price.limbs[0])) +
		u64_enc_len(t.gas_limit) +
		to_enc_len(t.to) +
		int_enc_len(nv, u8(t.value.limbs[0]))
	in_len := checked_bytes_len(t.input) or_return
	len_accum(&payload, in_len) or_return
	al_payload := access_list_payload_len(t.access_list) or_return
	al_len := checked_list_len(al_payload) or_return
	len_accum(&payload, al_len) or_return
	if signed {
		if sig.y_parity > 1 {
			return .Invalid_V
		}
		nr := u256_byte_len(sig.r)
		ns := u256_byte_len(sig.s)
		l.n_r = u8(nr)
		l.n_s = u8(ns)
		sig_len := int_enc_len(u64_byte_len(u64(sig.y_parity)), sig.y_parity) +
			int_enc_len(nr, u8(sig.r.limbs[0])) +
			int_enc_len(ns, u8(sig.s.limbs[0]))
		len_accum(&payload, sig_len) or_return
	}
	l.payload_len = payload
	body := checked_list_len(payload) or_return
	total := add_len(1, body) or_return
	l.total = total
	l.type_byte = u8(Tx_Type.Eip_2930)
	return .None
}

@(private, require_results)
layout_1559 :: proc(t: ^Eip1559_Tx, signed: bool, sig: ^types.Signature, l: ^Encode_Layout) -> Error {
	l^ = Encode_Layout{}
	np := u256_byte_len(t.max_priority_fee_per_gas)
	nm := u256_byte_len(t.max_fee_per_gas)
	nv := u256_byte_len(t.value)
	l.n_priority = u8(np)
	l.n_max_fee = u8(nm)
	l.n_value = u8(nv)
	payload := u64_enc_len(t.chain_id) +
		u64_enc_len(t.nonce) +
		int_enc_len(np, u8(t.max_priority_fee_per_gas.limbs[0])) +
		int_enc_len(nm, u8(t.max_fee_per_gas.limbs[0])) +
		u64_enc_len(t.gas_limit) +
		to_enc_len(t.to) +
		int_enc_len(nv, u8(t.value.limbs[0]))
	in_len := checked_bytes_len(t.input) or_return
	len_accum(&payload, in_len) or_return
	al_payload := access_list_payload_len(t.access_list) or_return
	al_len := checked_list_len(al_payload) or_return
	len_accum(&payload, al_len) or_return
	if signed {
		if sig.y_parity > 1 {
			return .Invalid_V
		}
		nr := u256_byte_len(sig.r)
		ns := u256_byte_len(sig.s)
		l.n_r = u8(nr)
		l.n_s = u8(ns)
		sig_len := int_enc_len(u64_byte_len(u64(sig.y_parity)), sig.y_parity) +
			int_enc_len(nr, u8(sig.r.limbs[0])) +
			int_enc_len(ns, u8(sig.s.limbs[0]))
		len_accum(&payload, sig_len) or_return
	}
	l.payload_len = payload
	body := checked_list_len(payload) or_return
	total := add_len(1, body) or_return
	l.total = total
	l.type_byte = u8(Tx_Type.Eip_1559)
	return .None
}

@(private, require_results)
layout_7702 :: proc(t: ^Eip7702_Tx, signed: bool, sig: ^types.Signature, l: ^Encode_Layout) -> Error {
	l^ = Encode_Layout{}
	np := u256_byte_len(t.max_priority_fee_per_gas)
	nm := u256_byte_len(t.max_fee_per_gas)
	nv := u256_byte_len(t.value)
	l.n_priority = u8(np)
	l.n_max_fee = u8(nm)
	l.n_value = u8(nv)
	payload := u64_enc_len(t.chain_id) +
		u64_enc_len(t.nonce) +
		int_enc_len(np, u8(t.max_priority_fee_per_gas.limbs[0])) +
		int_enc_len(nm, u8(t.max_fee_per_gas.limbs[0])) +
		u64_enc_len(t.gas_limit) +
		21 +
		int_enc_len(nv, u8(t.value.limbs[0]))
	in_len := checked_bytes_len(t.input) or_return
	len_accum(&payload, in_len) or_return
	al_payload := access_list_payload_len(t.access_list) or_return
	al_len := checked_list_len(al_payload) or_return
	len_accum(&payload, al_len) or_return
	au_payload := auth_list_payload_len(t.authorization_list) or_return
	au_len := checked_list_len(au_payload) or_return
	len_accum(&payload, au_len) or_return
	if signed {
		if sig.y_parity > 1 {
			return .Invalid_V
		}
		nr := u256_byte_len(sig.r)
		ns := u256_byte_len(sig.s)
		l.n_r = u8(nr)
		l.n_s = u8(ns)
		sig_len := int_enc_len(u64_byte_len(u64(sig.y_parity)), sig.y_parity) +
			int_enc_len(nr, u8(sig.r.limbs[0])) +
			int_enc_len(ns, u8(sig.s.limbs[0]))
		len_accum(&payload, sig_len) or_return
	}
	l.payload_len = payload
	body := checked_list_len(payload) or_return
	total := add_len(1, body) or_return
	l.total = total
	l.type_byte = u8(Tx_Type.Eip_7702)
	return .None
}

@(private, require_results)
unsigned_tx_layout :: proc(t: ^Tx) -> (out: Encode_Layout, err_: Error) {
	switch &v in t^ {
	case Legacy_Tx:
		err_ = layout_legacy_unsigned(&v, &out)
	case Eip2930_Tx:
		err_ = layout_2930(&v, false, nil, &out)
	case Eip1559_Tx:
		err_ = layout_1559(&v, false, nil, &out)
	case Eip7702_Tx:
		err_ = layout_7702(&v, false, nil, &out)
	}
	return
}

@(private, require_results)
signed_tx_layout :: proc(stx: ^Signed_Tx) -> (out: Encode_Layout, err_: Error) {
	switch &v in stx.tx {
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
		err_ = layout_legacy_signed(&v, &stx.signature, legacy_v, &out)
	case Eip2930_Tx:
		err_ = layout_2930(&v, true, &stx.signature, &out)
	case Eip1559_Tx:
		err_ = layout_1559(&v, true, &stx.signature, &out)
	case Eip7702_Tx:
		err_ = layout_7702(&v, true, &stx.signature, &out)
	}
	return
}

@(private)
write_to_field :: proc(w: ^Tx_Writer, to: Maybe(types.Address)) {
	addr, ok := to.?
	if !ok {
		w_rlp_bytes(w, nil)
		return
	}
	a := addr
	w_rlp_bytes(w, a[:])
}

@(private)
write_legacy_unsigned_body :: proc(w: ^Tx_Writer, t: ^Legacy_Tx, layout: ^Encode_Layout) {
	w_header(w, true, layout.payload_len)
	w_u64(w, t.nonce)
	w_u256_n(w, t.gas_price, int(layout.n_gas_price))
	w_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	w_u256_n(w, t.value, int(layout.n_value))
	w_rlp_bytes(w, t.input)
	if chain_id, ok := t.chain_id.?; ok {
		w_u64(w, chain_id)
		w_u64(w, 0)
		w_u64(w, 0)
	}
}

@(private)
write_legacy_signed_body :: proc(w: ^Tx_Writer, t: ^Legacy_Tx, sig: ^types.Signature, layout: ^Encode_Layout) {
	w_header(w, true, layout.payload_len)
	w_u64(w, t.nonce)
	w_u256_n(w, t.gas_price, int(layout.n_gas_price))
	w_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	w_u256_n(w, t.value, int(layout.n_value))
	w_rlp_bytes(w, t.input)
	w_u64(w, layout.legacy_v)
	w_u256_n(w, sig.r, int(layout.n_r))
	w_u256_n(w, sig.s, int(layout.n_s))
}

@(private)
write_2930_body :: proc(w: ^Tx_Writer, t: ^Eip2930_Tx, layout: ^Encode_Layout, signed: bool, sig: ^types.Signature) {
	w_header(w, true, layout.payload_len)
	w_u64(w, t.chain_id)
	w_u64(w, t.nonce)
	w_u256_n(w, t.gas_price, int(layout.n_gas_price))
	w_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	w_u256_n(w, t.value, int(layout.n_value))
	w_rlp_bytes(w, t.input)
	w_access_list(w, t.access_list)
	if signed {
		w_u8(w, sig.y_parity)
		w_u256_n(w, sig.r, int(layout.n_r))
		w_u256_n(w, sig.s, int(layout.n_s))
	}
}

@(private)
write_1559_body :: proc(w: ^Tx_Writer, t: ^Eip1559_Tx, layout: ^Encode_Layout, signed: bool, sig: ^types.Signature) {
	w_header(w, true, layout.payload_len)
	w_u64(w, t.chain_id)
	w_u64(w, t.nonce)
	w_u256_n(w, t.max_priority_fee_per_gas, int(layout.n_priority))
	w_u256_n(w, t.max_fee_per_gas, int(layout.n_max_fee))
	w_u64(w, t.gas_limit)
	write_to_field(w, t.to)
	w_u256_n(w, t.value, int(layout.n_value))
	w_rlp_bytes(w, t.input)
	w_access_list(w, t.access_list)
	if signed {
		w_u8(w, sig.y_parity)
		w_u256_n(w, sig.r, int(layout.n_r))
		w_u256_n(w, sig.s, int(layout.n_s))
	}
}

@(private)
write_7702_body :: proc(w: ^Tx_Writer, t: ^Eip7702_Tx, layout: ^Encode_Layout, signed: bool, sig: ^types.Signature) {
	w_header(w, true, layout.payload_len)
	w_u64(w, t.chain_id)
	w_u64(w, t.nonce)
	w_u256_n(w, t.max_priority_fee_per_gas, int(layout.n_priority))
	w_u256_n(w, t.max_fee_per_gas, int(layout.n_max_fee))
	w_u64(w, t.gas_limit)
	a := t.to
	w_rlp_bytes(w, a[:])
	w_u256_n(w, t.value, int(layout.n_value))
	w_rlp_bytes(w, t.input)
	w_access_list(w, t.access_list)
	w_auth_list(w, t.authorization_list)
	if signed {
		w_u8(w, sig.y_parity)
		w_u256_n(w, sig.r, int(layout.n_r))
		w_u256_n(w, sig.s, int(layout.n_s))
	}
}

@(private, require_results)
write_unsigned_tx :: proc(out: []u8, t: ^Tx, layout: ^Encode_Layout) -> Error {
	w := Tx_Writer{buf = out}
	if layout.type_byte != 0 {
		w_byte(&w, layout.type_byte)
	}
	switch &v in t^ {
	case Legacy_Tx:
		write_legacy_unsigned_body(&w, &v, layout)
	case Eip2930_Tx:
		write_2930_body(&w, &v, layout, false, nil)
	case Eip1559_Tx:
		write_1559_body(&w, &v, layout, false, nil)
	case Eip7702_Tx:
		write_7702_body(&w, &v, layout, false, nil)
	}
	if w.pos != layout.total {
		return .Invalid_Rlp
	}
	return .None
}

@(private, require_results)
write_signed_tx :: proc(out: []u8, stx: ^Signed_Tx, layout: ^Encode_Layout) -> Error {
	w := Tx_Writer{buf = out}
	if layout.type_byte != 0 {
		w_byte(&w, layout.type_byte)
	}
	switch &v in stx.tx {
	case Legacy_Tx:
		write_legacy_signed_body(&w, &v, &stx.signature, layout)
	case Eip2930_Tx:
		write_2930_body(&w, &v, layout, true, &stx.signature)
	case Eip1559_Tx:
		write_1559_body(&w, &v, layout, true, &stx.signature)
	case Eip7702_Tx:
		write_7702_body(&w, &v, layout, true, &stx.signature)
	}
	if w.pos != layout.total {
		return .Invalid_Rlp
	}
	return .None
}

// tx_encode_unsigned returns the exact signing preimage: rlp([...]) for
// Legacy, type_byte || rlp([...]) for 0x01/0x02/0x04. The result is
// owned by the caller (delete with allocator) and allocated once.
@(require_results)
tx_encode_unsigned :: proc(t: Tx, allocator := context.allocator) -> ([]u8, Error) {
	tt := t
	layout, lerr := unsigned_tx_layout(&tt)
	if lerr != .None {
		return nil, lerr
	}
	out, oerr := make([]u8, layout.total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if werr := write_unsigned_tx(out, &tt, &layout); werr != .None {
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
	tt := t
	layout, lerr := unsigned_tx_layout(&tt)
	if lerr != .None {
		return nil, lerr
	}
	if len(dst) < layout.total {
		return nil, .Buffer_Too_Small
	}
	out := dst[:layout.total]
	if werr := write_unsigned_tx(out, &tt, &layout); werr != .None {
		return nil, werr
	}
	return out, .None
}

// signed_tx_encode returns the exact EIP-2718 raw transaction bytes
// ready for eth_sendRawTransaction. The result is owned by the caller
// (delete with allocator) and allocated once. y_parity > 1 is
// .Invalid_V; r/s ranges are not validated here (high-S or out-of-range
// signatures encode as-is and are rejected by signed_tx_recover_sender
// / signed_tx_decode).
@(require_results)
signed_tx_encode :: proc(stx: Signed_Tx, allocator := context.allocator) -> ([]u8, Error) {
	ss := stx
	layout, lerr := signed_tx_layout(&ss)
	if lerr != .None {
		return nil, lerr
	}
	out, oerr := make([]u8, layout.total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if werr := write_signed_tx(out, &ss, &layout); werr != .None {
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
	ss := stx
	layout, lerr := signed_tx_layout(&ss)
	if lerr != .None {
		return nil, lerr
	}
	if len(dst) < layout.total {
		return nil, .Buffer_Too_Small
	}
	out := dst[:layout.total]
	if werr := write_signed_tx(out, &ss, &layout); werr != .None {
		return nil, werr
	}
	return out, .None
}
