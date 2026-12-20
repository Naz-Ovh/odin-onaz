package tx

import types "onaz:chain/evm/types"
import rlp "onaz:encoding/rlp"

// Shared test helpers and independent RLP reference encoders for the
// transaction encoding tests.

@(private="package")
enc_addr :: proc(b: u8) -> types.Address {
	addr: types.Address
	for i in 0 ..< 20 {
		addr[i] = b + u8(i)
	}
	return addr
}

@(private="package")
enc_hash :: proc(b: u8) -> types.Hash {
	h: types.Hash
	for i in 0 ..< 32 {
		h[i] = b + u8(i)
	}
	return h
}

@(private="package")
enc_bytes_eq :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private="package")
enc_all_sentinel :: proc(buf: []u8, sentinel: u8) -> bool {
	for b in buf {
		if b != sentinel {
			return false
		}
	}
	return true
}

@(private="package")
enc_ref_copy :: proc(e: ^rlp.Encoder) -> []u8 {
	src := rlp.encoder_bytes(e)
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

@(private="package")
enc_ref_prepend :: proc(body: []u8, ty: u8) -> []u8 {
	out := make([]u8, len(body) + 1)
	out[0] = ty
	copy(out[1:], body)
	delete(body)
	return out
}

@(private="package")
enc_ref_assert_rlp :: proc(err: rlp.Error) {
	if err != .None {
		panic("encode_ref_test: reference RLP encoding failed")
	}
}

@(private="package")
enc_ref_to :: proc(e: ^rlp.Encoder, to: Maybe(types.Address)) {
	addr, ok := to.?
	if !ok {
		enc_ref_assert_rlp(rlp.encode_bytes(e, nil))
		return
	}
	a := addr
	enc_ref_assert_rlp(rlp.encode_bytes(e, a[:]))
}

@(private="package")
enc_ref_access_list :: proc(e: ^rlp.Encoder, items: []Access_List_Item) {
	outer := rlp.list_begin(e)
	for item in items {
		item_mark := rlp.list_begin(e)
		a := item.address
		enc_ref_assert_rlp(rlp.encode_bytes(e, a[:]))
		keys_mark := rlp.list_begin(e)
		for key in item.storage_keys {
			k := key
			enc_ref_assert_rlp(rlp.encode_bytes(e, k[:]))
		}
		enc_ref_assert_rlp(rlp.list_end(e, keys_mark))
		enc_ref_assert_rlp(rlp.list_end(e, item_mark))
	}
	enc_ref_assert_rlp(rlp.list_end(e, outer))
}

@(private="package")
enc_ref_auth_list :: proc(e: ^rlp.Encoder, items: []Signed_Authorization) {
	outer := rlp.list_begin(e)
	for sa in items {
		item_mark := rlp.list_begin(e)
		enc_ref_assert_rlp(rlp.encode_u256_limbs(e, sa.auth.chain_id.limbs))
		a := sa.auth.address
		enc_ref_assert_rlp(rlp.encode_bytes(e, a[:]))
		enc_ref_assert_rlp(rlp.encode_u64(e, sa.auth.nonce))
		enc_ref_assert_rlp(rlp.encode_u8(e, sa.signature.y_parity))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(e, sa.signature.r.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(e, sa.signature.s.limbs))
		enc_ref_assert_rlp(rlp.list_end(e, item_mark))
	}
	enc_ref_assert_rlp(rlp.list_end(e, outer))
}

@(private="package")
enc_ref_unsigned :: proc(t: Tx) -> []u8 {
	e: rlp.Encoder
	enc_ref_assert_rlp(rlp.encoder_init(&e))
	defer rlp.encoder_destroy(&e)
	ty: u8 = 0
	mark := rlp.list_begin(&e)
	switch v in t {
	case Legacy_Tx:
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.gas_price.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		enc_ref_to(&e, v.to)
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		if chain_id, ok := v.chain_id.?; ok {
			enc_ref_assert_rlp(rlp.encode_u64(&e, chain_id))
			enc_ref_assert_rlp(rlp.encode_u64(&e, 0))
			enc_ref_assert_rlp(rlp.encode_u64(&e, 0))
		}
	case Eip2930_Tx:
		ty = u8(Tx_Type.Eip_2930)
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.chain_id))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.gas_price.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		enc_ref_to(&e, v.to)
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		enc_ref_access_list(&e, v.access_list)
	case Eip1559_Tx:
		ty = u8(Tx_Type.Eip_1559)
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.chain_id))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_priority_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		enc_ref_to(&e, v.to)
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		enc_ref_access_list(&e, v.access_list)
	case Eip7702_Tx:
		ty = u8(Tx_Type.Eip_7702)
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.chain_id))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_priority_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		a := v.to
		enc_ref_assert_rlp(rlp.encode_bytes(&e, a[:]))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		enc_ref_access_list(&e, v.access_list)
		enc_ref_auth_list(&e, v.authorization_list)
	}
	enc_ref_assert_rlp(rlp.list_end(&e, mark))
	body := enc_ref_copy(&e)
	if ty == 0 {
		return body
	}
	return enc_ref_prepend(body, ty)
}

