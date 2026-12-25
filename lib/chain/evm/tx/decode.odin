package tx

import types "onaz:chain/evm/types"

// Strict EIP-2718 decoding. signed_tx_decode allocates and owns the
// result (free with signed_tx_destroy); every partial allocation is
// released on error paths.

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
decode_legacy_signed :: #force_no_inline proc(raw: []u8, out: ^Signed_Tx, allocator := context.allocator) -> Error {
	root := Tx_Cursor{data = raw}
	list_payload, cerr := dec_list(&root)
	if cerr != .None {
		return cerr
	}
	if root.pos != len(root.data) {
		return .Trailing_Bytes
	}
	child := Tx_Cursor{data = list_payload}
	nonce, nerr := dec_u64_field(&child)
	if nerr != .None {
		return nerr
	}
	gas_price, gerr := dec_u256_field(&child)
	if gerr != .None {
		return gerr
	}
	gas_limit, lerr := dec_u64_field(&child)
	if lerr != .None {
		return lerr
	}
	to, terr := dec_to_maybe(&child)
	if terr != .None {
		return terr
	}
	value, verr := dec_u256_field(&child)
	if verr != .None {
		return verr
	}
	input_view, ierr := dec_string(&child)
	if ierr != .None {
		return ierr
	}
	v256, vferr := dec_u256_field(&child)
	if vferr != .None {
		return vferr
	}
	if (v256.limbs[1] | v256.limbs[2] | v256.limbs[3]) != 0 {
		return .Invalid_V
	}
	v := v256.limbs[0]
	if v == 0 || v == 1 {
		return .Invalid_V
	}
	parity: u8
	chain_id: Maybe(u64)
	switch {
	case v == 27:
		parity = 0
	case v == 28:
		parity = 1
	case v >= 35:
		e := v - 35
		parity = u8(e & 1)
		chain_id = e / 2
	case:
		return .Invalid_V
	}
	r, rerr := dec_u256_field(&child)
	if rerr != .None {
		return rerr
	}
	s, serr := dec_u256_field(&child)
	if serr != .None {
		return serr
	}
	if child.pos != len(child.data) {
		return .Invalid_Rlp
	}
	sig := types.Signature{r = r, s = s, y_parity = parity}
	if !dec_signature_valid(sig) {
		return .Invalid_Signature
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		return ierr2
	}
	out.tx = Legacy_Tx{chain_id = chain_id, nonce = nonce, gas_price = gas_price, gas_limit = gas_limit, to = to, value = value, input = input}
	out.signature = sig
	return .None
}

@(private, require_results)
decode_2930_signed :: #force_no_inline proc(raw: []u8, out: ^Signed_Tx, allocator := context.allocator) -> Error {
	root := Tx_Cursor{data = raw[1:]}
	list_payload, cerr := dec_list(&root)
	if cerr != .None {
		return cerr
	}
	if root.pos != len(root.data) {
		return .Trailing_Bytes
	}
	child := Tx_Cursor{data = list_payload}
	chain_id, cherr := dec_chain_id(&child)
	if cherr != .None {
		return cherr
	}
	nonce, nerr := dec_u64_field(&child)
	if nerr != .None {
		return nerr
	}
	gas_price, gerr := dec_u256_field(&child)
	if gerr != .None {
		return gerr
	}
	gas_limit, lerr := dec_u64_field(&child)
	if lerr != .None {
		return lerr
	}
	to, terr := dec_to_maybe(&child)
	if terr != .None {
		return terr
	}
	value, verr := dec_u256_field(&child)
	if verr != .None {
		return verr
	}
	input_view, ierr := dec_string(&child)
	if ierr != .None {
		return ierr
	}
	access_list, aerr := decode_access_list_fast(&child, allocator)
	if aerr != .None {
		return aerr
	}
	sig, serr := dec_signature_tail(&child)
	if serr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return serr
	}
	if child.pos != len(child.data) {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return .Invalid_Rlp
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return ierr2
	}
	out.tx = Eip2930_Tx{chain_id = chain_id, nonce = nonce, gas_price = gas_price, gas_limit = gas_limit, to = to, value = value, input = input, access_list = access_list}
	out.signature = sig
	return .None
}

