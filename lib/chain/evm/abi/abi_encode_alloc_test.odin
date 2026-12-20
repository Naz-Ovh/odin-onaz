package abi

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

// Allocation and caller-buffer guards for ABI encoding. The allocating
// paths must make exactly one exact-size allocation for static values;
// the _buf paths must allocate nothing for static, dynamic and large
// inputs, and leave the destination untouched on a short buffer.

@(test)
test_encode_static_one_allocation :: proc(t: ^testing.T) {
	param_types := [2]Abi_Type{Type_Address{}, Type_Uint{bits = 256}}
	values := [2]Abi_Value{
		Val_Address{value = address_fill_test(0x11)},
		Val_Uint{value = types.u256_from_u64(1000)},
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	for _ in 0 ..< 8 {
		out, err := encode_call("transfer(address,uint256)", param_types[:], values[:], tracked)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, len(out), 68)
		delete(out, tracked)
	}
	for _ in 0 ..< 8 {
		out, perr := encode_params(param_types[:], values[:], tracked)
		testing.expect_value(t, perr, Error.None)
		testing.expect_value(t, len(out), 64)
		delete(out, tracked)
	}
	for _ in 0 ..< 8 {
		out, kerr := encode_packed(param_types[:], values[:], tracked)
		testing.expect_value(t, kerr, Error.None)
		testing.expect_value(t, len(out), 52)
		delete(out, tracked)
	}
	// Validation errors happen before allocation.
	bad_types := [1]Abi_Type{Type_Uint{bits = 7}}
	bad_values := [1]Abi_Value{Val_Uint{value = types.u256_from_u64(1)}}
	_, bad_err := encode_params(bad_types[:], bad_values[:], tracked)
	testing.expect_value(t, bad_err, Error.Invalid_Type)

	testing.expect_value(t, track.total_allocation_count, i64(24))
	testing.expect_value(t, track.total_memory_allocated, i64(8 * (68 + 64 + 52)))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(68))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_encode_buf_static_zero_alloc_and_bounds :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "address", "uint256")
	defer destroy_types_test(param_types)
	values := []Abi_Value{
		Val_Address{value = address_fill_test(0x22)},
		Val_Uint{value = types.u256_from_u64(0x1234)},
	}
	want_call, cerr := encode_call("transfer(address,uint256)", param_types, values)
	testing.expect_value(t, cerr, Error.None)
	defer delete(want_call)
	want_params, perr := encode_params(param_types, values)
	testing.expect_value(t, perr, Error.None)
	defer delete(want_params)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	tracked := mem.tracking_allocator(&track)
	context.allocator = tracked

	buf: [128]u8
	for _ in 0 ..< 16 {
		call, err := encode_call_buf("transfer(address,uint256)", param_types, values, buf[:])
		testing.expect_value(t, err, Error.None)
		testing.expect(t, bytes_eq_test(call, want_call))
		params, perr2 := encode_params_buf(param_types, values, buf[:])
		testing.expect_value(t, perr2, Error.None)
		testing.expect(t, bytes_eq_test(params, want_params))

		buf[0] = 0xA5
		short_call, serr := encode_call_buf("transfer(address,uint256)", param_types, values, buf[:67])
		testing.expect_value(t, serr, Error.Buffer_Too_Small)
		testing.expect(t, short_call == nil && buf[0] == 0xA5)
		short_params, sperr := encode_params_buf(param_types, values, buf[:63])
		testing.expect_value(t, sperr, Error.Buffer_Too_Small)
		testing.expect(t, short_params == nil)
	}

	// Empty parameter sequences need no storage at all.
	empty_out, eerr := encode_params_buf(nil, nil, nil)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, len(empty_out), 0)
	// Validation errors win over a short buffer.
	_, merr := encode_call_buf("x()", param_types[:1], values, nil)
	testing.expect_value(t, merr, Error.Type_Mismatch)

	context.allocator = old
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_encode_buf_dynamic_zero_alloc :: proc(t: ^testing.T) {
	sam_types := parse_types_test(t, "bytes", "bool", "uint256[]")
	defer destroy_types_test(sam_types)
	sam_values := []Abi_Value{
		Val_Bytes{data = transmute([]u8)string("dave")},
		Val_Bool{value = true},
		Val_Array{items = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(1)},
			Val_Uint{value = types.u256_from_u64(2)},
			Val_Uint{value = types.u256_from_u64(3)},
		}},
	}
	want_sam, serr := encode_call("sam(bytes,bool,uint256[])", sam_types, sam_values)
	testing.expect_value(t, serr, Error.None)
	defer delete(want_sam)

	tuple_types := parse_types_test(t, "(uint256,bytes)[]")
	defer destroy_types_test(tuple_types)
	tuple_values := []Abi_Value{Val_Array{items = []Abi_Value{
		Val_Tuple{fields = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(7)},
			Val_Bytes{data = []u8{1, 2, 3}},
		}},
		Val_Tuple{fields = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(8)},
			Val_Bytes{data = []u8{}},
		}},
	}}}
	want_tuple, terr := encode_params(tuple_types, tuple_values)
	testing.expect_value(t, terr, Error.None)
	defer delete(want_tuple)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	buf: [1024]u8
	for _ in 0 ..< 16 {
		for &b in buf {
			b = 0xff
		}
		sam, err := encode_call_buf("sam(bytes,bool,uint256[])", sam_types, sam_values, buf[:])
		testing.expect_value(t, err, Error.None)
		testing.expect(t, bytes_eq_test(sam, want_sam))
		tup, terr2 := encode_params_buf(tuple_types, tuple_values, buf[:])
		testing.expect_value(t, terr2, Error.None)
		testing.expect(t, bytes_eq_test(tup, want_tuple))
		_, short_err := encode_params_buf(tuple_types, tuple_values, buf[:len(want_tuple) - 1])
		testing.expect_value(t, short_err, Error.Buffer_Too_Small)
	}

	context.allocator = old
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_encode_buf_large_zero_alloc :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "uint256[]", "bytes", "string")
	defer destroy_types_test(param_types)
	items: [64]Abi_Value
	for i in 0 ..< len(items) {
		items[i] = Val_Uint{value = types.u256_from_u64(u64(i + 1))}
	}
	raw: [1024]u8
	for i in 0 ..< len(raw) {
		raw[i] = u8((i * 29 + 7) & 0xff)
	}
	text_buf: [700]u8
	for i in 0 ..< len(text_buf) {
		text_buf[i] = 'a' + u8(i % 26)
	}
	values := []Abi_Value{
		Val_Array{items = items[:]},
		Val_Bytes{data = raw[:]},
		Val_String{value = string(text_buf[:])},
	}
	want_std, serr := encode_params(param_types, values)
	testing.expect_value(t, serr, Error.None)
	defer delete(want_std)
	want_packed, perr := encode_packed(param_types, values)
	testing.expect_value(t, perr, Error.None)
	defer delete(want_packed)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	buf: [8192]u8
	for _ in 0 ..< 8 {
		got_std, err := encode_params_buf(param_types, values, buf[:])
		testing.expect_value(t, err, Error.None)
		testing.expect(t, bytes_eq_test(got_std, want_std))
		_, short_std := encode_params_buf(param_types, values, buf[:len(want_std) - 1])
		testing.expect_value(t, short_std, Error.Buffer_Too_Small)

		got_packed, kerr := encode_packed_buf(param_types, values, buf[:])
		testing.expect_value(t, kerr, Error.None)
		testing.expect(t, bytes_eq_test(got_packed, want_packed))
		_, short_packed := encode_packed_buf(param_types, values, buf[:len(want_packed) - 1])
		testing.expect_value(t, short_packed, Error.Buffer_Too_Small)
	}

	context.allocator = old
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
