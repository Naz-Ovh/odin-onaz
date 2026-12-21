package client

import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Checked, allocation-free ERC-721 approval and four-argument safeTransferFrom
// wire helpers. Calldata encoders write into caller buffers; scalar result
// decoders validate one canonical 32-byte ABI word without allocating.

ERC721_APPROVE_CALLDATA_BYTES :: 68
ERC721_GET_APPROVED_CALLDATA_BYTES :: 36
ERC721_SET_APPROVAL_FOR_ALL_CALLDATA_BYTES :: 68
ERC721_IS_APPROVED_FOR_ALL_CALLDATA_BYTES :: 68

@(private)
ERC721_APPROVAL_WORD_BYTES :: 32

@(private)
ERC721_STF_DATA_BASE_BYTES :: 164 // selector + 4 head words + bytes length word

@(private)
ERC721_APPROVE_SELECTOR :: [4]u8{0x09, 0x5e, 0xa7, 0xb3}

@(private)
ERC721_GET_APPROVED_SELECTOR :: [4]u8{0x08, 0x18, 0x12, 0xfc}

@(private)
ERC721_SET_APPROVAL_FOR_ALL_SELECTOR :: [4]u8{0xa2, 0x2c, 0xb4, 0x65}

@(private)
ERC721_IS_APPROVED_FOR_ALL_SELECTOR :: [4]u8{0xe9, 0x85, 0xe9, 0xc5}

@(private)
ERC721_STF_DATA_SELECTOR :: [4]u8{0xb8, 0x8d, 0x4f, 0xde}

@(private)
erc721_approval_write_selector :: proc(dst: []u8, selector: [4]u8) {
	dst[0] = selector[0]
	dst[1] = selector[1]
	dst[2] = selector[2]
	dst[3] = selector[3]
}

// erc721_safe_transfer_from_data_layout computes the exact calldata size for
// safeTransferFrom(address,address,uint256,bytes) under a caller supplied
// maximum-size bound. Negative or overflowing layouts return Out_Of_Range.
@(private, require_results)
erc721_safe_transfer_from_data_layout :: proc(data_len, limit: int) -> (int, Error) {
	if data_len < 0 || limit < 0 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	ulimit := u64(limit)
	base := u64(ERC721_STF_DATA_BASE_BYTES)
	if base > ulimit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	n := u64(data_len)
	if n > ulimit - base {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	rem := n % u64(ERC721_APPROVAL_WORD_BYTES)
	if rem == 0 {
		return int(base + n), nil
	}
	pad := u64(ERC721_APPROVAL_WORD_BYTES) - rem
	if pad > ulimit - base - n {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return int(base + n + pad), nil
}

// erc721_safe_transfer_from_data_required_bytes returns the exact calldata
// size needed by erc721_safe_transfer_from_data_calldata_buf.
@(require_results)
erc721_safe_transfer_from_data_required_bytes :: proc(data: []u8) -> (int, Error) {
	return erc721_safe_transfer_from_data_layout(len(data), max(int))
}

// erc721_approve_calldata_buf writes approve(address,uint256) calldata into
// dst and returns the written prefix. Short buffers are rejected unchanged.
@(require_results)
erc721_approve_calldata_buf :: proc(
	spender: types.Address,
	token_id: types.U256,
	dst: []u8,
) -> ([]u8, Error) {
	if len(dst) < ERC721_APPROVE_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:ERC721_APPROVE_CALLDATA_BYTES]
	erc721_approval_write_selector(out, ERC721_APPROVE_SELECTOR)
	nft_wire_write_address(out, 4, spender)
	nft_wire_write_u256(out, 36, token_id)
	return out, nil
}

// erc721_get_approved_calldata_buf writes getApproved(uint256) calldata into
// dst and returns the written prefix. Short buffers are rejected unchanged.
@(require_results)
erc721_get_approved_calldata_buf :: proc(
	token_id: types.U256,
	dst: []u8,
) -> ([]u8, Error) {
	if len(dst) < ERC721_GET_APPROVED_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:ERC721_GET_APPROVED_CALLDATA_BYTES]
	erc721_approval_write_selector(out, ERC721_GET_APPROVED_SELECTOR)
	nft_wire_write_u256(out, 4, token_id)
	return out, nil
}

