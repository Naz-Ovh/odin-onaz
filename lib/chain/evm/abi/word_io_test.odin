package abi

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

// Word reader/writer unit tests, a hand-written dynamic (address,uint256,bytes)[]
// codec on the word API, and differential tests against the Abi_Value path.

Word_Test_Item :: struct {
	target:  types.Address,
	amount:  types.U256,
	payload: []u8,
}

@(private)
wi_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private)
wi_addr :: proc(b: u8) -> types.Address {
	a: types.Address
	for i in 0 ..< len(a) {
		a[i] = b + u8(i)
	}
	return a
}

@(private)
wi_fill_words :: proc(buf: []u8) {
	for &b in buf {
		b = 0
	}
}

@(private)
wi_item_span :: proc(payload_len: int) -> (span: int, err: Error) {
	bytes_span := word_bytes_span(payload_len) or_return
	return word_add_len(3 * WORD_BYTES, bytes_span)
}

// wi_tuple_encode writes encode_params data for one (address,uint256,bytes)[]
// parameter directly through the word writer.
@(require_results)
wi_tuple_encode :: proc(items: []Word_Test_Item, dst: []u8) -> (out: []u8, err: Error) {
	total := 2 * WORD_BYTES
	for item in items {
		total = word_add_len(total, WORD_BYTES) or_return
		span := wi_item_span(len(item.payload)) or_return
		total = word_add_len(total, span) or_return
	}
	w := word_writer_init(dst, total) or_return
	word_put_u64(&w, WORD_BYTES)
	word_put_u64(&w, u64(len(items)))
	offset := len(items) * WORD_BYTES
	for item in items {
		span := wi_item_span(len(item.payload)) or_return
		word_put_u64(&w, u64(offset))
		offset += span
	}
	for item in items {
		word_put_address(&w, item.target)
		word_put_u256(&w, item.amount)
		word_put_u64(&w, u64(3 * WORD_BYTES))
		word_put_bytes(&w, item.payload)
	}
	return word_writer_done(&w)
}

// wi_tuple_decode decodes one (address,uint256,bytes)[] parameter into out
// using only borrowed word readers.
@(require_results)
wi_tuple_decode :: proc(data: []u8, out: []Word_Test_Item) -> (count: int, err: Error) {
	r := word_reader_init(data)
	if need_err := word_reader_need(&r, WORD_BYTES); need_err != .None {
		return 0, need_err
	}
	target := word_reader_offset(&r, WORD_BYTES) or_return
	arr := word_reader_at(data, 0, target)
	n := word_reader_array_len(&arr, 1, true) or_return
	if n > len(out) {
		return 0, .Buffer_Too_Small
	}
	head_end := arr.pos + n * WORD_BYTES
	for i in 0 ..< n {
		elem_start := word_reader_offset(&arr, head_end) or_return
		item_r := word_reader_at(data, elem_start, elem_start)
		if need_err := word_reader_need(&item_r, 3 * WORD_BYTES); need_err != .None {
			return 0, need_err
		}
		addr := word_reader_address(&item_r) or_return
		amount := word_reader_uint(&item_r, 256) or_return
		bytes_pos := word_reader_offset(&item_r, elem_start + 3 * WORD_BYTES) or_return
		bt := word_reader_at(data, elem_start, bytes_pos)
		payload := word_reader_bytes(&bt) or_return
		out[i] = Word_Test_Item{target = addr, amount = amount, payload = payload}
	}
	return n, nil
}

@(private, require_results)
wi_ref_encode :: proc(
	typ: Abi_Type,
	items: []Word_Test_Item,
	allocator: runtime.Allocator,
) -> (out: []u8, err: Error) {
	fields := make([][3]Abi_Value, len(items), allocator)
	tuples := make([]Abi_Value, len(items), allocator)
	if len(items) > 0 && (fields == nil || tuples == nil) {
		delete(fields, allocator)
		delete(tuples, allocator)
		return nil, .Alloc_Failed
	}
	for item, i in items {
		fields[i] = [3]Abi_Value{
			Val_Address{value = item.target},
			Val_Uint{value = item.amount},
			Val_Bytes{data = item.payload},
		}
		tuples[i] = Val_Tuple{fields = fields[i][:]}
	}
	types_arr := [1]Abi_Type{typ}
	values := [1]Abi_Value{Val_Array{items = tuples}}
	out, err = encode_params(types_arr[:], values[:], allocator)
	delete(fields, allocator)
	delete(tuples, allocator)
	return out, err
}

@(private)
wi_decode_string :: proc(data: []u8) -> (out: string, err: Error) {
	r := word_reader_init(data)
	offset := word_reader_offset(&r, WORD_BYTES) or_return
	tail := word_reader_at(data, offset, offset)
	return word_reader_string(&tail)
}

