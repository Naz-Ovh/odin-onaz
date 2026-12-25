package client

import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Checked, allocation-free ERC-1155 batch and approval wire helpers.
//
// The caller-buffer encoders match canonical ABI output and reject invalid
// array lengths, overflow, short destinations and destination/input aliasing
// before writing. Strict boolean decoders require exactly one canonical bool
// word with no trailing bytes.

E1155B_WORD_BYTES :: 32
E1155B_HEAD_WORDS :: 5
E1155B_FIXED_CALLDATA_BYTES :: 4 + 2 * E1155B_WORD_BYTES

@(private)
E1155B_SAFE_BATCH_TRANSFER_FROM_SELECTOR :: [4]u8{0x2e, 0xb2, 0xc2, 0xd6}

@(private)
E1155B_SET_APPROVAL_FOR_ALL_SELECTOR :: [4]u8{0xa2, 0x2c, 0xb4, 0x65}

@(private)
E1155B_IS_APPROVED_FOR_ALL_SELECTOR :: [4]u8{0xe9, 0x85, 0xe9, 0xc5}

@(private, require_results)
e1155b_batch_layout :: proc(id_count, data_len, limit: int) -> (int, Error) {
	if id_count < 0 || data_len < 0 || limit < 0 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	if id_count > max(int) / 32 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	total := 4 + E1155B_HEAD_WORDS * E1155B_WORD_BYTES
	for _ in 0 ..< 2 {
		arr_span, aerr := abi.word_add_len(E1155B_WORD_BYTES, id_count * E1155B_WORD_BYTES)
		if aerr != .None {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		next, nerr := abi.word_add_len(total, arr_span)
		if nerr != .None {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		total = next
	}
	data_span, derr := abi.word_bytes_span(data_len)
	if derr != .None {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	next, terr := abi.word_add_len(total, data_span)
	if terr != .None || next > limit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return next, nil
}

// erc1155_safe_batch_transfer_from_required_bytes returns the exact
// safeBatchTransferFrom calldata size for the validated inputs.
@(require_results)
erc1155_safe_batch_transfer_from_required_bytes :: proc(
	ids: []types.U256,
	amounts: []types.U256,
	data: []u8,
) -> (int, Error) {
	if len(ids) != len(amounts) {
		return 0, Error(Client_Error.Invalid_Params)
	}
	return e1155b_batch_layout(len(ids), len(data), max(int))
}

// erc1155_safe_batch_transfer_from_required_bytes_for computes the calldata
// size from validated counts without borrowing slices.
@(require_results)
erc1155_safe_batch_transfer_from_required_bytes_for :: proc(
	id_count, data_len: int,
) -> (int, Error) {
	return e1155b_batch_layout(id_count, data_len, max(int))
}

@(private, require_results)
e1155b_batch_aliases_dst :: proc(
	ids: []types.U256,
	amounts: []types.U256,
	data: []u8,
	dst: []u8,
) -> bool {
	if len(dst) == 0 {
		return false
	}
	if len(ids) > 0 {
		if u64(len(ids)) > u64(max(int)) / u64(size_of(types.U256)) {
			return true
		}
		if raw_data(ids) == nil {
			return true
		}
		if nft_wire_ranges_overlap(
			raw_data(ids),
			len(ids) * size_of(types.U256),
			raw_data(dst),
			len(dst),
		) {
			return true
		}
	}
	if len(amounts) > 0 {
		if u64(len(amounts)) > u64(max(int)) / u64(size_of(types.U256)) {
			return true
		}
		if raw_data(amounts) == nil {
			return true
		}
		if nft_wire_ranges_overlap(
			raw_data(amounts),
			len(amounts) * size_of(types.U256),
			raw_data(dst),
			len(dst),
		) {
			return true
		}
	}
	if len(data) > 0 {
		if raw_data(data) == nil {
			return true
		}
		if nft_wire_ranges_overlap(raw_data(data), len(data), raw_data(dst), len(dst)) {
			return true
		}
	}
	return false
}

// erc1155_safe_batch_transfer_from_calldata_buf writes canonical
// safeBatchTransferFrom calldata into dst and returns the written prefix.
// ids and amounts must match in length. The destination may not alias any
// borrowed input slice. All validation happens before the first write.
@(require_results)
erc1155_safe_batch_transfer_from_calldata_buf :: proc(
	from: types.Address,
	to: types.Address,
	ids: []types.U256,
	amounts: []types.U256,
	data: []u8,
	dst: []u8,
) -> (out: []u8, err: Error) {
	if len(ids) != len(amounts) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	total, lerr := e1155b_batch_layout(len(ids), len(data), max(int))
	if lerr != nil {
		return nil, lerr
	}
	w := abi.word_writer_init(dst, total) or_return
	if e1155b_batch_aliases_dst(ids, amounts, data, dst) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	abi.word_put_selector(&w, E1155B_SAFE_BATCH_TRANSFER_FROM_SELECTOR)
	abi.word_put_address(&w, from)
	abi.word_put_address(&w, to)
	abi.word_put_u64(&w, 160)
	abi.word_put_u64(&w, 192 + u64(len(ids)) * 32)
	abi.word_put_u64(&w, 224 + u64(len(ids)) * 64)
	abi.word_put_u64(&w, u64(len(ids)))
	for id in ids {
		abi.word_put_u256(&w, id)
	}
	abi.word_put_u64(&w, u64(len(amounts)))
	for amount in amounts {
		abi.word_put_u256(&w, amount)
	}
	abi.word_put_bytes(&w, data)
	return e20w_finish(&w)
}

// erc1155_set_approval_for_all_calldata_buf writes canonical
// setApprovalForAll(address,bool) calldata into dst.
@(require_results)
erc1155_set_approval_for_all_calldata_buf :: proc(
	operator: types.Address,
	approved: bool,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, E1155B_FIXED_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E1155B_SET_APPROVAL_FOR_ALL_SELECTOR)
	abi.word_put_address(&w, operator)
	abi.word_put_bool(&w, approved)
	return e20w_finish(&w)
}

// erc1155_is_approved_for_all_calldata_buf writes canonical
// isApprovedForAll(address,address) calldata into dst.
@(require_results)
erc1155_is_approved_for_all_calldata_buf :: proc(
	owner: types.Address,
	operator: types.Address,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, E1155B_FIXED_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E1155B_IS_APPROVED_FOR_ALL_SELECTOR)
	abi.word_put_address(&w, owner)
	abi.word_put_address(&w, operator)
	return e20w_finish(&w)
}

// erc1155_decode_is_approved_for_all strictly decodes the isApprovedForAll result.
@(require_results)
erc1155_decode_is_approved_for_all :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (out: bool, err: Error) {
	_ = allocator
	if len(data) < E1155B_WORD_BYTES {
		return false, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > E1155B_WORD_BYTES {
		return false, Error(abi.Error.Invalid_Length)
	}
	r := abi.word_reader_init(data)
	out = abi.word_reader_bool(&r) or_return
	return out, nil
}
