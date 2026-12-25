package abi

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

// Malformed-input and amplification regression coverage for strict ABI
// decoding: zero-width arrays/tuples, offset traps, truncation,
// non-canonical padding, deterministic PRNG mutations, and OOM rollback.

@(private)
r11_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private)
R11_Fail_Alloc_State :: struct {
	backing:   runtime.Allocator,
	remaining: int,
}

@(private)
r11_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^R11_Fail_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if st.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
		st.remaining -= 1
	case .Resize, .Resize_Non_Zeroed:
		if st.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	return st.backing.procedure(
		st.backing.data, mode, size, alignment, old_memory, old_size, location,
	)
}

@(private)
r11_expect_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_decode_zero_width_amplification :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "()[]")
	defer destroy_types_test(param_types)
	data := make([]u8, 64)
	defer delete(data)
	put_word_test(data, 0, 32)
	put_word_test(data, 32, u64(MAX_ZERO_WIDTH_VALUES) + 1)
	decoded, err := decode_params(param_types, data)
	testing.expect_value(t, err, Error.Invalid_Length)
	testing.expect(t, decoded == nil)

	// A huge length with only 64 input bytes must fail before allocation.
	put_word_test(data, 32, 1_000_000)
	decoded2, err2 := decode_params(param_types, data)
	testing.expect_value(t, err2, Error.Invalid_Length)
	testing.expect(t, decoded2 == nil)

	// Nested zero-width fixed arrays expand with zero input bytes.
	nested_types := parse_types_test(t, "()[100][100]")
	defer destroy_types_test(nested_types)
	decoded3, err3 := decode_params(nested_types, nil)
	testing.expect_value(t, err3, Error.Invalid_Length)
	testing.expect(t, decoded3 == nil)

	// Small zero-width arrays remain valid canonical ABI.
	put_word_test(data, 32, 8)
	decoded4, err4 := decode_params(param_types, data)
	testing.expect_value(t, err4, Error.None)
	defer values_destroy(decoded4)
	testing.expect_value(t, len(decoded4), 1)
	if len(decoded4) == 1 {
		arr, ok := decoded4[0].(Val_Array)
		testing.expect(t, ok && len(arr.items) == 8)
	}
}

@(test)
test_decode_nested_dynamic_offset_traps :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "uint256[][]")
	defer destroy_types_test(param_types)
	data := make([]u8, 160)
	defer delete(data)
	// Top offset 32 -> outer array: len 1, inner offset 32, len 1, 42.
	put_word_test(data, 0, 32)
	put_word_test(data, 32, 1)
	put_word_test(data, 64, 32)
	put_word_test(data, 96, 1)
	put_word_test(data, 128, 42)
	decoded, err := decode_params(param_types, data)
	testing.expect_value(t, err, Error.None)
	values_destroy(decoded)

	// Inner offset into its own head, misaligned, and out of bounds.
	bad_offsets := [3]u64{0, 1, 0x1000}
	for bad in bad_offsets {
		put_word_test(data, 64, bad)
		bad_dec, bad_err := decode_params(param_types, data)
		testing.expect_value(t, bad_err, Error.Invalid_Offset)
		testing.expect(t, bad_dec == nil)
	}
	put_word_test(data, 64, 32)

	// Inner length claims more words than remain.
	put_word_test(data, 96, 2)
	short_dec, short_err := decode_params(param_types, data)
	testing.expect_value(t, short_err, Error.Input_Too_Short)
	testing.expect(t, short_dec == nil)
	put_word_test(data, 96, 1)

	// Truncated final word and truncated inner tail.
	cuts := [3]int{len(data) - 1, 128, 96}
	for cut in cuts {
		trunc_dec, trunc_err := decode_params(param_types, data[:cut])
		testing.expect_value(t, trunc_err, Error.Input_Too_Short)
		testing.expect(t, trunc_dec == nil)
	}
}

@(test)
test_decode_overlapping_offsets_safe :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "bytes", "bytes")
	defer destroy_types_test(param_types)
	data := make([]u8, 128)
	defer delete(data)
	// Both dynamic offsets point at the same canonical bytes tail.
	put_word_test(data, 0, 64)
	put_word_test(data, 32, 64)
	put_word_test(data, 64, 4)
	copy(data[96:100], transmute([]u8)string("dave"))
	decoded, err := decode_params(param_types, data)
	testing.expect_value(t, err, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 2)
	if len(decoded) == 2 {
		a, aok := decoded[0].(Val_Bytes)
		b, bok := decoded[1].(Val_Bytes)
		testing.expect(t, aok && bok)
		testing.expect(t, bytes_eq_test(a.data, b.data))
		testing.expect(t, bytes_eq_test(a.data, transmute([]u8)string("dave")))
	}
}

