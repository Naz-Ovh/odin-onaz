package tx

import types "onaz:chain/evm/types"
import rlp "onaz:encoding/rlp"

// Strict EIP-2718 decoding. signed_tx_decode allocates and owns the
// result (free with signed_tx_destroy); every partial allocation is
// released on error paths.

@(private, require_results)
map_decode_err :: proc(err: rlp.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Trailing_Bytes:
		return .Trailing_Bytes
	case .Alloc_Failed:
		return .Alloc_Failed
	case:
		return .Invalid_Rlp
	}
}

@(private, require_results)
clone_bytes :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	if len(data) == 0 {
		return nil, .None
	}
	out, oerr := make([]u8, len(data), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, data)
	return out, .None
}

@(private, require_results)
decode_u256_field :: proc(d: ^rlp.Decoder) -> (types.U256, Error) {
	limbs, err := rlp.decode_u256_limbs(d)
	if err != .None {
		return {}, map_decode_err(err)
	}
	return types.U256{limbs = limbs}, .None
}

@(private, require_results)
decode_u64_field :: proc(d: ^rlp.Decoder) -> (u64, Error) {
	v, err := rlp.decode_u64(d)
	if err != .None {
		return 0, map_decode_err(err)
	}
	return v, .None
}

@(private, require_results)
decode_chain_id :: proc(d: ^rlp.Decoder) -> (u64, Error) {
	v, err := decode_u256_field(d)
	if err != .None {
		return 0, err
	}
	out, cerr := types.u256_to_u64(v)
	if cerr != .None {
		return 0, .Invalid_Chain_Id
	}
	return out, .None
}

@(private, require_results)
decode_to_maybe :: proc(d: ^rlp.Decoder) -> (Maybe(types.Address), Error) {
	payload, err := rlp.decode_bytes(d)
	if err != .None {
		return nil, map_decode_err(err)
	}
	if len(payload) == 0 {
		return nil, .None
	}
	if len(payload) != 20 {
		return nil, .Invalid_Address
	}
	addr: types.Address
	copy(addr[:], payload)
	return addr, .None
}

@(private, require_results)
decode_signature_tail :: proc(d: ^rlp.Decoder) -> (types.Signature, Error) {
	parity, perr := rlp.decode_u8(d)
	if perr == .Non_Canonical_Int || perr == .Unexpected_List || perr == .Non_Canonical_Single_Byte {
		return {}, .Invalid_Rlp
	}
	if perr != .None {
		if perr == .Int_Overflow {
			return {}, .Invalid_V
		}
		return {}, map_decode_err(perr)
	}
	if parity > 1 {
		return {}, .Invalid_V
	}
	r, rerr := decode_u256_field(d)
	if rerr != .None {
		return {}, rerr
	}
	s, serr := decode_u256_field(d)
	if serr != .None {
		return {}, serr
	}
	sig := types.Signature{r = r, s = s, y_parity = parity}
	if !types.signature_is_valid(sig) {
		return {}, .Invalid_Signature
	}
	return sig, .None
}

@(private)
destroy_access_items_dyn :: proc(items: [dynamic]Access_List_Item, allocator := context.allocator) {
	for item in items {
		delete(item.storage_keys, allocator)
	}
	delete(items)
}

