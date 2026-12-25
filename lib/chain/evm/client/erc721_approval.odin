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

// erc721_safe_transfer_from_data_layout computes the exact calldata size for
// safeTransferFrom(address,address,uint256,bytes) under a caller supplied
// maximum-size bound. Negative or overflowing layouts return Out_Of_Range.
@(private, require_results)
erc721_safe_transfer_from_data_layout :: proc(data_len, limit: int) -> (int, Error) {
	if data_len < 0 || limit < 0 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	padded, perr := abi.word_padded_len(data_len)
	if perr != .None {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	total, terr := abi.word_add_len(ERC721_STF_DATA_BASE_BYTES, padded)
	if terr != .None || total > limit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return total, nil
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
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_APPROVE_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_APPROVE_SELECTOR)
	abi.word_put_address(&w, spender)
	abi.word_put_u256(&w, token_id)
	return e20w_finish(&w)
}

// erc721_get_approved_calldata_buf writes getApproved(uint256) calldata into
// dst and returns the written prefix. Short buffers are rejected unchanged.
@(require_results)
erc721_get_approved_calldata_buf :: proc(
	token_id: types.U256,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_GET_APPROVED_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_GET_APPROVED_SELECTOR)
	abi.word_put_u256(&w, token_id)
	return e20w_finish(&w)
}

// erc721_set_approval_for_all_calldata_buf writes setApprovalForAll(address,bool)
// calldata into dst and returns the written prefix. Short buffers are rejected
// unchanged.
@(require_results)
erc721_set_approval_for_all_calldata_buf :: proc(
	operator: types.Address,
	approved: bool,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_SET_APPROVAL_FOR_ALL_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_SET_APPROVAL_FOR_ALL_SELECTOR)
	abi.word_put_address(&w, operator)
	abi.word_put_bool(&w, approved)
	return e20w_finish(&w)
}

// erc721_is_approved_for_all_calldata_buf writes
// isApprovedForAll(address,address) calldata into dst and returns the written
// prefix. Short buffers are rejected unchanged.
@(require_results)
erc721_is_approved_for_all_calldata_buf :: proc(
	owner: types.Address,
	operator: types.Address,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_IS_APPROVED_FOR_ALL_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_IS_APPROVED_FOR_ALL_SELECTOR)
	abi.word_put_address(&w, owner)
	abi.word_put_address(&w, operator)
	return e20w_finish(&w)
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
) -> (out: []u8, err: Error) {
	total, lerr := erc721_safe_transfer_from_data_layout(len(data), max(int))
	if lerr != nil {
		return nil, lerr
	}
	w := abi.word_writer_init(dst, total) or_return
	if nft_wire_ranges_overlap(raw_data(data), len(data), raw_data(dst), len(dst)) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	abi.word_put_selector(&w, ERC721_STF_DATA_SELECTOR)
	abi.word_put_address(&w, from)
	abi.word_put_address(&w, to)
	abi.word_put_u256(&w, token_id)
	abi.word_put_u64(&w, 128)
	abi.word_put_bytes(&w, data)
	return e20w_finish(&w)
}

// erc721_decode_get_approved strictly decodes one getApproved(uint256) address
// result: exactly 32 bytes with canonical zero left padding.
@(require_results)
erc721_decode_get_approved :: proc(data: []u8) -> (out: types.Address, err: Error) {
	if len(data) < 32 {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > 32 {
		return {}, Error(abi.Error.Invalid_Length)
	}
	r := abi.word_reader_init(data)
	out = abi.word_reader_address(&r) or_return
	return out, nil
}

// erc721_decode_is_approved_for_all strictly decodes one
// isApprovedForAll(address,address) bool result: exactly 32 bytes with zero
// upper padding and a final byte of 0 or 1.
@(require_results)
erc721_decode_is_approved_for_all :: proc(data: []u8) -> (out: bool, err: Error) {
	if len(data) < 32 {
		return false, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > 32 {
		return false, Error(abi.Error.Invalid_Length)
	}
	r := abi.word_reader_init(data)
	out = abi.word_reader_bool(&r) or_return
	return out, nil
}