@(test)
test_decode_noncanonical_padding_and_truncation :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "(bytes,uint256[])")
	defer destroy_types_test(param_types)
	items := []Abi_Value{
		Val_Uint{value = types.u256_from_u64(1)},
		Val_Uint{value = types.u256_from_u64(2)},
	}
	values := []Abi_Value{
		Val_Tuple{fields = []Abi_Value{
			Val_Bytes{data = transmute([]u8)string("seed")},
			Val_Array{items = items},
		}},
	}
	encoded, err := encode_params(param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)

	// Non-zero bytes-tail padding must be rejected.
	mut := copy_bytes_test(encoded)
	defer delete(mut)
	// Layout: top offset, tuple head, bytes tail at word 3 with a
	// four-byte payload at word 4; word 4 byte 4 is first padding.
	mut[132] = 1
	pad_dec, pad_err := decode_params(param_types, mut)
	testing.expect_value(t, pad_err, Error.Invalid_Padding)
	testing.expect(t, pad_dec == nil)

	// High overflow word in an offset is non-canonical.
	mut2 := copy_bytes_test(encoded)
	defer delete(mut2)
	mut2[32] = 0x01
	off_dec, off_err := decode_params(param_types, mut2)
	testing.expect_value(t, off_err, Error.Invalid_Offset)
	testing.expect(t, off_dec == nil)

	// Every proper prefix of a canonical payload must fail cleanly.
	for cut in 0 ..< len(encoded) {
		trunc_dec, trunc_err := decode_params(param_types, encoded[:cut])
		testing.expect(t, trunc_err != Error.None)
		testing.expect(t, trunc_dec == nil)
	}
}

@(private)
r11_mutate :: proc(buf: []u8, rng: ^u64) -> []u8 {
	x := r11_next(rng)
	if x & 7 == 0 {
		return buf[:int((x >> 3) % u64(len(buf) + 1))]
	}
	flips := int(x >> 8) % 5 + 1
	for _ in 0 ..< flips {
		y := r11_next(rng)
		idx := int(y % u64(len(buf)))
		buf[idx] ~= u8((y >> 32) | 1)
	}
	if x & 8 != 0 {
		idx := int(r11_next(rng) % u64(len(buf)))
		val := u8(0xFF if x & 16 != 0 else 0)
		end := min(len(buf), idx + 16)
		for i in idx ..< end {
			buf[i] = val
		}
	}
	return buf
}

@(test)
test_decode_deterministic_malformed_corpus :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "bytes", "uint256[]", "(bool,address,bytes4)")
	defer destroy_types_test(param_types)
	fb := fixed_bytes_test("abcd")
	items := []Abi_Value{
		Val_Uint{value = types.u256_from_u64(7)},
		Val_Uint{value = types.u256_from_u64(8)},
	}
	values := []Abi_Value{
		Val_Bytes{data = transmute([]u8)string("seed")},
		Val_Array{items = items},
		Val_Tuple{fields = []Abi_Value{
			Val_Bool{value = true},
			Val_Address{value = address_fill_test(0x33)},
			Val_Fixed_Bytes{data = fb.data, len = fb.len},
		}},
	}
	encoded, err := encode_params(param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	buf: [1024]u8
	testing.expect(t, len(encoded) <= len(buf))
	if len(encoded) > len(buf) {
		return
	}
	rng: u64 = 0x9E3779B97F4A7C15
	for _ in 0 ..< 256 {
		copy(buf[:len(encoded)], encoded)
		mem.tracking_allocator_reset(&track)
		data := r11_mutate(buf[:len(encoded)], &rng)
		decoded, derr := decode_params(param_types, data, tracked)
		if derr == Error.None {
			values_destroy(decoded, tracked)
		} else {
			testing.expect(t, decoded == nil)
		}
		r11_expect_clean(t, &track)
	}
}

