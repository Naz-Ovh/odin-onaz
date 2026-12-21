package abi

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
CV_JSON_ABI: string = `[
{"type":"function","name":"setItems","inputs":[{"name":"items","type":"tuple[]","components":[{"name":"who","type":"address"},{"name":"amount","type":"uint256"}]},{"name":"note","type":"string"}],"outputs":[]},
{"type":"function","name":"f","inputs":[{"name":"big","type":"uint256"}],"outputs":[]},
{"type":"function","name":"f","inputs":[{"name":"small","type":"uint8"}],"outputs":[]},
{"type":"function","name":"burn","inputs":[{"name":"value","type":"uint256"}],"outputs":[]},
{"type":"function","name":"collate_propagate_storage","inputs":[{"name":"data","type":"bytes16"}],"outputs":[]},
{"type":"function","name":"ping","inputs":[],"outputs":[]},
{"type":"function","name":"setNested","inputs":[{"name":"pair","type":"tuple","components":[{"name":"blob","type":"bytes"},{"name":"n","type":"uint256"}]}],"outputs":[]}
]`

@(private)
cv_addr :: proc(b: u8) -> types.Address {
	out: types.Address
	for i in 0 ..< len(out) {
		out[i] = b
	}
	return out
}

@(private)
cv_write_word_u64 :: proc(dst: []u8, value: u64) {
	for i in 0 ..< 8 {
		dst[24 + i] = u8(value >> (56 - u8(i) * 8))
	}
}

@(private)
cv_read_word_u64 :: proc(src: []u8) -> u64 {
	value: u64
	for i in 0 ..< 8 {
		value = (value << 8) | u64(src[24 + i])
	}
	return value
}

@(private)
cv_copy_mut :: proc(src: []u8) -> []u8 {
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

@(private)
cv_setup :: proc(
	t: ^testing.T,
	contract: ^Contract_Abi,
	entries: []Selector_Entry,
	scratch: []u8,
) -> Function_Selector_Index {
	c, err := parse_json_abi(transmute([]u8)CV_JSON_ABI)
	testing.expect_value(t, err, Error.None)
	contract^ = c
	index, status := selector_index_build_functions(contract.functions, entries, scratch)
	testing.expect_value(t, status, Selector_Index_Status.Ok)
	return index
}

@(private)
cv_find_fn :: proc(contract: ^Contract_Abi, param_name: string) -> ^Abi_Function {
	for &fn in contract.functions {
		if len(fn.inputs) == 1 && fn.inputs[0].name == param_name {
			return &fn
		}
	}
	return nil
}

@(private)
cv_find_named :: proc(contract: ^Contract_Abi, name: string) -> ^Abi_Function {
	for &fn in contract.functions {
		if fn.name == name {
			return &fn
		}
	}
	return nil
}

@(private)
cv_encode :: proc(t: ^testing.T, fn: ^Abi_Function, values: []Abi_Value) -> []u8 {
	input_types, terr := types_from_params(fn.inputs)
	testing.expect_value(t, terr, Error.None)
	defer delete(input_types)
	sig, serr := function_canonical_sig(fn^)
	testing.expect_value(t, serr, Error.None)
	defer delete(sig)
	out, err := encode_call(sig, input_types, values)
	testing.expect_value(t, err, Error.None)
	return out
}

@(test)
test_calldata_view_overloads_and_borrowed_names :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [7]Selector_Entry
	scratch: [512]u8
	index := cv_setup(t, &contract, entries[:], scratch[:])
	f_big := cv_find_fn(&contract, "big")
	f_small := cv_find_fn(&contract, "small")
	testing.expect(t, f_big != nil && f_small != nil)
	if f_big == nil || f_small == nil {
		return
	}

	big_vals := [1]Abi_Value{Val_Uint{value = types.u256_from_u64(0x1234)}}
	big_call := cv_encode(t, f_big, big_vals[:])
	defer delete(big_call)
	view, status := calldata_view_decode(&index, big_call)
	testing.expect_value(t, status, .Ok)
	testing.expect(t, view.function == f_big && view.inputs[0].name == "big")
	name, nok := calldata_view_param_name(&view, 0)
	testing.expect(t, nok && name == "big")
	if status == .Ok && len(view.values) == 1 {
		u, ok := view.values[0].(Val_Uint)
		testing.expect(t, ok && types.u256_eq(u.value, types.u256_from_u64(0x1234)))
	}
	testing.expect(t, view.selector == function_selector("f(uint256)"))
	calldata_view_destroy(&view)
	_, gone := calldata_view_param_name(&view, 0)
	testing.expect(t, !gone && view.function == nil && len(view.values) == 0)

	small_vals := [1]Abi_Value{Val_Uint{value = types.u256_from_u64(7)}}
	small_call := cv_encode(t, f_small, small_vals[:])
	defer delete(small_call)
	view, status = calldata_view_decode(&index, small_call)
	testing.expect(t, status == .Ok && view.function == f_small && view.inputs[0].name == "small")
	if status == .Ok && len(view.values) == 1 {
		u, ok := view.values[0].(Val_Uint)
		testing.expect(t, ok && types.u256_eq(u.value, types.u256_from_u64(7)))
	}
	calldata_view_destroy(&view)
}