@(private, require_results)
decode_access_list :: proc(d: ^rlp.Decoder, allocator := context.allocator) -> ([]Access_List_Item, Error) {
	list, lerr := rlp.decode_list(d)
	if lerr != .None {
		return nil, map_decode_err(lerr)
	}
	items: [dynamic]Access_List_Item
	items.allocator = allocator
	for !rlp.decoder_is_empty(&list) {
		item_decoder, ierr := rlp.decode_list(&list)
		if ierr != .None {
			destroy_access_items_dyn(items, allocator)
			return nil, map_decode_err(ierr)
		}
		addr_bytes, aerr := rlp.decode_bytes(&item_decoder)
		if aerr != .None {
			destroy_access_items_dyn(items, allocator)
			return nil, map_decode_err(aerr)
		}
		if len(addr_bytes) != 20 {
			destroy_access_items_dyn(items, allocator)
			return nil, .Invalid_Address
		}
		addr: types.Address
		copy(addr[:], addr_bytes)
		keys_decoder, kerr := rlp.decode_list(&item_decoder)
		if kerr != .None {
			destroy_access_items_dyn(items, allocator)
			return nil, map_decode_err(kerr)
		}
		keys: [dynamic]types.Hash
		keys.allocator = allocator
		key_failed := false
		key_err: Error = .None
		for !rlp.decoder_is_empty(&keys_decoder) {
			kb, kberr := rlp.decode_bytes(&keys_decoder)
			if kberr != .None {
				key_failed = true
				key_err = map_decode_err(kberr)
				break
			}
			if len(kb) != 32 {
				key_failed = true
				key_err = .Invalid_Rlp
				break
			}
			key: types.Hash
			copy(key[:], kb)
			if _, aerr2 := append(&keys, key); aerr2 != nil {
				key_failed = true
				key_err = .Alloc_Failed
				break
			}
		}
		if key_failed {
			delete(keys)
			destroy_access_items_dyn(items, allocator)
			return nil, key_err
		}
		if !rlp.decoder_is_empty(&item_decoder) {
			delete(keys)
			destroy_access_items_dyn(items, allocator)
			return nil, .Invalid_Rlp
		}
		owned_keys, kalloc := make_slice_keys(keys, allocator)
		if kalloc != .None {
			delete(keys)
			destroy_access_items_dyn(items, allocator)
			return nil, kalloc
		}
		delete(keys)
		if _, aerr3 := append(&items, Access_List_Item{address = addr, storage_keys = owned_keys}); aerr3 != nil {
			delete(owned_keys, allocator)
			destroy_access_items_dyn(items, allocator)
			return nil, .Alloc_Failed
		}
	}
	if len(items) == 0 {
		delete(items)
		return nil, .None
	}
	out, oerr := make([]Access_List_Item, len(items), allocator)
	if oerr != nil {
		destroy_access_items_dyn(items, allocator)
		return nil, .Alloc_Failed
	}
	copy(out, items[:])
	delete(items)
	return out, .None
}

@(private, require_results)
make_slice_keys :: proc(keys: [dynamic]types.Hash, allocator := context.allocator) -> ([]types.Hash, Error) {
	if len(keys) == 0 {
		return nil, .None
	}
	out, oerr := make([]types.Hash, len(keys), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, keys[:])
	return out, .None
}

@(private, require_results)
decode_authorization_list :: proc(d: ^rlp.Decoder, allocator := context.allocator) -> ([]Signed_Authorization, Error) {
	list, lerr := rlp.decode_list(d)
	if lerr != .None {
		return nil, map_decode_err(lerr)
	}
	items: [dynamic]Signed_Authorization
	items.allocator = allocator
	for !rlp.decoder_is_empty(&list) {
		item_decoder, ierr := rlp.decode_list(&list)
		if ierr != .None {
			delete(items)
			return nil, map_decode_err(ierr)
		}
		chain_id, cerr := decode_u256_field(&item_decoder)
		if cerr != .None {
			delete(items)
			return nil, cerr
		}
		addr_bytes, aerr := rlp.decode_bytes(&item_decoder)
		if aerr != .None {
			delete(items)
			return nil, map_decode_err(aerr)
		}
		if len(addr_bytes) != 20 {
			delete(items)
			return nil, .Invalid_Address
		}
		addr: types.Address
		copy(addr[:], addr_bytes)
		nonce, nerr := decode_u64_field(&item_decoder)
		if nerr != .None {
			delete(items)
			return nil, nerr
		}
		sig, serr := decode_signature_tail(&item_decoder)
		if serr != .None {
			delete(items)
			return nil, serr
		}
		if !rlp.decoder_is_empty(&item_decoder) {
			delete(items)
			return nil, .Invalid_Rlp
		}
		auth := Authorization{chain_id = chain_id, address = addr, nonce = nonce}
		if _, aerr2 := append(&items, Signed_Authorization{auth = auth, signature = sig}); aerr2 != nil {
			delete(items)
			return nil, .Alloc_Failed
		}
	}
	if len(items) == 0 {
		delete(items)
		return nil, .Invalid_Auth_List
	}
	out, oerr := make([]Signed_Authorization, len(items), allocator)
	if oerr != nil {
		delete(items)
		return nil, .Alloc_Failed
	}
	copy(out, items[:])
	delete(items)
	return out, .None
}