// erc721_set_approval_for_all_calldata_buf writes setApprovalForAll(address,bool)
// calldata into dst and returns the written prefix. Short buffers are rejected
// unchanged.
@(require_results)
erc721_set_approval_for_all_calldata_buf :: proc(
	operator: types.Address,
	approved: bool,
	dst: []u8,
) -> ([]u8, Error) {
	if len(dst) < ERC721_SET_APPROVAL_FOR_ALL_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:ERC721_SET_APPROVAL_FOR_ALL_CALLDATA_BYTES]
	erc721_approval_write_selector(out, ERC721_SET_APPROVAL_FOR_ALL_SELECTOR)
	nft_wire_write_address(out, 4, operator)
	nft_wire_write_bool(out, 36, approved)
	return out, nil
}

// erc721_is_approved_for_all_calldata_buf writes
// isApprovedForAll(address,address) calldata into dst and returns the written
// prefix. Short buffers are rejected unchanged.
@(require_results)
erc721_is_approved_for_all_calldata_buf :: proc(
	owner: types.Address,
	operator: types.Address,
	dst: []u8,
) -> ([]u8, Error) {
	if len(dst) < ERC721_IS_APPROVED_FOR_ALL_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:ERC721_IS_APPROVED_FOR_ALL_CALLDATA_BYTES]
	erc721_approval_write_selector(out, ERC721_IS_APPROVED_FOR_ALL_SELECTOR)
	nft_wire_write_address(out, 4, owner)
	nft_wire_write_address(out, 36, operator)
	return out, nil
}

// erc721_safe_transfer_from_data_calldata_buf writes the four-argument
// safeTransferFrom(address,address,uint256,bytes) calldata into dst and returns
// the written prefix. data may not overlap dst; errors leave dst untouched.
@(require_results)
erc721_safe_transfer_from_data_calldata_buf :: proc(
	from: types.Address,
	to: types.Address,
	token_id: types.U256,
	data: []u8,
	dst: []u8,
) -> ([]u8, Error) {
	total, lerr := erc721_safe_transfer_from_data_layout(len(data), max(int))
	if lerr != nil {
		return nil, lerr
	}
	if len(dst) < total {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	if nft_wire_ranges_overlap(raw_data(data), len(data), raw_data(dst), len(dst)) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	out := dst[:total]
	erc721_approval_write_selector(out, ERC721_STF_DATA_SELECTOR)
	nft_wire_write_address(out, 4, from)
	nft_wire_write_address(out, 36, to)
	nft_wire_write_u256(out, 68, token_id)
	nft_wire_write_u64(out, 100, 128)
	nft_wire_write_u64(out, 132, u64(len(data)))
	data_pos := ERC721_STF_DATA_BASE_BYTES
	if len(data) > 0 {
		copy(out[data_pos:data_pos + len(data)], data)
	}
	for i in data_pos + len(data) ..< total {
		out[i] = 0
	}
	return out, nil
}

@(private, require_results)
erc721_approval_result_word :: proc(data: []u8) -> ([32]u8, Error) {
	word: [32]u8
	if len(data) < ERC721_APPROVAL_WORD_BYTES {
		return word, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > ERC721_APPROVAL_WORD_BYTES {
		return word, Error(abi.Error.Invalid_Length)
	}
	copy(word[:], data)
	return word, nil
}

// erc721_decode_get_approved strictly decodes one getApproved(uint256) address
// result: exactly 32 bytes with canonical zero left padding.
@(require_results)
erc721_decode_get_approved :: proc(data: []u8) -> (types.Address, Error) {
	word, werr := erc721_approval_result_word(data)
	if werr != nil {
		return {}, werr
	}
	for i in 0 ..< 12 {
		if word[i] != 0 {
			return {}, Error(abi.Error.Invalid_Padding)
		}
	}
	address: types.Address
	copy(address[:], word[12:])
	return address, nil
}

// erc721_decode_is_approved_for_all strictly decodes one
// isApprovedForAll(address,address) bool result: exactly 32 bytes with zero
// upper padding and a final byte of 0 or 1.
@(require_results)
erc721_decode_is_approved_for_all :: proc(data: []u8) -> (bool, Error) {
	return nft_wire_decode_bool_word(data)
}