@(private="package")
enc_ref_signed :: proc(stx: Signed_Tx) -> []u8 {
	e: rlp.Encoder
	enc_ref_assert_rlp(rlp.encoder_init(&e))
	defer rlp.encoder_destroy(&e)
	ty: u8 = 0
	mark := rlp.list_begin(&e)
	switch v in stx.tx {
	case Legacy_Tx:
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.gas_price.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		enc_ref_to(&e, v.to)
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		v_u64: u64
		if chain_id, ok := v.chain_id.?; ok {
			vv, verr := types.signature_to_eip155_v(stx.signature.y_parity, chain_id)
			if verr == .None {
				v_u64 = vv
			}
		} else {
			v_u64 = 27 + u64(stx.signature.y_parity)
		}
		enc_ref_assert_rlp(rlp.encode_u64(&e, v_u64))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.r.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.s.limbs))
	case Eip2930_Tx:
		ty = u8(Tx_Type.Eip_2930)
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.chain_id))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.gas_price.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		enc_ref_to(&e, v.to)
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		enc_ref_access_list(&e, v.access_list)
		enc_ref_assert_rlp(rlp.encode_u8(&e, stx.signature.y_parity))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.r.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.s.limbs))
	case Eip1559_Tx:
		ty = u8(Tx_Type.Eip_1559)
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.chain_id))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_priority_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		enc_ref_to(&e, v.to)
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		enc_ref_access_list(&e, v.access_list)
		enc_ref_assert_rlp(rlp.encode_u8(&e, stx.signature.y_parity))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.r.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.s.limbs))
	case Eip7702_Tx:
		ty = u8(Tx_Type.Eip_7702)
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.chain_id))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.nonce))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_priority_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.max_fee_per_gas.limbs))
		enc_ref_assert_rlp(rlp.encode_u64(&e, v.gas_limit))
		a := v.to
		enc_ref_assert_rlp(rlp.encode_bytes(&e, a[:]))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, v.value.limbs))
		enc_ref_assert_rlp(rlp.encode_bytes(&e, v.input))
		enc_ref_access_list(&e, v.access_list)
		enc_ref_auth_list(&e, v.authorization_list)
		enc_ref_assert_rlp(rlp.encode_u8(&e, stx.signature.y_parity))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.r.limbs))
		enc_ref_assert_rlp(rlp.encode_u256_limbs(&e, stx.signature.s.limbs))
	}
	enc_ref_assert_rlp(rlp.list_end(&e, mark))
	body := enc_ref_copy(&e)
	if ty == 0 {
		return body
	}
	return enc_ref_prepend(body, ty)
}