@(test)
test_calldata_view_unknown_ambiguous_malformed :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [7]Selector_Entry
	scratch: [512]u8
	index := cv_setup(t, &contract, entries[:], scratch[:])

	unknown: [36]u8
	usel := function_selector("f(uint128)")
	copy(unknown[:4], usel[:])
	view, status := calldata_view_decode(&index, unknown[:])
	testing.expect(t, status == .Unknown_Selector && view.function == nil && len(view.values) == 0)

	burn_sel := function_selector("burn(uint256)")
	collide_sel := function_selector("collate_propagate_storage(bytes16)")
	testing.expect(t, burn_sel == collide_sel)
	ambiguous: [36]u8
	copy(ambiguous[:4], burn_sel[:])
	view, status = calldata_view_decode(&index, ambiguous[:])
	testing.expect(t, status == .Ambiguous_Selector && view.function == nil && len(view.values) == 0)

	short := []u8{1, 2, 3}
	view, status = calldata_view_decode(&index, short)
	testing.expect(t, status == .Malformed && view.error == .Input_Too_Short && len(view.values) == 0)

	f_big := cv_find_fn(&contract, "big")
	testing.expect(t, f_big != nil)
	if f_big == nil {
		return
	}
	bad_call := make([]u8, 4)
	defer delete(bad_call)
	fsel := function_selector("f(uint256)")
	copy(bad_call, fsel[:])
	view, status = calldata_view_decode(&index, bad_call)
	testing.expect(t, status == .Malformed && view.error == .Input_Too_Short && view.function == nil)

	bad_index := Function_Selector_Index{definitions = contract.functions, entries = entries[:1]}
	view, status = calldata_view_decode(&bad_index, bad_call)
	testing.expect(t, status == .Invalid_Index && view.function == nil && len(view.values) == 0)
}

@(test)
test_calldata_view_nested_tuple_arrays_padding_offset :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [7]Selector_Entry
	scratch: [512]u8
	index := cv_setup(t, &contract, entries[:], scratch[:])
	a0 := Val_Address{value = cv_addr(0x11)}
	a1 := Val_Uint{value = types.u256_from_u64(99)}
	fields0 := [2]Abi_Value{a0, a1}
	fields1 := [2]Abi_Value{a0, a1}
	items := [2]Abi_Value{Val_Tuple{fields = fields0[:]}, Val_Tuple{fields = fields1[:]}}
	values := [2]Abi_Value{Val_Array{items = items[:]}, Val_String{value = "hello"}}
	set_fn := cv_find_named(&contract, "setItems")
	testing.expect(t, set_fn != nil)
	if set_fn == nil { return }
	call := cv_encode(t, set_fn, values[:])
	defer delete(call)

	view, status := calldata_view_decode(&index, call)
	testing.expect_value(t, status, .Ok)
	testing.expect(t, view.function == set_fn && view.inputs[0].name == "items" && view.inputs[1].name == "note")
	if status == .Ok && len(view.values) == 2 {
		arr, aok := view.values[0].(Val_Array)
		note, nok := view.values[1].(Val_String)
		testing.expect(t, aok && len(arr.items) == 2 && nok && note.value == "hello")
		if aok && len(arr.items) == 2 {
			t0, t0ok := arr.items[0].(Val_Tuple)
			t1, t1ok := arr.items[1].(Val_Tuple)
			testing.expect(t, t0ok && t1ok && len(t0.fields) == 2 && len(t1.fields) == 2)
			if t0ok && len(t0.fields) == 2 {
				addr, addr_ok := t0.fields[0].(Val_Address)
				amt, amt_ok := t0.fields[1].(Val_Uint)
				testing.expect(t, addr_ok && amt_ok && addr.value == a0.value && types.u256_eq(amt.value, a1.value))
			}
		}
	}
	func_ptr := view.function
	calldata_view_destroy(&view)
	testing.expect(t, func_ptr == set_fn && len(values) == 2)

	bad_offset := make([]u8, len(call))
	defer delete(bad_offset)
	copy(bad_offset, call)
	for i in 4 ..< 36 {
		bad_offset[i] = 0
	}
	view, status = calldata_view_decode(&index, bad_offset)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset && len(view.values) == 0)

	bad_padding := make([]u8, len(call))
	defer delete(bad_padding)
	copy(bad_padding, call)
	bad_padding[len(bad_padding) - 1] = 1
	view, status = calldata_view_decode(&index, bad_padding)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Padding && len(view.values) == 0)

	truncated := call[:len(call) - 1]
	view, status = calldata_view_decode(&index, truncated)
	testing.expect(t, status == .Malformed && len(view.values) == 0)
}

