package tx

import types "onaz:chain/evm/types"
import rlp "onaz:encoding/rlp"

// unsigned/signed EIP-2718 encoding and hashing. All returned []u8
// slices are owned by the caller and must be released with
// delete(result, allocator) using the same allocator.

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

@(private, require_results)
encode_to_field :: proc(e: ^rlp.Encoder, to: Maybe(types.Address)) -> Error {
	addr, ok := to.?
	if !ok {
		return map_encode_err(rlp.encode_bytes(e, nil))
	}
	a := addr
	return map_encode_err(rlp.encode_bytes(e, a[:]))
}

@(private, require_results)
encode_access_list :: proc(e: ^rlp.Encoder, items: []Access_List_Item) -> Error {
	mark := rlp.list_begin(e)
	if mark < 0 {
		return .Alloc_Failed
	}
	for item in items {
		imark := rlp.list_begin(e)
		if imark < 0 {
			return .Alloc_Failed
		}
		a := item.address
		if err := map_encode_err(rlp.encode_bytes(e, a[:])); err != .None {
			return err
		}
		kmark := rlp.list_begin(e)
		if kmark < 0 {
			return .Alloc_Failed
		}
		for key in item.storage_keys {
			k := key
			if err := map_encode_err(rlp.encode_bytes(e, k[:])); err != .None {
				return err
			}
		}
		if err := map_encode_err(rlp.list_end(e, kmark)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.list_end(e, imark)); err != .None {
			return err
		}
	}
	return map_encode_err(rlp.list_end(e, mark))
}

@(private, require_results)
encode_authorization_list :: proc(e: ^rlp.Encoder, items: []Signed_Authorization) -> Error {
	mark := rlp.list_begin(e)
	if mark < 0 {
		return .Alloc_Failed
	}
	for sa in items {
		imark := rlp.list_begin(e)
		if imark < 0 {
			return .Alloc_Failed
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sa.auth.chain_id.limbs)); err != .None {
			return err
		}
		a := sa.auth.address
		if err := map_encode_err(rlp.encode_bytes(e, a[:])); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u64(e, sa.auth.nonce)); err != .None {
			return err
		}
		if sa.signature.y_parity > 1 {
			return .Invalid_V
		}
		if err := map_encode_err(rlp.encode_u8(e, sa.signature.y_parity)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sa.signature.r.limbs)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sa.signature.s.limbs)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.list_end(e, imark)); err != .None {
			return err
		}
	}
	return map_encode_err(rlp.list_end(e, mark))
}

@(private, require_results)
encode_legacy_unsigned :: proc(t: Legacy_Tx, allocator := context.allocator) -> ([]u8, Error) {
	e: rlp.Encoder
	if err := map_encode_err(rlp.encoder_init(&e, 0, allocator)); err != .None {
		return nil, err
	}
	defer rlp.encoder_destroy(&e)
	mark := rlp.list_begin(&e)
	if mark < 0 {
		return nil, .Alloc_Failed
	}
	if err := map_encode_err(rlp.encode_u64(&e, t.nonce)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(&e, t.gas_price.limbs)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u64(&e, t.gas_limit)); err != .None {
		return nil, err
	}
	if err := encode_to_field(&e, t.to); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(&e, t.value.limbs)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_bytes(&e, t.input)); err != .None {
		return nil, err
	}
	if chain_id, ok := t.chain_id.?; ok {
		if err := map_encode_err(rlp.encode_u64(&e, chain_id)); err != .None {
			return nil, err
		}
		if err := map_encode_err(rlp.encode_u64(&e, 0)); err != .None {
			return nil, err
		}
		if err := map_encode_err(rlp.encode_u64(&e, 0)); err != .None {
			return nil, err
		}
	}
	if err := map_encode_err(rlp.list_end(&e, mark)); err != .None {
		return nil, err
	}
	return finish_encoder(&e, allocator)
}

