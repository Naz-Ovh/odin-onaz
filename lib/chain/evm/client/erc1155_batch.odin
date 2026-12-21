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
e1155b_round_padded :: proc(n, limit: u64) -> (u64, Error) {
	if n > limit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	rem := n % u64(E1155B_WORD_BYTES)
	if rem == 0 {
		return n, nil
	}
	extra := u64(E1155B_WORD_BYTES) - rem
	if extra > limit - n {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return n + extra, nil
}

// e1155b_batch_layout computes exact safeBatchTransferFrom calldata size under
// a caller-supplied bound so overflow paths are directly testable.
@(private, require_results)
e1155b_batch_layout :: proc(id_count, data_len, limit: int) -> (int, Error) {
	if id_count < 0 || data_len < 0 || limit < 0 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	ulimit := u64(limit)
	total := u64(4 + E1155B_HEAD_WORDS * E1155B_WORD_BYTES)
	if total > ulimit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	count := u64(id_count)
	for _ in 0 ..< 2 {
		if total > ulimit - u64(E1155B_WORD_BYTES) {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		total += u64(E1155B_WORD_BYTES)
		if count > (ulimit - total) / u64(E1155B_WORD_BYTES) {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		total += count * u64(E1155B_WORD_BYTES)
	}
	if total > ulimit - u64(E1155B_WORD_BYTES) {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	total += u64(E1155B_WORD_BYTES)
	if u64(data_len) > ulimit - total {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	padded, perr := e1155b_round_padded(u64(data_len), ulimit - total)
	if perr != nil {
		return 0, perr
	}
	total += padded
	if total > u64(max(int)) {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return int(total), nil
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
) -> ([]u8, Error) {
	if len(ids) != len(amounts) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	total, lerr := e1155b_batch_layout(len(ids), len(data), max(int))
	if lerr != nil {
		return nil, lerr
	}
	if len(dst) < total {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	if e1155b_batch_aliases_dst(ids, amounts, data, dst) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	out := dst[:total]
	out[0] = E1155B_SAFE_BATCH_TRANSFER_FROM_SELECTOR[0]
	out[1] = E1155B_SAFE_BATCH_TRANSFER_FROM_SELECTOR[1]
	out[2] = E1155B_SAFE_BATCH_TRANSFER_FROM_SELECTOR[2]
	out[3] = E1155B_SAFE_BATCH_TRANSFER_FROM_SELECTOR[3]

	params_start := 4
	ids_pos := params_start + E1155B_HEAD_WORDS * E1155B_WORD_BYTES
	amounts_pos := ids_pos + E1155B_WORD_BYTES + len(ids) * E1155B_WORD_BYTES
	data_pos := amounts_pos + E1155B_WORD_BYTES + len(amounts) * E1155B_WORD_BYTES

	nft_wire_write_address(out, params_start, from)
	nft_wire_write_address(out, params_start + E1155B_WORD_BYTES, to)
	nft_wire_write_u64(out, params_start + 2 * E1155B_WORD_BYTES, u64(ids_pos - params_start))
	nft_wire_write_u64(out, params_start + 3 * E1155B_WORD_BYTES, u64(amounts_pos - params_start))
	nft_wire_write_u64(out, params_start + 4 * E1155B_WORD_BYTES, u64(data_pos - params_start))

	nft_wire_write_u64(out, ids_pos, u64(len(ids)))
	for id, i in ids {
		nft_wire_write_u256(out, ids_pos + E1155B_WORD_BYTES + i * E1155B_WORD_BYTES, id)
	}
	nft_wire_write_u64(out, amounts_pos, u64(len(amounts)))
	for amount, i in amounts {
		nft_wire_write_u256(out, amounts_pos + E1155B_WORD_BYTES + i * E1155B_WORD_BYTES, amount)
	}
	nft_wire_write_u64(out, data_pos, u64(len(data)))
	data_start := data_pos + E1155B_WORD_BYTES
	if len(data) > 0 {
		copy(out[data_start:data_start + len(data)], data)
	}
	for i in data_start + len(data) ..< total {
		out[i] = 0
	}
	return out, nil
}

// erc1155_set_approval_for_all_calldata_buf writes canonical
// setApprovalForAll(address,bool) calldata into dst.
@(require_results)
erc1155_set_approval_for_all_calldata_buf :: proc(
	operator: types.Address,
	approved: bool,
	dst: []u8,
) -> ([]u8, Error) {
	if len(dst) < E1155B_FIXED_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:E1155B_FIXED_CALLDATA_BYTES]
	out[0] = E1155B_SET_APPROVAL_FOR_ALL_SELECTOR[0]
	out[1] = E1155B_SET_APPROVAL_FOR_ALL_SELECTOR[1]
	out[2] = E1155B_SET_APPROVAL_FOR_ALL_SELECTOR[2]
	out[3] = E1155B_SET_APPROVAL_FOR_ALL_SELECTOR[3]
	nft_wire_write_address(out, 4, operator)
	nft_wire_write_bool(out, 4 + E1155B_WORD_BYTES, approved)
	return out, nil
}

// erc1155_is_approved_for_all_calldata_buf writes canonical
// isApprovedForAll(address,address) calldata into dst.
@(require_results)
erc1155_is_approved_for_all_calldata_buf :: proc(
	owner: types.Address,
	operator: types.Address,
	dst: []u8,
) -> ([]u8, Error) {
	if len(dst) < E1155B_FIXED_CALLDATA_BYTES {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	out := dst[:E1155B_FIXED_CALLDATA_BYTES]
	out[0] = E1155B_IS_APPROVED_FOR_ALL_SELECTOR[0]
	out[1] = E1155B_IS_APPROVED_FOR_ALL_SELECTOR[1]
	out[2] = E1155B_IS_APPROVED_FOR_ALL_SELECTOR[2]
	out[3] = E1155B_IS_APPROVED_FOR_ALL_SELECTOR[3]
	nft_wire_write_address(out, 4, owner)
	nft_wire_write_address(out, 4 + E1155B_WORD_BYTES, operator)
	return out, nil
}

// erc1155_decode_is_approved_for_all strictly decodes the isApprovedForAll result.
@(require_results)
erc1155_decode_is_approved_for_all :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (bool, Error) {
	_ = allocator
	return nft_wire_decode_bool_word(data)
}