@(private)
wi_expect_uint_parity :: proc(t: ^testing.T, data: []u8, bits: u16) {
	types_arr := [1]Abi_Type{Type_Uint{bits = bits}}
	old, old_err := decode_params(types_arr[:], data, context.allocator)
	r := word_reader_init(data)
	v, derr := word_reader_uint(&r, bits)
	testing.expect_value(t, derr, old_err)
	if old_err != .None {
		return
	}
	defer values_destroy(old, context.allocator)
	ov, ok := old[0].(Val_Uint)
	testing.expect(t, ok)
	if ok {
		testing.expect(t, types.u256_eq(v, ov.value))
	}
}

@(private)
wi_expect_address_parity :: proc(t: ^testing.T, data: []u8) {
	types_arr := [1]Abi_Type{Type_Address{}}
	old, old_err := decode_params(types_arr[:], data, context.allocator)
	r := word_reader_init(data)
	v, derr := word_reader_address(&r)
	testing.expect_value(t, derr, old_err)
	if old_err != .None {
		return
	}
	defer values_destroy(old, context.allocator)
	ov, ok := old[0].(Val_Address)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, v, ov.value)
	}
}

@(private)
wi_expect_string_parity :: proc(t: ^testing.T, data: []u8) {
	types_arr := [1]Abi_Type{Type_String{}}
	old, old_err := decode_params(types_arr[:], data, context.allocator)
	v, derr := wi_decode_string(data)
	testing.expect_value(t, derr, old_err)
	if old_err != .None {
		return
	}
	defer values_destroy(old, context.allocator)
	ov, ok := old[0].(Val_String)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, v, ov.value)
	}
}

@(private)
wi_expect_tuple_decode_parity :: proc(t: ^testing.T, typ: Abi_Type, data: []u8) {
	types_arr := [1]Abi_Type{typ}
	old, old_err := decode_params(types_arr[:], data, context.allocator)
	out: [128]Word_Test_Item
	n, derr := wi_tuple_decode(data, out[:])
	testing.expect_value(t, derr, old_err)
	if old_err != .None {
		return
	}
	defer values_destroy(old, context.allocator)
	testing.expect_value(t, len(old), 1)
	if len(old) != 1 {
		return
	}
	arr, ok := old[0].(Val_Array)
	testing.expect(t, ok)
	if !ok {
		return
	}
	testing.expect_value(t, n, len(arr.items))
	limit := min(n, len(arr.items))
	for i in 0 ..< limit {
		tup, tok := arr.items[i].(Val_Tuple)
		testing.expect(t, tok && len(tup.fields) == 3)
		if !tok || len(tup.fields) != 3 {
			break
		}
		addr, aok := tup.fields[0].(Val_Address)
		amt, uok := tup.fields[1].(Val_Uint)
		pay, bok := tup.fields[2].(Val_Bytes)
		testing.expect(t, aok && uok && bok)
		item := out[i]
		testing.expect_value(t, item.target, addr.value)
		testing.expect(t, types.u256_eq(item.amount, amt.value))
		testing.expect_value(t, len(item.payload), len(pay.data))
		for j in 0 ..< min(len(item.payload), len(pay.data)) {
			testing.expect_value(t, item.payload[j], pay.data[j])
		}
	}
}

@(private)
wi_mutate :: proc(src: []u8, dst: []u8, rng: ^u64) -> []u8 {
	n := len(src)
	copy(dst[:n], src)
	if n == 0 {
		return dst[:0]
	}
	switch wi_next(rng) % 5 {
	case 0:
		cut := int(wi_next(rng) % u64(n + 1))
		return dst[:cut]
	case 1:
		idx := int(wi_next(rng) % u64(n))
		dst[idx] ~= u8(wi_next(rng) % 255 + 1)
	case 2:
		idx := int(wi_next(rng) % u64(n))
		dst[idx] = 0xFF
	case 3:
		idx := int(wi_next(rng) % u64(n))
		dst[idx] = 0
	case 4:
		idx := int(wi_next(rng) % u64(n))
		end := min(n, idx + int(wi_next(rng) % 8 + 1))
		for i in idx ..< end {
			dst[i] = 0x5A
		}
	}
	return dst
}

