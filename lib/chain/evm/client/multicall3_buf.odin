package client

import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Checked, allocation-free Multicall3 aggregate3 wire helpers.
//
// The caller-buffer encoder and borrowed result decoder match the canonical
// encoding produced by abi.encode_call and strictly reject non-canonical or
// overlapping ABI layouts. Neither helper allocates, and failed calls do not
// modify dst.

Multicall3_Result_View :: struct {
	success:     bool,
	return_data: []u8,
}

@(private)
MCBUF_SELECTOR :: [4]u8{0x82, 0xad, 0x56, 0xcb}

@(private)
MCBUF_WORD_BYTES :: 32

@(private)
MCBUF_CALL_HEAD_BYTES :: 96

@(private)
MCBUF_CALL_OVERHEAD_BYTES :: 128

@(private)
MCBUF_RESULT_HEAD_BYTES :: 64

@(private)
MCBUF_RESULT_OVERHEAD_BYTES :: 96

// mcbuf_layout computes the exact aggregate3 calldata size under a caller
// supplied maximum-size bound. The bound is a parameter so 32-bit and
// arithmetic overflow paths are directly testable.
@(private, require_results)
mcbuf_layout :: proc(calls: []Multicall3_Call, limit: int) -> (int, Error) {
	if limit < 0 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	base := 4 + MCBUF_WORD_BYTES + MCBUF_WORD_BYTES
	if base > limit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	if len(calls) > (limit - base) / MCBUF_WORD_BYTES {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	total := base + len(calls) * MCBUF_WORD_BYTES
	for call in calls {
		padded, perr := abi.word_padded_len(len(call.call_data))
		if perr != .None {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		span, serr := abi.word_add_len(MCBUF_CALL_OVERHEAD_BYTES, padded)
		if serr != .None {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		next, nerr := abi.word_add_len(total, span)
		if nerr != .None || next > limit {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		total = next
	}
	return total, nil
}

// multicall3_aggregate3_required_bytes returns the exact calldata size needed
// by multicall3_aggregate3_calldata_buf. Any overflowing layout returns
// abi.Error.Out_Of_Range instead of wrapping.
@(require_results)
multicall3_aggregate3_required_bytes :: proc(calls: []Multicall3_Call) -> (int, Error) {
	return mcbuf_layout(calls, max(int))
}

// mcbuf_calls_alias_dst checks both the call descriptors and every borrowed
// calldata slice because a write could otherwise corrupt an input mid-encode.
@(private, require_results)
mcbuf_calls_alias_dst :: proc(calls: []Multicall3_Call, dst: []u8) -> bool {
	if len(calls) == 0 || len(dst) == 0 {
		return false
	}
	if u64(len(calls)) > u64(max(int)) / u64(size_of(Multicall3_Call)) {
		return true
	}
	call_bytes := len(calls) * size_of(Multicall3_Call)
	if nft_wire_ranges_overlap(raw_data(calls), call_bytes, raw_data(dst), len(dst)) {
		return true
	}
	for call in calls {
		if nft_wire_ranges_overlap(
			raw_data(call.call_data),
			len(call.call_data),
			raw_data(dst),
			len(dst),
		) {
			return true
		}
	}
	return false
}

// multicall3_aggregate3_calldata_buf writes aggregate3((address,bool,bytes)[])
// calldata into dst and returns the written prefix. The destination may not
// alias any call descriptor or borrowed call_data. All sizing and aliasing
// checks happen before the first write; errors leave dst untouched.
@(require_results)
multicall3_aggregate3_calldata_buf :: proc(
	calls: []Multicall3_Call,
	dst: []u8,
) -> (out: []u8, err: Error) {
	total, lerr := mcbuf_layout(calls, max(int))
	if lerr != nil {
		return nil, lerr
	}
	w := abi.word_writer_init(dst, total) or_return
	if mcbuf_calls_alias_dst(calls, dst) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	abi.word_put_selector(&w, MCBUF_SELECTOR)
	abi.word_put_u64(&w, u64(MCBUF_WORD_BYTES))
	abi.word_put_u64(&w, u64(len(calls)))
	offset := len(calls) * MCBUF_WORD_BYTES
	for call in calls {
		abi.word_put_u64(&w, u64(offset))
		span, _ := abi.word_bytes_span(len(call.call_data))
		offset += MCBUF_CALL_OVERHEAD_BYTES - abi.WORD_BYTES + span
	}
	for call in calls {
		abi.word_put_address(&w, call.target)
		abi.word_put_bool(&w, call.allow_failure)
		abi.word_put_u64(&w, u64(MCBUF_CALL_HEAD_BYTES))
		abi.word_put_bytes(&w, call.call_data)
	}
	return e20w_finish(&w)
}

// mcbuf_decode_count validates the top offset and array length word and
// returns the element count.
@(private, require_results)
mcbuf_decode_count :: proc(data: []u8) -> (count: int, err: Error) {
	if len(data) < MCBUF_WORD_BYTES + MCBUF_WORD_BYTES {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	r := abi.word_reader_init(data)
	top_offset, oerr := abi.word_reader_offset(&r, abi.WORD_BYTES)
	if oerr != .None {
		return 0, Error(oerr)
	}
	if top_offset != abi.WORD_BYTES {
		return 0, Error(abi.Error.Invalid_Offset)
	}
	n, nerr := abi.word_reader_array_len(&r, 1, true)
	if nerr != .None {
		return 0, Error(nerr)
	}
	return n, nil
}

// mcbuf_validate_result_tuple validates one canonical (bool,bytes) tuple at
// tuple_pos and returns the byte index immediately after its padded payload.
@(private, require_results)
mcbuf_validate_result_tuple :: proc(data: []u8, tuple_pos: int) -> (int, Error) {
	if tuple_pos < 0 || tuple_pos > len(data) ||
		len(data) - tuple_pos < MCBUF_RESULT_HEAD_BYTES {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	r := abi.word_reader_at(data, tuple_pos, tuple_pos)
	if _, berr := abi.word_reader_bool(&r); berr != .None {
		return 0, Error(berr)
	}
	bytes_off, oerr := abi.word_reader_offset(&r, tuple_pos + MCBUF_RESULT_HEAD_BYTES)
	if oerr != .None {
		return 0, Error(oerr)
	}
	if bytes_off != tuple_pos + MCBUF_RESULT_HEAD_BYTES {
		return 0, Error(abi.Error.Invalid_Offset)
	}
	br := abi.word_reader_at(data, tuple_pos, tuple_pos + MCBUF_RESULT_HEAD_BYTES)
	if _, berr := abi.word_reader_bytes(&br); berr != .None {
		return 0, Error(berr)
	}
	return br.pos, nil
}

// mcbuf_validate_result validates the complete canonical (bool,bytes)[]
// encoding before any output metadata is written. It rejects gaps, overlaps,
// unaligned or truncated offsets, invalid bool/address padding, nonzero byte
// padding and trailing bytes.
@(private, require_results)
mcbuf_validate_result :: proc(data: []u8, expected_count: int) -> (int, Error) {
	if expected_count < 0 {
		return 0, Error(Client_Error.Invalid_Params)
	}
	count, cerr := mcbuf_decode_count(data)
	if cerr != nil {
		return 0, cerr
	}
	if count != expected_count {
		return 0, Error(abi.Error.Invalid_Length)
	}
	elems_base := 2 * MCBUF_WORD_BYTES
	head_end := elems_base + count * MCBUF_WORD_BYTES
	cursor := count * MCBUF_WORD_BYTES
	for i in 0 ..< count {
		off_r := abi.word_reader_at(data, elems_base, elems_base + i * MCBUF_WORD_BYTES)
		target, oerr := abi.word_reader_offset(&off_r, head_end)
		if oerr != .None {
			return 0, Error(oerr)
		}
		if target != elems_base + cursor {
			return 0, Error(abi.Error.Invalid_Offset)
		}
		next_end, terr := mcbuf_validate_result_tuple(data, target)
		if terr != nil {
			return 0, terr
		}
		cursor = next_end - elems_base
	}
	if elems_base + cursor != len(data) {
		return 0, Error(abi.Error.Invalid_Length)
	}
	return count, nil
}

// multicall3_decode_aggregate3_view validates the complete canonical
// (bool,bytes)[] return encoding and fills dst with borrowed views into data.
// expected_results must equal the encoded array length. dst must have room for
// expected_results entries and must not alias data. On any error dst is
// unchanged and nil is returned. The returned views remain valid only while
// data stays alive and unmodified.
@(require_results)
multicall3_decode_aggregate3_view :: proc(
	data: []u8,
	expected_results: int,
	dst: []Multicall3_Result_View,
) -> ([]Multicall3_Result_View, Error) {
	if expected_results < 0 {
		return nil, Error(Client_Error.Invalid_Params)
	}
	if len(dst) < expected_results {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	if expected_results > 0 {
		if u64(expected_results) > u64(max(int)) / u64(size_of(Multicall3_Result_View)) {
			return nil, Error(Client_Error.Invalid_Params)
		}
		write_bytes := expected_results * size_of(Multicall3_Result_View)
		if nft_wire_ranges_overlap(raw_data(data), len(data), raw_data(dst), write_bytes) {
			return nil, Error(Client_Error.Invalid_Params)
		}
	}
	count, verr := mcbuf_validate_result(data, expected_results)
	if verr != nil {
		return nil, verr
	}
	elems_base := 2 * MCBUF_WORD_BYTES
	cursor := count * MCBUF_WORD_BYTES
	for i in 0 ..< count {
		tuple_pos := elems_base + cursor
		success := data[tuple_pos + MCBUF_WORD_BYTES - 1] == 1
		len_reader := abi.word_reader_at(
			data, tuple_pos + MCBUF_RESULT_HEAD_BYTES, tuple_pos + MCBUF_RESULT_HEAD_BYTES,
		)
		len_u256, _ := abi.word_reader_uint(&len_reader, 256)
		len_u64, _ := types.u256_to_u64(len_u256)
		len_int := int(len_u64)
		data_start := tuple_pos + MCBUF_RESULT_OVERHEAD_BYTES
		dst[i] = Multicall3_Result_View{
			success     = success,
			return_data = data[data_start:data_start + len_int],
		}
		// Validation proved len_int fits int and its 32-byte rounded size fits
		// in the remaining data, so this padding addition cannot overflow.
		padded := len_int
		if rem := len_int % MCBUF_WORD_BYTES; rem != 0 {
			padded += MCBUF_WORD_BYTES - rem
		}
		cursor = data_start + padded - elems_base
	}
	return dst[:count], nil
}
