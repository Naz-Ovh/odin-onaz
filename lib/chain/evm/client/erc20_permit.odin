package client

import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Checked, allocation-free EIP-2612 standard permit wire helpers.
//
// Encoders write canonical ABI calldata into caller buffers without signing.
// The permit helper accepts the standard seven-argument signature explicitly
// (v, r, s) and does not guess DAI-style permit variants. Result decoders
// require exactly one 32-byte ABI word.

ERC20_PERMIT_CALLDATA_BYTES :: 4 + 7 * 32
ERC20_NONCES_CALLDATA_BYTES :: 4 + 32
ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES :: 4

@(private)
E20P_PERMIT_SELECTOR :: [4]u8{0xd5, 0x05, 0xac, 0xcf}

@(private)
E20P_NONCES_SELECTOR :: [4]u8{0x7e, 0xce, 0xbe, 0x00}

@(private)
E20P_DOMAIN_SEPARATOR_SELECTOR :: [4]u8{0x36, 0x44, 0xe5, 0x15}

// erc20_permit_calldata_buf writes standard EIP-2612 permit calldata:
// permit(address,address,uint256,uint256,uint8,bytes32,bytes32).
// Signature fields are explicit and encoded verbatim; dst is untouched on error.
@(require_results)
erc20_permit_calldata_buf :: proc(
	owner: types.Address,
	spender: types.Address,
	value: types.U256,
	deadline: types.U256,
	v: u8,
	r: types.Hash,
	s: types.Hash,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_PERMIT_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20P_PERMIT_SELECTOR)
	abi.word_put_address(&w, owner)
	abi.word_put_address(&w, spender)
	abi.word_put_u256(&w, value)
	abi.word_put_u256(&w, deadline)
	abi.word_put_u64(&w, u64(v))
	r_bytes := r
	s_bytes := s
	abi.word_put_fixed_bytes(&w, r_bytes[:])
	abi.word_put_fixed_bytes(&w, s_bytes[:])
	return e20w_finish(&w)
}

// erc20_nonces_calldata_buf writes nonces(address) calldata into dst.
// Short buffers are rejected without modifying dst.
@(require_results)
erc20_nonces_calldata_buf :: proc(owner: types.Address, dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_NONCES_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20P_NONCES_SELECTOR)
	abi.word_put_address(&w, owner)
	return e20w_finish(&w)
}

// erc20_domain_separator_calldata_buf writes DOMAIN_SEPARATOR() calldata into
// dst. Short buffers are rejected without modifying dst.
@(require_results)
erc20_domain_separator_calldata_buf :: proc(dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20P_DOMAIN_SEPARATOR_SELECTOR)
	return e20w_finish(&w)
}

// erc20_decode_nonces strictly decodes a nonces(address) uint256 result:
// exactly one 32-byte ABI word with no trailing bytes.
@(require_results)
erc20_decode_nonces :: proc(data: []u8) -> (out: types.U256, err: Error) {
	if len(data) < 32 {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > 32 {
		return {}, Error(abi.Error.Invalid_Length)
	}
	r := abi.word_reader_init(data)
	out = abi.word_reader_uint(&r, 256) or_return
	return out, nil
}

// erc20_decode_domain_separator strictly decodes a DOMAIN_SEPARATOR() bytes32
// result: exactly one 32-byte ABI word with no trailing bytes.
@(require_results)
erc20_decode_domain_separator :: proc(data: []u8) -> (out: types.Hash, err: Error) {
	if len(data) < 32 {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > 32 {
		return {}, Error(abi.Error.Invalid_Length)
	}
	r := abi.word_reader_init(data)
	h, herr := abi.word_reader_fixed_bytes(&r, 32)
	if herr != .None {
		return {}, Error(herr)
	}
	out = h
	return out, nil
}

// erc20_permit_request builds an owned Tx_Request for EIP-2612 permit.
// Rejects zero token/owner/spender. Destroy req.data with tx_request_destroy.
@(require_results)
erc20_permit_request :: proc(
	token: types.Address,
	owner: types.Address,
	spender: types.Address,
	value: types.U256,
	deadline: types.U256,
	v: u8,
	r: types.Hash,
	s: types.Hash,
	allocator := context.allocator,
) -> (Tx_Request, Error) {
	if types.address_is_zero(token) ||
		types.address_is_zero(owner) ||
		types.address_is_zero(spender) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	data, aerr := make([]u8, ERC20_PERMIT_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return {}, Error(Client_Error.Alloc_Failed)
	}
	out, cerr := erc20_permit_calldata_buf(owner, spender, value, deadline, v, r, s, data)
	if cerr != nil {
		delete(data, allocator)
		return {}, cerr
	}
	return Tx_Request{to = token, data = out}, nil
}
