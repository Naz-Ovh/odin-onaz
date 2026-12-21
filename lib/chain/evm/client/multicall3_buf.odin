package client

import abi "onaz:chain/evm/abi"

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

// mcbuf_round_padded returns n rounded up to a 32-byte word, rejecting any
// value above limit or overflow before returning.
@(private, require_results)
mcbuf_round_padded :: proc(n, limit: u64) -> (u64, Error) {
	if n > limit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	rem := n % u64(MCBUF_WORD_BYTES)
	if rem == 0 {
		return n, nil
	}
	extra := u64(MCBUF_WORD_BYTES) - rem
	if extra > limit - n {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return n + extra, nil
}

// mcbuf_layout computes the exact aggregate3 calldata size under a caller
// supplied maximum-size bound. The bound is a parameter so 32-bit and
// arithmetic overflow paths are directly testable.
@(private, require_results)
mcbuf_layout :: proc(calls: []Multicall3_Call, limit: int) -> (int, Error) {
	if limit < 0 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	ulimit := u64(limit)
	// 4-byte selector, one top-level offset word, one array length word.
	base := u64(4 + MCBUF_WORD_BYTES + MCBUF_WORD_BYTES)
	if base > ulimit {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	count := u64(len(calls))
	head_budget := ulimit - base
	if count > head_budget / u64(MCBUF_WORD_BYTES) {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	total := base + count * u64(MCBUF_WORD_BYTES)
	for call in calls {
		padded, perr := mcbuf_round_padded(u64(len(call.call_data)), ulimit)
		if perr != nil {
			return 0, perr
		}
		after_head := ulimit - total
		overhead := u64(MCBUF_CALL_OVERHEAD_BYTES)
		if overhead > after_head {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		remaining := after_head - overhead
		if padded > remaining {
			return 0, Error(abi.Error.Out_Of_Range)
		}
		total += overhead + padded
	}
	return int(total), nil
}

// multicall3_aggregate3_required_bytes returns the exact calldata size needed
// by multicall3_aggregate3_calldata_buf. Any overflowing layout returns
// abi.Error.Out_Of_Range instead of wrapping.
@(require_results)
multicall3_aggregate3_required_bytes :: proc(calls: []Multicall3_Call) -> (int, Error) {
	return mcbuf_layout(calls, max(int))
}

// mcbuf_ranges_overlap reports whether two non-empty byte ranges alias.
@(private, require_results)
mcbuf_ranges_overlap :: proc(a: rawptr, a_len: int, b: rawptr, b_len: int) -> bool {
	if a == nil || b == nil || a_len <= 0 || b_len <= 0 {
		return false
	}
	ap := uintptr(a)
	bp := uintptr(b)
	al := uintptr(a_len)
	bl := uintptr(b_len)
	if ap <= bp {
		return bp - ap < al
	}
	return ap - bp < bl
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
	if mcbuf_ranges_overlap(raw_data(calls), call_bytes, raw_data(dst), len(dst)) {
		return true
	}
	for call in calls {
		if mcbuf_ranges_overlap(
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

// mcbuf_write_u64 writes a 64-bit value into its 32-byte big-endian ABI word.
// The caller has already validated dst bounds for the full word.
@(private)
mcbuf_write_u64 :: proc(dst: []u8, pos: int, value: u64) {
	for i in 0 ..< 24 {
		dst[pos + i] = 0
	}
	v := value
	for i in 0 ..< 8 {
		dst[pos + 31 - i] = u8(v & 0xff)
		v >>= 8
	}
}

// mcbuf_zero clears a validated slice range.
@(private)
mcbuf_zero :: proc(dst: []u8, pos, count: int) {
	for i in 0 ..< count {
		dst[pos + i] = 0
	}
}

// multicall3_aggregate3_calldata_buf writes aggregate3((address,bool,bytes)[])
// calldata into dst and returns the written prefix. The destination may not
// alias any call descriptor or borrowed call_data. All sizing and aliasing
// checks happen before the first write; errors leave dst untouched.
@(require_results)
multicall3_aggregate3_calldata_buf :: proc(
	calls: []Multicall3_Call,
	dst: []u8,
) -> ([]u8, Error) {
	total, lerr := mcbuf_layout(calls, max(int))
	if lerr != nil {
		return nil, lerr
	}
	if len(dst) < total {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	if mcbuf_calls_alias_dst(calls, dst) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	out := dst[:total]
	out[0] = MCBUF_SELECTOR[0]
	out[1] = MCBUF_SELECTOR[1]
	out[2] = MCBUF_SELECTOR[2]
	out[3] = MCBUF_SELECTOR[3]

	// Top-level offset is 32 bytes (one head word); the array tail starts at
	// calldata byte 36, its length word, then the element offset head at 68.
	mcbuf_write_u64(out, 4, u64(MCBUF_WORD_BYTES))
	array_len_pos := 4 + MCBUF_WORD_BYTES
	mcbuf_write_u64(out, array_len_pos, u64(len(calls)))
	elems_base := array_len_pos + MCBUF_WORD_BYTES
	offset := len(calls) * MCBUF_WORD_BYTES
	for call, i in calls {
		mcbuf_write_u64(out, elems_base + i * MCBUF_WORD_BYTES, u64(offset))
		tuple_pos := elems_base + offset
		// address is left-padded to 32 bytes.
		mcbuf_zero(out, tuple_pos, 12)
		target := call.target
		copy(out[tuple_pos + 12:tuple_pos + 32], target[:])
		// bool is the final byte of its word.
		mcbuf_zero(out, tuple_pos + 32, 32)
		out[tuple_pos + 63] = 1 if call.allow_failure else 0
		// bytes offset is relative to the tuple start after its 3 head words.
		mcbuf_write_u64(out, tuple_pos + 64, u64(MCBUF_CALL_HEAD_BYTES))
		mcbuf_write_u64(out, tuple_pos + MCBUF_CALL_HEAD_BYTES, u64(len(call.call_data)))
		data_pos := tuple_pos + MCBUF_CALL_OVERHEAD_BYTES
		copy(out[data_pos:data_pos + len(call.call_data)], call.call_data)
		padded := len(call.call_data)
		if rem := len(call.call_data) % MCBUF_WORD_BYTES; rem != 0 {
			padded += MCBUF_WORD_BYTES - rem
		}
		mcbuf_zero(out, data_pos + len(call.call_data), padded - len(call.call_data))
		offset += MCBUF_CALL_OVERHEAD_BYTES + padded
	}
	return out, nil
}

// mcbuf_word_u64 decodes a word whose upper 24 bytes must be zero.
@(private, require_results)
mcbuf_word_u64 :: proc(word: [32]u8) -> (u64, bool) {
	for i in 0 ..< 24 {
		if word[i] != 0 {
			return 0, false
		}
	}
	value: u64
	for i in 24 ..< 32 {
		value = (value << 8) | u64(word[i])
	}
	return value, true
}

// mcbuf_read_word reads one bounded 32-byte word.
@(private, require_results)
mcbuf_read_word :: proc(data: []u8, pos: int) -> (word: [32]u8, ok: bool) {
	if pos < 0 || pos > len(data) || len(data) - pos < MCBUF_WORD_BYTES {
		return word, false
	}
	copy(word[:], data[pos:pos + MCBUF_WORD_BYTES])
	return word, true
}

// mcbuf_validate_result_header validates the top offset, array length and
// expected count, then returns the elements base and initial tuple cursor.
@(private, require_results)
mcbuf_validate_result_header :: proc(
	data: []u8,
	expected_count: int,
) -> (count: int, elems_base: int, cursor: int, err: Error) {
	if expected_count < 0 {
		return 0, 0, 0, Error(Client_Error.Invalid_Params)
	}
	if len(data) < MCBUF_WORD_BYTES + MCBUF_WORD_BYTES {
		return 0, 0, 0, Error(abi.Error.Input_Too_Short)
	}
	top_word, top_ok := mcbuf_read_word(data, 0)
	if !top_ok {
		return 0, 0, 0, Error(abi.Error.Input_Too_Short)
	}
	top_offset, top_num_ok := mcbuf_word_u64(top_word)
	if !top_num_ok || top_offset != u64(MCBUF_WORD_BYTES) {
		return 0, 0, 0, Error(abi.Error.Invalid_Offset)
	}
	array_pos := MCBUF_WORD_BYTES
	count_word, count_ok := mcbuf_read_word(data, array_pos)
	if !count_ok {
		return 0, 0, 0, Error(abi.Error.Input_Too_Short)
	}
	count64, count_num_ok := mcbuf_word_u64(count_word)
	if !count_num_ok || count64 > u64(max(int)) {
		return 0, 0, 0, Error(abi.Error.Invalid_Length)
	}
	elems_base = array_pos + MCBUF_WORD_BYTES
	head_remaining := u64(len(data) - elems_base)
	if count64 > head_remaining / u64(MCBUF_WORD_BYTES) {
		return 0, 0, 0, Error(abi.Error.Input_Too_Short)
	}
	count = int(count64)
	if count != expected_count {
		return 0, 0, 0, Error(abi.Error.Invalid_Length)
	}
	return count, elems_base, count * MCBUF_WORD_BYTES, nil
}

// mcbuf_validate_result_tuple validates one canonical (bool,bytes) tuple at
// tuple_pos and returns the byte index immediately after its padded payload.
@(private, require_results)
mcbuf_validate_result_tuple :: proc(data: []u8, tuple_pos: int) -> (int, Error) {
	if tuple_pos < 0 || tuple_pos > len(data) ||
		len(data) - tuple_pos < MCBUF_RESULT_HEAD_BYTES {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	bool_word, bool_ok := mcbuf_read_word(data, tuple_pos)
	if !bool_ok {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	for i in 0 ..< 31 {
		if bool_word[i] != 0 {
			return 0, Error(abi.Error.Invalid_Padding)
		}
	}
	if bool_word[31] > 1 {
		return 0, Error(abi.Error.Invalid_Bool)
	}
	bytes_off_word, boff_ok := mcbuf_read_word(data, tuple_pos + MCBUF_WORD_BYTES)
	if !boff_ok {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	bytes_off, boff_num_ok := mcbuf_word_u64(bytes_off_word)
	if !boff_num_ok || bytes_off != u64(MCBUF_RESULT_HEAD_BYTES) {
		return 0, Error(abi.Error.Invalid_Offset)
	}
	if len(data) - tuple_pos < MCBUF_RESULT_OVERHEAD_BYTES {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	len_word, len_ok := mcbuf_read_word(data, tuple_pos + MCBUF_RESULT_HEAD_BYTES)
	if !len_ok {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	len64, len_num_ok := mcbuf_word_u64(len_word)
	if !len_num_ok || len64 > u64(max(int)) {
		return 0, Error(abi.Error.Invalid_Length)
	}
	data_start := tuple_pos + MCBUF_RESULT_OVERHEAD_BYTES
	remaining := u64(len(data) - data_start)
	if len64 > remaining {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	padded64, pad_ok := mcbuf_round_padded(len64, remaining)
	if pad_ok != nil {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	len_int := int(len64)
	padded_int := int(padded64)
	for i in len_int ..< padded_int {
		if data[data_start + i] != 0 {
			return 0, Error(abi.Error.Invalid_Padding)
		}
	}
	return data_start + padded_int, nil
}

// mcbuf_validate_result validates the complete canonical (bool,bytes)[]
// encoding before any output metadata is written. It rejects gaps, overlaps,
// unaligned or truncated offsets, invalid bool/address padding, nonzero byte
// padding and trailing bytes.
@(private, require_results)
mcbuf_validate_result :: proc(data: []u8, expected_count: int) -> (int, Error) {
	count, elems_base, cursor, herr := mcbuf_validate_result_header(data, expected_count)
	if herr != nil {
		return 0, herr
	}
	for i in 0 ..< count {
		offset_word, off_ok := mcbuf_read_word(data, elems_base + i * MCBUF_WORD_BYTES)
		if !off_ok {
			return 0, Error(abi.Error.Input_Too_Short)
		}
		offset64, num_ok := mcbuf_word_u64(offset_word)
		if !num_ok || offset64 != u64(cursor) || cursor > len(data) - elems_base {
			return 0, Error(abi.Error.Invalid_Offset)
		}
		next_end, terr := mcbuf_validate_result_tuple(data, elems_base + cursor)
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
		if mcbuf_ranges_overlap(raw_data(data), len(data), raw_data(dst), write_bytes) {
			return nil, Error(Client_Error.Invalid_Params)
		}
	}
	count, verr := mcbuf_validate_result(data, expected_results)
	if verr != nil {
		return nil, verr
	}
	if count != expected_results {
		return nil, Error(abi.Error.Invalid_Length)
	}
	elems_base := MCBUF_WORD_BYTES + MCBUF_WORD_BYTES
	cursor := count * MCBUF_WORD_BYTES
	for i in 0 ..< count {
		// Full validation proved the canonical tuple layout and offset cursor;
		// slice bounds checks below cover the bool and low 8 length bytes.
		tuple_pos := elems_base + cursor
		bool_bytes := data[tuple_pos + MCBUF_WORD_BYTES - 1:tuple_pos + MCBUF_WORD_BYTES]
		len_pos := tuple_pos + MCBUF_RESULT_HEAD_BYTES + 24
		len_bytes := data[len_pos:len_pos + 8]
		length: u64
		for b in len_bytes {
			length = (length << 8) | u64(b)
		}
		len_int := int(length)
		data_start := tuple_pos + MCBUF_RESULT_OVERHEAD_BYTES
		dst[i] = Multicall3_Result_View{
			success     = bool_bytes[0] == 1,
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