@(private)
CV_Fail_Alloc_State :: struct {
	backing:   runtime.Allocator,
	remaining: int,
}

@(private)
cv_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^CV_Fail_Alloc_State)(allocator_data)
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

@(test)
test_calldata_view_oom_cleanup_and_allocation_parity :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [7]Selector_Entry
	scratch: [512]u8
	index := cv_setup(t, &contract, entries[:], scratch[:])
	a0 := Val_Address{value = cv_addr(0x22)}
	a1 := Val_Uint{value = types.u256_from_u64(42)}
	fields0 := [2]Abi_Value{a0, a1}
	fields1 := [2]Abi_Value{a0, a1}
	items := [2]Abi_Value{Val_Tuple{fields = fields0[:]}, Val_Tuple{fields = fields1[:]}}
	values := [2]Abi_Value{Val_Array{items = items[:]}, Val_String{value = "oom"}}
	set_fn := cv_find_named(&contract, "setItems")
	testing.expect(t, set_fn != nil)
	if set_fn == nil { return }
	call := cv_encode(t, set_fn, values[:])
	defer delete(call)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fail_state := CV_Fail_Alloc_State{}
	fail_state.backing = mem.tracking_allocator(&track)
	fail_alloc := runtime.Allocator{procedure = cv_fail_alloc_proc, data = &fail_state}
	saw_oom, saw_ok := false, false
	for limit in 0 ..< 32 {
		mem.tracking_allocator_reset(&track)
		fail_state.remaining = limit
		view, status := calldata_view_decode(&index, call, fail_alloc)
		if status == .Ok {
			saw_ok = true
			calldata_view_destroy(&view, fail_alloc)
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			break
		}
		saw_oom = true
		testing.expect(t, status == .Alloc_Failed && view.error == .Alloc_Failed)
		testing.expect(t, view.function == nil && len(view.values) == 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, saw_oom && saw_ok)

	input_types, terr := types_from_params(set_fn.inputs)
	testing.expect_value(t, terr, Error.None)
	defer delete(input_types)
	sel := function_selector("setItems((address,uint256)[],string)")

	mem.tracking_allocator_reset(&track)
	ref_values, ref_err := decode_call(sel, input_types, call, mem.tracking_allocator(&track))
	ref_count := track.total_allocation_count
	ref_bytes := track.total_memory_allocated
	testing.expect_value(t, ref_err, Error.None)
	values_destroy(ref_values, mem.tracking_allocator(&track))
	testing.expect_value(t, track.current_memory_allocated, i64(0))

	mem.tracking_allocator_reset(&track)
	view, status := calldata_view_decode(&index, call, mem.tracking_allocator(&track))
	view_count := track.total_allocation_count
	view_bytes := track.total_memory_allocated
	testing.expect_value(t, status, .Ok)
	testing.expect(t, view_count == ref_count && view_bytes == ref_bytes)
	calldata_view_destroy(&view, mem.tracking_allocator(&track))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_calldata_view_rejects_noncanonical_offsets_and_trailing :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [7]Selector_Entry
	scratch: [512]u8
	index := cv_setup(t, &contract, entries[:], scratch[:])

	ping_fn := cv_find_named(&contract, "ping")
	f_big := cv_find_fn(&contract, "big")
	set_fn := cv_find_named(&contract, "setItems")
	testing.expect(t, ping_fn != nil && f_big != nil && set_fn != nil)
	if ping_fn == nil || f_big == nil || set_fn == nil {
		return
	}

	ping_call := cv_encode(t, ping_fn, nil)
	defer delete(ping_call)
	view, status := calldata_view_decode(&index, ping_call)
	testing.expect(t, status == .Ok && len(view.values) == 0)
	ping_trailing := make([]u8, len(ping_call) + 1)
	defer delete(ping_trailing)
	copy(ping_trailing, ping_call)
	view, status = calldata_view_decode(&index, ping_trailing)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Length && len(view.values) == 0)

	big_vals := [1]Abi_Value{Val_Uint{value = types.u256_from_u64(9)}}
	big_call := cv_encode(t, f_big, big_vals[:])
	defer delete(big_call)
	big_trailing := make([]u8, len(big_call) + 1)
	defer delete(big_trailing)
	copy(big_trailing, big_call)
	view, status = calldata_view_decode(&index, big_trailing)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Length)

	fields0 := [2]Abi_Value{Val_Address{value = cv_addr(0x11)}, Val_Uint{value = types.u256_from_u64(1)}}
	fields1 := [2]Abi_Value{Val_Address{value = cv_addr(0x12)}, Val_Uint{value = types.u256_from_u64(2)}}
	items := [2]Abi_Value{Val_Tuple{fields = fields0[:]}, Val_Tuple{fields = fields1[:]}}
	set_values := [2]Abi_Value{Val_Array{items = items[:]}, Val_String{value = "ab"}}
	call := cv_encode(t, set_fn, set_values[:])
	defer delete(call)
	view, status = calldata_view_decode(&index, call)
	testing.expect_value(t, status, .Ok)
	calldata_view_destroy(&view)
	first_off := cv_read_word_u64(call[4:36])
	second_off := cv_read_word_u64(call[36:68])
	testing.expect(t, first_off == 64 && second_off > first_off)

	gap := cv_copy_mut(call)
	defer delete(gap)
	cv_write_word_u64(gap[4:36], 96)
	view, status = calldata_view_decode(&index, gap)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset && len(view.values) == 0)

	swapped := cv_copy_mut(call)
	defer delete(swapped)
	for i in 0 ..< 32 {
		swapped[4 + i] = call[36 + i]
		swapped[36 + i] = call[4 + i]
	}
	view, status = calldata_view_decode(&index, swapped)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset)

	duplicate := cv_copy_mut(call)
	defer delete(duplicate)
	cv_write_word_u64(duplicate[36:68], first_off)
	view, status = calldata_view_decode(&index, duplicate)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset)

	overlap := cv_copy_mut(call)
	defer delete(overlap)
	cv_write_word_u64(overlap[36:68], first_off + 32)
	view, status = calldata_view_decode(&index, overlap)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	mem.tracking_allocator_reset(&track)
	view, status = calldata_view_decode(&index, gap, mem.tracking_allocator(&track))
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_calldata_view_rejects_nested_noncanonical_offsets :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [7]Selector_Entry
	scratch: [512]u8
	index := cv_setup(t, &contract, entries[:], scratch[:])
	nested_fn := cv_find_named(&contract, "setNested")
	testing.expect(t, nested_fn != nil)
	if nested_fn == nil {
		return
	}

	blob := [3]u8{1, 2, 3}
	pair_fields := [2]Abi_Value{Val_Bytes{data = blob[:]}, Val_Uint{value = types.u256_from_u64(5)}}
	nested_values := [1]Abi_Value{Val_Tuple{fields = pair_fields[:]}}
	nested_call := cv_encode(t, nested_fn, nested_values[:])
	defer delete(nested_call)
	view, status := calldata_view_decode(&index, nested_call)
	testing.expect_value(t, status, .Ok)
	calldata_view_destroy(&view)

	nested_bad := cv_copy_mut(nested_call)
	defer delete(nested_bad)
	cv_write_word_u64(nested_bad[36:68], 96)
	view, status = calldata_view_decode(&index, nested_bad)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset && len(view.values) == 0)

	nested_trailing := cv_copy_mut(nested_call)
	defer delete(nested_trailing)
	cv_write_word_u64(nested_trailing[100:132], 0)
	view, status = calldata_view_decode(&index, nested_trailing)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Length && len(view.values) == 0)
}