@(private, require_results)
decode_legacy_signed :: proc(raw: []u8, allocator := context.allocator) -> (Signed_Tx, Error) {
	d := rlp.decoder_init(raw)
	child, cerr := rlp.decode_list(&d)
	if cerr != .None {
		return {}, map_decode_err(cerr)
	}
	if !rlp.decoder_is_empty(&d) {
		return {}, .Trailing_Bytes
	}
	nonce, nerr := decode_u64_field(&child)
	if nerr != .None {
		return {}, nerr
	}
	gas_price, gerr := decode_u256_field(&child)
	if gerr != .None {
		return {}, gerr
	}
	gas_limit, lerr := decode_u64_field(&child)
	if lerr != .None {
		return {}, lerr
	}
	to, terr := decode_to_maybe(&child)
	if terr != .None {
		return {}, terr
	}
	value, verr := decode_u256_field(&child)
	if verr != .None {
		return {}, verr
	}
	input_view, ierr := rlp.decode_bytes(&child)
	if ierr != .None {
		return {}, map_decode_err(ierr)
	}
	v256, vferr := decode_u256_field(&child)
	if vferr != .None {
		return {}, vferr
	}
	v, verr2 := types.u256_to_u64(v256)
	if verr2 != .None {
		return {}, .Invalid_V
	}
	if v == 0 || v == 1 {
		return {}, .Invalid_V
	}
	parity, chain_id, perr := types.signature_v_to_parity(v)
	if perr != .None {
		return {}, .Invalid_V
	}
	r, rerr := decode_u256_field(&child)
	if rerr != .None {
		return {}, rerr
	}
	s, serr := decode_u256_field(&child)
	if serr != .None {
		return {}, serr
	}
	if !rlp.decoder_is_empty(&child) {
		return {}, .Invalid_Rlp
	}
	sig := types.Signature{r = r, s = s, y_parity = parity}
	if !types.signature_is_valid(sig) {
		return {}, .Invalid_Signature
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		return {}, ierr2
	}
	t := Legacy_Tx{chain_id = chain_id, nonce = nonce, gas_price = gas_price, gas_limit = gas_limit, to = to, value = value, input = input}
	return Signed_Tx{tx = t, signature = sig}, .None
}

@(private, require_results)
decode_2930_signed :: proc(raw: []u8, allocator := context.allocator) -> (Signed_Tx, Error) {
	d := rlp.decoder_init(raw[1:])
	child, cerr := rlp.decode_list(&d)
	if cerr != .None {
		return {}, map_decode_err(cerr)
	}
	if !rlp.decoder_is_empty(&d) {
		return {}, .Trailing_Bytes
	}
	chain_id, cherr := decode_chain_id(&child)
	if cherr != .None {
		return {}, cherr
	}
	nonce, nerr := decode_u64_field(&child)
	if nerr != .None {
		return {}, nerr
	}
	gas_price, gerr := decode_u256_field(&child)
	if gerr != .None {
		return {}, gerr
	}
	gas_limit, lerr := decode_u64_field(&child)
	if lerr != .None {
		return {}, lerr
	}
	to, terr := decode_to_maybe(&child)
	if terr != .None {
		return {}, terr
	}
	value, verr := decode_u256_field(&child)
	if verr != .None {
		return {}, verr
	}
	input_view, ierr := rlp.decode_bytes(&child)
	if ierr != .None {
		return {}, map_decode_err(ierr)
	}
	access_list, aerr := decode_access_list(&child, allocator)
	if aerr != .None {
		return {}, aerr
	}
	sig, serr := decode_signature_tail(&child)
	if serr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return {}, serr
	}
	if !rlp.decoder_is_empty(&child) {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return {}, .Invalid_Rlp
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return {}, ierr2
	}
	t := Eip2930_Tx{chain_id = chain_id, nonce = nonce, gas_price = gas_price, gas_limit = gas_limit, to = to, value = value, input = input, access_list = access_list}
	return Signed_Tx{tx = t, signature = sig}, .None
}

@(private, require_results)
decode_1559_signed :: proc(raw: []u8, allocator := context.allocator) -> (Signed_Tx, Error) {
	d := rlp.decoder_init(raw[1:])
	child, cerr := rlp.decode_list(&d)
	if cerr != .None {
		return {}, map_decode_err(cerr)
	}
	if !rlp.decoder_is_empty(&d) {
		return {}, .Trailing_Bytes
	}
	chain_id, cherr := decode_chain_id(&child)
	if cherr != .None {
		return {}, cherr
	}
	nonce, nerr := decode_u64_field(&child)
	if nerr != .None {
		return {}, nerr
	}
	max_priority, perr := decode_u256_field(&child)
	if perr != .None {
		return {}, perr
	}
	max_fee, ferr := decode_u256_field(&child)
	if ferr != .None {
		return {}, ferr
	}
	gas_limit, lerr := decode_u64_field(&child)
	if lerr != .None {
		return {}, lerr
	}
	to, terr := decode_to_maybe(&child)
	if terr != .None {
		return {}, terr
	}
	value, verr := decode_u256_field(&child)
	if verr != .None {
		return {}, verr
	}
	input_view, ierr := rlp.decode_bytes(&child)
	if ierr != .None {
		return {}, map_decode_err(ierr)
	}
	access_list, aerr := decode_access_list(&child, allocator)
	if aerr != .None {
		return {}, aerr
	}
	sig, serr := decode_signature_tail(&child)
	if serr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return {}, serr
	}
	if !rlp.decoder_is_empty(&child) {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return {}, .Invalid_Rlp
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return {}, ierr2
	}
	t := Eip1559_Tx{chain_id = chain_id, nonce = nonce, max_priority_fee_per_gas = max_priority, max_fee_per_gas = max_fee, gas_limit = gas_limit, to = to, value = value, input = input, access_list = access_list}
	return Signed_Tx{tx = t, signature = sig}, .None
}