@(test)
test_decode_oom_rollback_zero_leaks :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "(bytes,uint256[],string)")
	defer destroy_types_test(param_types)
	items := []Abi_Value{
		Val_Uint{value = types.u256_from_u64(11)},
		Val_Uint{value = types.u256_from_u64(22)},
	}
	values := []Abi_Value{
		Val_Tuple{fields = []Abi_Value{
			Val_Bytes{data = transmute([]u8)string("payload")},
			Val_Array{items = items},
			Val_String{value = "oom-check"},
		}},
	}
	encoded, err := encode_params(param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := R11_Fail_Alloc_State{}
	state.backing = mem.tracking_allocator(&track)
	fail_alloc := runtime.Allocator{procedure = r11_fail_alloc_proc, data = &state}
	saw_oom, saw_ok := false, false
	for limit in 0 ..< 32 {
		mem.tracking_allocator_reset(&track)
		state.remaining = limit
		decoded, derr := decode_params(param_types, encoded, fail_alloc)
		if derr == Error.None {
			saw_ok = true
			values_destroy(decoded, fail_alloc)
			r11_expect_clean(t, &track)
			break
		}
		saw_oom = true
		testing.expect_value(t, derr, Error.Alloc_Failed)
		testing.expect(t, decoded == nil)
		r11_expect_clean(t, &track)
	}
	testing.expect(t, saw_oom && saw_ok)
}

@(test)
test_decode_fixed_array_head_word_overflow_rejected :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "uint256[576460752303423488][]")
	defer destroy_types_test(param_types)
	data := make([]u8, 64)
	defer delete(data)
	// Top-level offset 32, array length 1; the element fixed array alone
	// claims 2^59 head words, so words*32 used to wrap u64 to 0 and panic.
	put_word_test(data, 0, 32)
	put_word_test(data, 32, 1)
	decoded, err := decode_params(param_types, data)
	testing.expect_value(t, err, Error.Invalid_Length)
	testing.expect(t, decoded == nil)
}

@(test)
test_calldata_decode_inputs_shares_budget :: proc(t: ^testing.T) {
	params := make_test_params(t, []Test_Param_Spec{
		{sig = "()[]"},
		{sig = "()[]"},
	})
	defer destroy_test_params(params)
	data := make([]u8, 128)
	defer delete(data)
	// Two zero-width tuple arrays of 600 elements each: individually under
	// the 1024 zero-width cap, but together they exceed the shared budget.
	put_word_test(data, 0, 64)
	put_word_test(data, 32, 96)
	put_word_test(data, 64, 600)
	put_word_test(data, 96, 600)
	values, err := calldata_decode_inputs(params, data, 0, context.allocator)
	testing.expect_value(t, err, Error.Invalid_Length)
	testing.expect(t, values == nil)
}

@(test)
test_decode_composite_at_validates_hand_built_type :: proc(t: ^testing.T) {
	data: [32]u8
	bad_fixed := Abi_Type(Type_Fixed_Array{elem = nil, len = 1})
	_, fixed_err := decode_composite_at(bad_fixed, data[:], 0)
	testing.expect_value(t, fixed_err, Error.Invalid_Type)
	bad_dyn := Abi_Type(Type_Array{elem = nil})
	_, dyn_err := decode_composite_at(bad_dyn, data[:], 0)
	testing.expect_value(t, dyn_err, Error.Invalid_Type)
	bad_tuple := Abi_Type(Type_Tuple{components = []Abi_Param{
		{type = Abi_Type(Type_Uint{bits = 7})},
	}})
	_, tuple_err := decode_composite_at(bad_tuple, data[:], 0)
	testing.expect_value(t, tuple_err, Error.Invalid_Type)
}

@(test)
test_json_abi_oom_slices_cleanup :: proc(t: ^testing.T) {
	json_text := `[
	{"type":"function","name":"f","inputs":[{"name":"a","type":"uint256"}],"outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable"},
	{"type":"event","name":"E","inputs":[{"name":"x","type":"uint256","indexed":true}],"anonymous":false},
	{"type":"error","name":"Err","inputs":[{"name":"y","type":"uint256"}]}
	]`
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := R11_Fail_Alloc_State{}
	state.backing = mem.tracking_allocator(&track)
	fail_alloc := runtime.Allocator{procedure = r11_fail_alloc_proc, data = &state}
	saw_oom, saw_ok := false, false
	for limit in 0 ..< 256 {
		mem.tracking_allocator_reset(&track)
		state.remaining = limit
		contract, err := parse_json_abi(transmute([]u8)json_text, fail_alloc)
		if err == Error.None {
			saw_ok = true
			contract_abi_destroy(&contract, fail_alloc)
			r11_expect_clean(t, &track)
			break
		}
		saw_oom = true
		testing.expect_value(t, err, Error.Alloc_Failed)
		r11_expect_clean(t, &track)
	}
	testing.expect(t, saw_oom && saw_ok)
}