@(private, require_results)
decode_1559_signed :: #force_no_inline proc(raw: []u8, out: ^Signed_Tx, allocator := context.allocator) -> Error {
	root := Tx_Cursor{data = raw[1:]}
	list_payload, cerr := dec_list(&root)
	if cerr != .None {
		return cerr
	}
	if root.pos != len(root.data) {
		return .Trailing_Bytes
	}
	child := Tx_Cursor{data = list_payload}
	chain_id, cherr := dec_chain_id(&child)
	if cherr != .None {
		return cherr
	}
	nonce, nerr := dec_u64_field(&child)
	if nerr != .None {
		return nerr
	}
	max_priority, perr := dec_u256_field(&child)
	if perr != .None {
		return perr
	}
	max_fee, ferr := dec_u256_field(&child)
	if ferr != .None {
		return ferr
	}
	gas_limit, lerr := dec_u64_field(&child)
	if lerr != .None {
		return lerr
	}
	to, terr := dec_to_maybe(&child)
	if terr != .None {
		return terr
	}
	value, verr := dec_u256_field(&child)
	if verr != .None {
		return verr
	}
	input_view, ierr := dec_string(&child)
	if ierr != .None {
		return ierr
	}
	access_list, aerr := decode_access_list_fast(&child, allocator)
	if aerr != .None {
		return aerr
	}
	sig, serr := dec_signature_tail(&child)
	if serr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return serr
	}
	if child.pos != len(child.data) {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return .Invalid_Rlp
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return ierr2
	}
	out.tx = Eip1559_Tx{chain_id = chain_id, nonce = nonce, max_priority_fee_per_gas = max_priority, max_fee_per_gas = max_fee, gas_limit = gas_limit, to = to, value = value, input = input, access_list = access_list}
	out.signature = sig
	return .None
}

@(private, require_results)
decode_7702_signed :: #force_no_inline proc(raw: []u8, out: ^Signed_Tx, allocator := context.allocator) -> Error {
	root := Tx_Cursor{data = raw[1:]}
	list_payload, cerr := dec_list(&root)
	if cerr != .None {
		return cerr
	}
	if root.pos != len(root.data) {
		return .Trailing_Bytes
	}
	child := Tx_Cursor{data = list_payload}
	chain_id, cherr := dec_chain_id(&child)
	if cherr != .None {
		return cherr
	}
	nonce, nerr := dec_u64_field(&child)
	if nerr != .None {
		return nerr
	}
	max_priority, perr := dec_u256_field(&child)
	if perr != .None {
		return perr
	}
	max_fee, ferr := dec_u256_field(&child)
	if ferr != .None {
		return ferr
	}
	gas_limit, lerr := dec_u64_field(&child)
	if lerr != .None {
		return lerr
	}
	to_bytes, terr := dec_string(&child)
	if terr != .None {
		return terr
	}
	if len(to_bytes) == 0 {
		return .Empty_To_Disallowed
	}
	if len(to_bytes) != 20 {
		return .Invalid_Address
	}
	to_addr: types.Address
	copy20_from_payload(&to_addr, to_bytes)
	value, verr := dec_u256_field(&child)
	if verr != .None {
		return verr
	}
	input_view, ierr := dec_string(&child)
	if ierr != .None {
		return ierr
	}
	access_list, aerr := decode_access_list_fast(&child, allocator)
	if aerr != .None {
		return aerr
	}
	auth_list, auerr := decode_authorization_list(&child, allocator)
	if auerr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		return auerr
	}
	sig, serr := dec_signature_tail(&child)
	if serr != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		delete(auth_list, allocator)
		return serr
	}
	if child.pos != len(child.data) {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		delete(auth_list, allocator)
		return .Invalid_Rlp
	}
	input, ierr2 := clone_bytes(input_view, allocator)
	if ierr2 != .None {
		destroy_access_list(access_list, allocator)
		delete(access_list, allocator)
		delete(auth_list, allocator)
		return ierr2
	}
	out.tx = Eip7702_Tx{chain_id = chain_id, nonce = nonce, max_priority_fee_per_gas = max_priority, max_fee_per_gas = max_fee, gas_limit = gas_limit, to = to_addr, value = value, input = input, access_list = access_list, authorization_list = auth_list}
	out.signature = sig
	return .None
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
	res: Signed_Tx = ---
	err: Error
	switch raw[0] {
	case 0x01:
		err = decode_2930_signed(raw, &res, allocator)
	case 0x02:
		err = decode_1559_signed(raw, &res, allocator)
	case 0x04:
		err = decode_7702_signed(raw, &res, allocator)
	case:
		if raw[0] >= 0xc0 {
			err = decode_legacy_signed(raw, &res, allocator)
		} else {
			return {}, .Unsupported_Tx_Type
		}
	}
	if err != .None {
		return {}, err
	}
	return res, .None
}
