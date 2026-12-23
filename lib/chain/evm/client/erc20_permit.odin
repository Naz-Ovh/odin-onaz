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
E20P_WORD_BYTES :: 32

@(private)
E20P_PERMIT_SELECTOR :: [4]u8{0xd5, 0x05, 0xac, 0xcf}

@(private)
E20P_NONCES_SELECTOR :: [4]u8{0x7e, 0xce, 0xbe, 0x00}

@(private)
E20P_DOMAIN_SEPARATOR_SELECTOR :: [4]u8{0x36, 0x44, 0xe5, 0x15}

@(private)
e20p_write_selector :: proc(dst: []u8, selector: [4]u8) {
	dst[0] = selector[0]
	dst[1] = selector[1]
	dst[2] = selector[2]
	dst[3] = selector[3]
}

@(private)
e20p_write_address :: proc(dst: []u8, pos: int, address: types.Address) {
	for i in 0 ..< 12 {
		dst[pos + i] = 0
	}
	a := address
	copy(dst[pos + 12:pos + E20P_WORD_BYTES], a[:])
}

@(private)
e20p_write_u256 :: proc(dst: []u8, pos: int, value: types.U256) {
	word := types.u256_to_be_bytes(value)
	copy(dst[pos:pos + E20P_WORD_BYTES], word[:])
}

@(private)
e20p_write_u8_word :: proc(dst: []u8, pos: int, value: u8) {
	for i in 0 ..< E20P_WORD_BYTES - 1 {
		dst[pos + i] = 0
	}
	dst[pos + E20P_WORD_BYTES - 1] = value
}

@(private)
e20p_write_hash :: proc(dst: []u8, pos: int, value: types.Hash) {
	h := value
	copy(dst[pos:pos + E20P_WORD_BYTES], h[:])
}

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
) -> ([]u8, Error) {
	if len(dst) < ERC20_PERMIT_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:ERC20_PERMIT_CALLDATA_BYTES]
	e20p_write_selector(out, E20P_PERMIT_SELECTOR)
	pos := 4
	e20p_write_address(out, pos, owner)
	pos += E20P_WORD_BYTES
	e20p_write_address(out, pos, spender)
	pos += E20P_WORD_BYTES
	e20p_write_u256(out, pos, value)
	pos += E20P_WORD_BYTES
	e20p_write_u256(out, pos, deadline)
	pos += E20P_WORD_BYTES
	e20p_write_u8_word(out, pos, v)
	pos += E20P_WORD_BYTES
	e20p_write_hash(out, pos, r)
	pos += E20P_WORD_BYTES
	e20p_write_hash(out, pos, s)
	return out, nil
}

// erc20_nonces_calldata_buf writes nonces(address) calldata into dst.
// Short buffers are rejected without modifying dst.
@(require_results)
erc20_nonces_calldata_buf :: proc(owner: types.Address, dst: []u8) -> ([]u8, Error) {
	if len(dst) < ERC20_NONCES_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:ERC20_NONCES_CALLDATA_BYTES]
	e20p_write_selector(out, E20P_NONCES_SELECTOR)
	e20p_write_address(out, 4, owner)
	return out, nil
}

// erc20_domain_separator_calldata_buf writes DOMAIN_SEPARATOR() calldata into
// dst. Short buffers are rejected without modifying dst.
@(require_results)
erc20_domain_separator_calldata_buf :: proc(dst: []u8) -> ([]u8, Error) {
	if len(dst) < ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES]
	e20p_write_selector(out, E20P_DOMAIN_SEPARATOR_SELECTOR)
	return out, nil
}

@(private, require_results)
e20p_result_word :: proc(data: []u8) -> ([32]u8, Error) {
	word: [32]u8
	if len(data) < E20P_WORD_BYTES {
		return word, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > E20P_WORD_BYTES {
		return word, Error(abi.Error.Invalid_Length)
	}
	copy(word[:], data)
	return word, nil
}

// erc20_decode_nonces strictly decodes a nonces(address) uint256 result:
// exactly one 32-byte ABI word with no trailing bytes.
@(require_results)
erc20_decode_nonces :: proc(data: []u8) -> (types.U256, Error) {
	word, werr := e20p_result_word(data)
	if werr != nil {
		return {}, werr
	}
	return types.u256_from_be_bytes(word), nil
}

// erc20_decode_domain_separator strictly decodes a DOMAIN_SEPARATOR() bytes32
// result: exactly one 32-byte ABI word with no trailing bytes.
@(require_results)
erc20_decode_domain_separator :: proc(data: []u8) -> (types.Hash, Error) {
	word, werr := e20p_result_word(data)
	if werr != nil {
		return {}, werr
	}
	h: types.Hash
	copy(h[:], word[:])
	return h, nil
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