@(private, require_results)
decode_7702_signed :: proc(raw: []u8, allocator := context.allocator) -> (Signed_Tx, Error) {
	d := rlp.decoder_init(raw[1:])
	child, cerr := rlp.decode_list(&d)
	if cerr != .None {
		return {}, map_decode_err(cerr)
	}
	if !rlp.decoder_is_empty(&d) {
		return {}, .Trailing_Bytes
	}
	chain_id, cherr := decode_chain_id(&child)
	if cherr != .None {
		return {}, cherr
	}
	nonce, nerr := decode_u64_field(&child)
	if nerr != .None {
		return {}, nerr
	}
	max_priority, perr := decode_u256_field(&child)
	if perr != .None {
		return {}, perr
	}
	max_fee, ferr := decode_u256_field(&child)
	if ferr != .None {
		return {}, ferr
	}
	gas_limit, lerr := decode_u64_field(&child)
	if lerr != .None {
		return {}, lerr
	}
	to_bytes, terr := rlp.decode_bytes(&child)
	if terr != .None {
		return {}, map_decode_err(terr)
	}
	if len(to_bytes) == 0 {
		return {}, .Empty_To_Disallowed
	}
	if len(to_bytes) != 20 {
		return {}, .Invalid_Address
	}
	to_addr: types.Address
	copy(to_addr[:], to_bytes)
	value, verr := decode_u256_field(&child)
	if verr != .None {
		return {}, verr
	}
	input_view, ierr := rlp.decode_bytes(&child)
	if ierr != .None {
		return {}, map_decode_err(ierr)
	}
	access_list, aerr := decode_access_list(&child, allocator)
	if aerr != .None {
		return {}, aerr
	}
	auth_list, auerr := decode_authorization_list(&child, allocator)
	if auerr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return {}, auerr
	}
	sig, serr := decode_signature_tail(&child)
	if serr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		delete(auth_list, allocator)
		return {}, serr
	}
	if !rlp.decoder_is_empty(&child) {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		delete(auth_list, allocator)
		return {}, .Invalid_Rlp
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		delete(auth_list, allocator)
		return {}, ierr2
	}
	t := Eip7702_Tx{chain_id = chain_id, nonce = nonce, max_priority_fee_per_gas = max_priority, max_fee_per_gas = max_fee, gas_limit = gas_limit, to = to_addr, value = value, input = input, access_list = access_list, authorization_list = auth_list}
	return Signed_Tx{tx = t, signature = sig}, .None
}

// signed_tx_decode dispatches on the first byte: >= 0xc0 is a Legacy
// RLP list, 0x01/0x02/0x04 are EIP-2930/1559/7702, anything else is
// .Unsupported_Tx_Type. Enforces canonical RLP, no trailing bytes,
// valid v/y_parity and r/s ranges, and EIP-7702 non-empty to and
// authorization_list. The result owns its slices (see
// signed_tx_destroy); on error it returns the zero Signed_Tx and keeps
// nothing.
@(require_results)
signed_tx_decode :: proc(raw: []u8, allocator := context.allocator) -> (Signed_Tx, Error) {
	if len(raw) == 0 {
		return {}, .Invalid_Rlp
	}
	switch raw[0] {
	case 0x01:
		return decode_2930_signed(raw, allocator)
	case 0x02:
		return decode_1559_signed(raw, allocator)
	case 0x04:
		return decode_7702_signed(raw, allocator)
	case:
		if raw[0] >= 0xc0 {
			return decode_legacy_signed(raw, allocator)
		}
		return {}, .Unsupported_Tx_Type
	}
}