@(test)
test_word_writer_static_matches_abi :: proc(t: ^testing.T) {
	sel := function_selector("transfer(address,uint256)")
	buf: [68]u8
	wi_fill_words(buf[:])
	w, werr := word_writer_init(buf[:], 68)
	testing.expect_value(t, werr, Error.None)
	if werr != .None {
		return
	}
	to := wi_addr(0x11)
	amount := types.u256_from_u64(0x1234_5678_9abc)
	word_put_selector(&w, sel)
	word_put_address(&w, to)
	word_put_u256(&w, amount)
	out, derr := word_writer_done(&w)
	testing.expect_value(t, derr, Error.None)
	if derr != .None {
		return
	}
	old, old_err := encode_call_selector(
		sel,
		[]Abi_Type{Type_Address{}, Type_Uint{bits = 256}},
		[]Abi_Value{Val_Address{value = to}, Val_Uint{value = amount}},
		context.allocator,
	)
	testing.expect_value(t, old_err, Error.None)
	if old_err == .None {
		defer delete(old, context.allocator)
		testing.expect_value(t, len(out), len(old))
		for i in 0 ..< min(len(out), len(old)) {
			testing.expect_value(t, out[i], old[i])
		}
	}
}

@(test)
test_word_writer_bounds_and_atomicity :: proc(t: ^testing.T) {
	sentinel: [70]u8
	for i in 0 ..< len(sentinel) {
		sentinel[i] = 0xA5
	}
	_, err_short := word_writer_init(sentinel[:67], 68)
	testing.expect_value(t, err_short, Error.Buffer_Too_Small)
	for i in 0 ..< len(sentinel) {
		testing.expect_value(t, sentinel[i], u8(0xA5))
	}
	_, err_neg := word_writer_init(sentinel[:], -1)
	testing.expect_value(t, err_neg, Error.Out_Of_Range)
	w, werr := word_writer_init(sentinel[:], 4)
	testing.expect_value(t, werr, Error.None)
	if werr != .None {
		return
	}
	word_put_selector(&w, [4]u8{1, 2, 3, 4})
	for i in 4 ..< len(sentinel) {
		testing.expect_value(t, sentinel[i], u8(0xA5))
	}
	_, done_err := word_writer_done(&w)
	testing.expect_value(t, done_err, Error.None)
	empty, empty_err := word_padded_len(-1)
	testing.expect_value(t, empty, 0)
	testing.expect_value(t, empty_err, Error.Out_Of_Range)
	_, over := word_add_len(max(int), 1)
	testing.expect_value(t, over, Error.Out_Of_Range)
	span, span_err := word_bytes_span(33)
	testing.expect_value(t, span_err, Error.None)
	testing.expect_value(t, span, 96)
	_ = empty
}

@(test)
test_word_reader_uint_address_string_differential :: proc(t: ^testing.T) {
	rng: u64 = 0x1234_5678_9abc_def0
	word_valid := make([]u8, 32)
	defer delete(word_valid)
	for pattern in 0 ..< 4 {
		wi_fill_words(word_valid)
		word_valid[31] = u8(pattern)
		if pattern == 3 {
			word_valid[0] = 0x80
		}
		wi_expect_uint_parity(t, word_valid[:], 256)
		wi_expect_uint_parity(t, word_valid[:], 8)
		wi_expect_address_parity(t, word_valid[:])
		for _ in 0 ..< 16 {
			mut := make([]u8, len(word_valid))
			defer delete(mut)
			copy(mut, word_valid)
			idx := int(wi_next(&rng) % u64(len(mut)))
			mut[idx] = u8(wi_next(&rng))
			wi_expect_uint_parity(t, mut, 256)
			wi_expect_uint_parity(t, mut, 8)
			wi_expect_address_parity(t, mut)
			wi_expect_uint_parity(t, mut[:int(wi_next(&rng) % 33)], 8)
		}
	}
	// Non-canonical uint8 high bytes and address dirty top bytes.
	dirty_u8 := make([]u8, 32)
	defer delete(dirty_u8)
	dirty_u8[30] = 1
	wi_expect_uint_parity(t, dirty_u8, 8)
	dirty_addr := make([]u8, 32)
	defer delete(dirty_addr)
	dirty_addr[0] = 1
	wi_expect_address_parity(t, dirty_addr)
}

@(test)
test_word_reader_uint_widths_differential :: proc(t: ^testing.T) {
	buf: [32]u8
	for bits := u16(8); bits <= 256; bits += 8 {
		wi_fill_words(buf[:])
		wi_expect_uint_parity(t, buf[:], bits)
		// Max value for the width: low bits/8 bytes set to 0xff.
		n := int(bits) / 8
		for i := 0; i < n; i += 1 {
			buf[31 - i] = 0xFF
		}
		wi_expect_uint_parity(t, buf[:], bits)
		// Dirty high byte at byte 0 and just before the allowed low range.
		buf[0] = 0x80
		wi_expect_uint_parity(t, buf[:], bits)
		wi_fill_words(buf[:])
		if bits < 256 {
			buf[32 - n - 1] = 0x01
			wi_expect_uint_parity(t, buf[:], bits)
		}
	}
}