@(private, require_results)
encode_2930_fields :: proc(e: ^rlp.Encoder, t: Eip2930_Tx, signed: bool, sig: types.Signature) -> Error {
	mark := rlp.list_begin(e)
	if mark < 0 {
		return .Alloc_Failed
	}
	if err := map_encode_err(rlp.encode_u64(e, t.chain_id)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u64(e, t.nonce)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.gas_price.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u64(e, t.gas_limit)); err != .None {
		return err
	}
	if err := encode_to_field(e, t.to); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.value.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_bytes(e, t.input)); err != .None {
		return err
	}
	if err := encode_access_list(e, t.access_list); err != .None {
		return err
	}
	if signed {
		if sig.y_parity > 1 {
			return .Invalid_V
		}
		if err := map_encode_err(rlp.encode_u8(e, sig.y_parity)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sig.r.limbs)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sig.s.limbs)); err != .None {
			return err
		}
	}
	return map_encode_err(rlp.list_end(e, mark))
}

@(private, require_results)
encode_2930 :: proc(t: Eip2930_Tx, signed: bool, sig: types.Signature, allocator := context.allocator) -> ([]u8, Error) {
	e: rlp.Encoder
	if err := map_encode_err(rlp.encoder_init(&e, 0, allocator)); err != .None {
		return nil, err
	}
	defer rlp.encoder_destroy(&e)
	if err := encode_2930_fields(&e, t, signed, sig); err != .None {
		return nil, err
	}
	raw, err := finish_encoder(&e, allocator)
	if err != .None {
		return nil, err
	}
	return prepend_type_byte(raw, .Eip_2930, allocator)
}

@(private, require_results)
encode_1559_fields :: proc(e: ^rlp.Encoder, t: Eip1559_Tx, signed: bool, sig: types.Signature) -> Error {
	mark := rlp.list_begin(e)
	if mark < 0 {
		return .Alloc_Failed
	}
	if err := map_encode_err(rlp.encode_u64(e, t.chain_id)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u64(e, t.nonce)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.max_priority_fee_per_gas.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.max_fee_per_gas.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u64(e, t.gas_limit)); err != .None {
		return err
	}
	if err := encode_to_field(e, t.to); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.value.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_bytes(e, t.input)); err != .None {
		return err
	}
	if err := encode_access_list(e, t.access_list); err != .None {
		return err
	}
	if signed {
		if sig.y_parity > 1 {
			return .Invalid_V
		}
		if err := map_encode_err(rlp.encode_u8(e, sig.y_parity)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sig.r.limbs)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sig.s.limbs)); err != .None {
			return err
		}
	}
	return map_encode_err(rlp.list_end(e, mark))
}

@(private, require_results)
encode_1559 :: proc(t: Eip1559_Tx, signed: bool, sig: types.Signature, allocator := context.allocator) -> ([]u8, Error) {
	e: rlp.Encoder
	if err := map_encode_err(rlp.encoder_init(&e, 0, allocator)); err != .None {
		return nil, err
	}
	defer rlp.encoder_destroy(&e)
	if err := encode_1559_fields(&e, t, signed, sig); err != .None {
		return nil, err
	}
	raw, err := finish_encoder(&e, allocator)
	if err != .None {
		return nil, err
	}
	return prepend_type_byte(raw, .Eip_1559, allocator)
}

@(private, require_results)
encode_7702_fields :: proc(e: ^rlp.Encoder, t: Eip7702_Tx, signed: bool, sig: types.Signature) -> Error {
	mark := rlp.list_begin(e)
	if mark < 0 {
		return .Alloc_Failed
	}
	if err := map_encode_err(rlp.encode_u64(e, t.chain_id)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u64(e, t.nonce)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.max_priority_fee_per_gas.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.max_fee_per_gas.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u64(e, t.gas_limit)); err != .None {
		return err
	}
	a := t.to
	if err := map_encode_err(rlp.encode_bytes(e, a[:])); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(e, t.value.limbs)); err != .None {
		return err
	}
	if err := map_encode_err(rlp.encode_bytes(e, t.input)); err != .None {
		return err
	}
	if err := encode_access_list(e, t.access_list); err != .None {
		return err
	}
	if err := encode_authorization_list(e, t.authorization_list); err != .None {
		return err
	}
	if signed {
		if sig.y_parity > 1 {
			return .Invalid_V
		}
		if err := map_encode_err(rlp.encode_u8(e, sig.y_parity)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sig.r.limbs)); err != .None {
			return err
		}
		if err := map_encode_err(rlp.encode_u256_limbs(e, sig.s.limbs)); err != .None {
			return err
		}
	}
	return map_encode_err(rlp.list_end(e, mark))
}