@(test)
test_word_reader_string_differential :: proc(t: ^testing.T) {
	strs := [?]string{"", "a", "dave", "01234567890123456789012345678901", "012345678901234567890123456789012"}
	types_arr := [1]Abi_Type{Type_String{}}
	for s in strs {
		vals := [1]Abi_Value{Val_String{value = s}}
		data, eerr := encode_params(types_arr[:], vals[:], context.allocator)
		testing.expect_value(t, eerr, Error.None)
		if eerr != .None {
			continue
		}
		defer delete(data, context.allocator)
		wi_expect_string_parity(t, data)
		mut := make([]u8, len(data))
		defer delete(mut)
		rng: u64 = 0x9E37_79B9_7F4A_7C15 + u64(len(s))
		for _ in 0 ..< 24 {
			copy(mut, data)
			idx := int(wi_next(&rng) % u64(len(mut)))
			mut[idx] = u8(wi_next(&rng))
			wi_expect_string_parity(t, mut)
		}
	}
}

@(test)
test_word_tuple_array_proof :: proc(t: ^testing.T) {
	typ, terr := parse_type("(address,uint256,bytes)[]", context.allocator)
	testing.expect_value(t, terr, Error.None)
	if terr != .None {
		return
	}
	defer type_destroy(&typ, context.allocator)

	payload_a := []u8{0x01}
	payload_b := make([]u8, 32)
	payload_c := make([]u8, 33)
	payload_d := make([]u8, 70)
	defer delete(payload_b)
	defer delete(payload_c)
	defer delete(payload_d)
	for i in 0 ..< len(payload_b) {
		payload_b[i] = u8(i + 1)
	}
	for i in 0 ..< len(payload_c) {
		payload_c[i] = u8(i + 2)
	}
	for i in 0 ..< len(payload_d) {
		payload_d[i] = u8(i + 3)
	}
	fixtures := [4][]Word_Test_Item{
		nil,
		{{target = wi_addr(1), amount = types.u256_from_u64(7), payload = nil}},
		{
			{target = wi_addr(2), amount = types.u256_from_u64(1), payload = payload_a},
			{target = wi_addr(3), amount = types.u256_from_u64(2), payload = payload_b},
		},
		{
			{target = wi_addr(4), amount = types.u256_from_u64(3), payload = payload_c},
			{target = wi_addr(5), amount = types.u256_from_u64(4), payload = payload_d},
			{target = wi_addr(6), amount = types.u256_from_u64(5), payload = nil},
		},
	}
	for items in fixtures {
		ref, rerr := wi_ref_encode(typ, items, context.allocator)
		testing.expect_value(t, rerr, Error.None)
		if rerr != .None {
			continue
		}
		defer delete(ref, context.allocator)
		out_buf := make([]u8, len(ref) + 16)
		defer delete(out_buf)
		for &b in out_buf {
			b = 0xA5
		}
		enc, eerr := wi_tuple_encode(items, out_buf)
		testing.expect_value(t, eerr, Error.None)
		if eerr == .None {
			testing.expect_value(t, len(enc), len(ref))
			for i in 0 ..< min(len(enc), len(ref)) {
				testing.expect_value(t, enc[i], ref[i])
			}
			for i in len(enc) ..< len(out_buf) {
				testing.expect_value(t, out_buf[i], u8(0xA5))
			}
		}
		wi_expect_tuple_decode_parity(t, typ, ref)
		mut := make([]u8, len(ref))
		defer delete(mut)
		rng: u64 = 0xD1B5_4A32_D192_ED03 + u64(len(items))
		for _ in 0 ..< 64 {
			data := wi_mutate(ref, mut, &rng)
			wi_expect_tuple_decode_parity(t, typ, data)
		}
		// Trailing bytes are accepted, matching decode_params.
		trailing := make([]u8, len(ref) + 3)
		defer delete(trailing)
		copy(trailing, ref)
		trailing[len(ref)] = 0xAA
		trailing[len(ref) + 1] = 0xBB
		trailing[len(ref) + 2] = 0xCC
		wi_expect_tuple_decode_parity(t, typ, trailing)
	}
	// No allocation for direct buffer encode/decode with static stack storage.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	old_allocator := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	items := []Word_Test_Item{
		{target = wi_addr(7), amount = types.u256_from_u64(9), payload = payload_c},
	}
	stack_buf: [512]u8
	stack_out: [8]Word_Test_Item
	enc, eerr := wi_tuple_encode(items, stack_buf[:])
	testing.expect_value(t, eerr, Error.None)
	if eerr == .None {
		n, derr := wi_tuple_decode(enc, stack_out[:])
		testing.expect_value(t, derr, Error.None)
		testing.expect_value(t, n, 1)
	}
	context.allocator = old_allocator
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	mem.tracking_allocator_destroy(&track)
}