@(private, require_results)
encode_7702 :: proc(t: Eip7702_Tx, signed: bool, sig: types.Signature, allocator := context.allocator) -> ([]u8, Error) {
	e: rlp.Encoder
	if err := map_encode_err(rlp.encoder_init(&e, 0, allocator)); err != .None {
		return nil, err
	}
	defer rlp.encoder_destroy(&e)
	if err := encode_7702_fields(&e, t, signed, sig); err != .None {
		return nil, err
	}
	raw, err := finish_encoder(&e, allocator)
	if err != .None {
		return nil, err
	}
	return prepend_type_byte(raw, .Eip_7702, allocator)
}

@(private, require_results)
encode_legacy_signed :: proc(t: Legacy_Tx, sig: types.Signature, allocator := context.allocator) -> ([]u8, Error) {
	if sig.y_parity > 1 {
		return nil, .Invalid_V
	}
	v: u64
	if chain_id, ok := t.chain_id.?; ok {
		vv, verr := types.signature_to_eip155_v(sig.y_parity, chain_id)
		if verr == .Overflow {
			return nil, .Invalid_Chain_Id
		}
		if verr != .None {
			return nil, .Invalid_V
		}
		v = vv
	} else {
		v = 27 + u64(sig.y_parity)
	}
	e: rlp.Encoder
	if err := map_encode_err(rlp.encoder_init(&e, 0, allocator)); err != .None {
		return nil, err
	}
	defer rlp.encoder_destroy(&e)
	mark := rlp.list_begin(&e)
	if mark < 0 {
		return nil, .Alloc_Failed
	}
	if err := map_encode_err(rlp.encode_u64(&e, t.nonce)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(&e, t.gas_price.limbs)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u64(&e, t.gas_limit)); err != .None {
		return nil, err
	}
	if err := encode_to_field(&e, t.to); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(&e, t.value.limbs)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_bytes(&e, t.input)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u64(&e, v)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(&e, sig.r.limbs)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.encode_u256_limbs(&e, sig.s.limbs)); err != .None {
		return nil, err
	}
	if err := map_encode_err(rlp.list_end(&e, mark)); err != .None {
		return nil, err
	}
	return finish_encoder(&e, allocator)
}

// tx_encode_unsigned returns the exact signing preimage: rlp([...]) for
// Legacy, type_byte || rlp([...]) for 0x01/0x02/0x04. The result is
// owned by the caller (delete with allocator).
@(require_results)
tx_encode_unsigned :: proc(t: Tx, allocator := context.allocator) -> ([]u8, Error) {
	switch v in t {
	case Legacy_Tx:
		return encode_legacy_unsigned(v, allocator)
	case Eip2930_Tx:
		return encode_2930(v, false, {}, allocator)
	case Eip1559_Tx:
		return encode_1559(v, false, {}, allocator)
	case Eip7702_Tx:
		return encode_7702(v, false, {}, allocator)
	}
	return nil, .Invalid_Rlp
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
// (delete with allocator). y_parity > 1 is .Invalid_V; r/s ranges are
// not validated here (high-S or out-of-range signatures encode as-is
// and are rejected by signed_tx_recover_sender / signed_tx_decode).
@(require_results)
signed_tx_encode :: proc(stx: Signed_Tx, allocator := context.allocator) -> ([]u8, Error) {
	switch v in stx.tx {
	case Legacy_Tx:
		return encode_legacy_signed(v, stx.signature, allocator)
	case Eip2930_Tx:
		return encode_2930(v, true, stx.signature, allocator)
	case Eip1559_Tx:
		return encode_1559(v, true, stx.signature, allocator)
	case Eip7702_Tx:
		return encode_7702(v, true, stx.signature, allocator)
	}
	return nil, .Invalid_Rlp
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