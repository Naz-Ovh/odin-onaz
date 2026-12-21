package abi

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
CE_JSON_ABI: string = `[
{"type":"error","name":"InsufficientBalance","inputs":[{"name":"available","type":"uint256"},{"name":"required","type":"uint256"}]},
{"type":"error","name":"BadItems","inputs":[{"name":"items","type":"tuple[]","components":[{"name":"who","type":"address"},{"name":"amount","type":"uint256"}]},{"name":"note","type":"string"}]},
{"type":"error","name":"burn","inputs":[{"name":"value","type":"uint256"}]},
{"type":"error","name":"collate_propagate_storage","inputs":[{"name":"data","type":"bytes16"}]},
{"type":"error","name":"Ping","inputs":[]}
]`

@(private)
ce_addr :: proc(b: u8) -> types.Address {
	out: types.Address
	for i in 0 ..< len(out) {
		out[i] = b
	}
	return out
}

@(private)
ce_write_word_u64 :: proc(dst: []u8, pos: int, value: u64) {
	for i in 0 ..< 8 {
		dst[pos + 24 + i] = u8(value >> (56 - u8(i) * 8))
	}
}

@(private)
ce_copy_mut :: proc(src: []u8) -> []u8 {
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

@(private)
ce_find_error :: proc(contract: ^Contract_Abi, name: string) -> ^Abi_Error {
	for &er in contract.errors {
		if er.name == name {
			return &er
		}
	}
	return nil
}

@(private)
ce_setup :: proc(
	t: ^testing.T,
	contract: ^Contract_Abi,
	entries: []Selector_Entry,
	scratch: []u8,
) -> Error_Selector_Index {
	parsed, err := parse_json_abi(transmute([]u8)CE_JSON_ABI)
	testing.expect_value(t, err, Error.None)
	contract^ = parsed
	required, req_status := selector_errors_required_scratch(contract.errors)
	testing.expect(t, req_status == .Ok && required <= len(scratch))
	index, status := selector_index_build_errors(contract.errors, entries, scratch[:required])
	testing.expect_value(t, status, Selector_Index_Status.Ok)
	return index
}

@(private)
ce_encode :: proc(t: ^testing.T, er: ^Abi_Error, values: []Abi_Value) -> []u8 {
	input_types, terr := types_from_params(er.inputs)
	testing.expect_value(t, terr, Error.None)
	defer delete(input_types)
	sig, serr := params_canonical_sig(er.name, er.inputs)
	testing.expect_value(t, serr, Error.None)
	defer delete(sig)
	out, err := encode_call(sig, input_types, values)
	testing.expect_value(t, err, Error.None)
	return out
}

@(test)
test_custom_error_view_typed_nested_and_lifetime :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [5]Selector_Entry
	scratch: [512]u8
	index := ce_setup(t, &contract, entries[:], scratch[:])
	insufficient := ce_find_error(&contract, "InsufficientBalance")
	bad_items := ce_find_error(&contract, "BadItems")
	ping := ce_find_error(&contract, "Ping")
	testing.expect(t, insufficient != nil && bad_items != nil && ping != nil)
	if insufficient == nil || bad_items == nil || ping == nil {
		return
	}

	balance_values := [2]Abi_Value{
		Val_Uint{value = types.u256_from_u64(10)},
		Val_Uint{value = types.u256_from_u64(20)},
	}
	balance_data := ce_encode(t, insufficient, balance_values[:])
	defer delete(balance_data)
	view, status := custom_error_view_decode(&index, balance_data)
	testing.expect_value(t, status, Custom_Error_View_Status.Ok)
	testing.expect(t, view.definition == insufficient && view.inputs[0].name == "available" &&
		view.inputs[1].name == "required")
	testing.expect(t, view.selector == function_selector("InsufficientBalance(uint256,uint256)"))
	name, name_ok := custom_error_view_param_name(&view, 1)
	testing.expect(t, name_ok && name == "required")
	if status == .Ok && len(view.values) == 2 {
		a0, ok0 := view.values[0].(Val_Uint)
		a1, ok1 := view.values[1].(Val_Uint)
		testing.expect(t, ok0 && ok1 && types.u256_eq(a0.value, types.u256_from_u64(10)) &&
			types.u256_eq(a1.value, types.u256_from_u64(20)))
	}
	ptr := view.definition
	custom_error_view_destroy(&view)
	testing.expect(t, view.definition == nil && len(view.values) == 0 && len(view.inputs) == 0)
	_, gone := custom_error_view_param_name(&view, 0)
	testing.expect(t, !gone && ptr == insufficient)
	custom_error_view_destroy(&view)

	fields0 := [2]Abi_Value{Val_Address{value = ce_addr(0x11)}, Val_Uint{value = types.u256_from_u64(1)}}
	fields1 := [2]Abi_Value{Val_Address{value = ce_addr(0x22)}, Val_Uint{value = types.u256_from_u64(2)}}
	items := [2]Abi_Value{Val_Tuple{fields = fields0[:]}, Val_Tuple{fields = fields1[:]}}
	nested_values := [2]Abi_Value{Val_Array{items = items[:]}, Val_String{value = "hello"}}
	nested_data := ce_encode(t, bad_items, nested_values[:])
	defer delete(nested_data)
	view, status = custom_error_view_decode(&index, nested_data)
	testing.expect_value(t, status, Custom_Error_View_Status.Ok)
	testing.expect(t, view.definition == bad_items && view.inputs[0].name == "items" &&
		view.inputs[1].name == "note")
	if status == .Ok && len(view.values) == 2 {
		arr, aok := view.values[0].(Val_Array)
		note, nok := view.values[1].(Val_String)
		testing.expect(t, aok && len(arr.items) == 2 && nok && note.value == "hello")
		if aok && len(arr.items) == 2 {
			tup, tok := arr.items[1].(Val_Tuple)
			testing.expect(t, tok && len(tup.fields) == 2)
			if tok && len(tup.fields) == 2 {
				addr, addr_ok := tup.fields[0].(Val_Address)
				amt, amt_ok := tup.fields[1].(Val_Uint)
				testing.expect(t, addr_ok && amt_ok && addr.value == ce_addr(0x22) &&
					types.u256_eq(amt.value, types.u256_from_u64(2)))
			}
		}
	}
	custom_error_view_destroy(&view)

	ping_data := ce_encode(t, ping, nil)
	defer delete(ping_data)
	view, status = custom_error_view_decode(&index, ping_data)
	testing.expect(t, status == .Ok && view.definition == ping && len(view.values) == 0)
	custom_error_view_destroy(&view)
}

@(test)
test_custom_error_view_empty_short_and_standard :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [5]Selector_Entry
	scratch: [512]u8
	index := ce_setup(t, &contract, entries[:], scratch[:])

	view, status := custom_error_view_decode(&index, nil)
	testing.expect(t, status == .Empty && view.definition == nil && len(view.values) == 0)
	empty: []u8
	view, status = custom_error_view_decode(&index, empty)
	testing.expect(t, status == .Empty && view.definition == nil)
	short1 := [1]u8{0xaa}
	short3 := [3]u8{0xaa, 0xbb, 0xcc}
	view, status = custom_error_view_decode(&index, short1[:])
	testing.expect(t, status == .Short && view.error == .Input_Too_Short && len(view.values) == 0)
	view, status = custom_error_view_decode(&index, short3[:])
	testing.expect(t, status == .Short && view.error == .Input_Too_Short)

	error_types := [1]Abi_Type{Type_String{}}
	error_values := [1]Abi_Value{Val_String{value = "boom"}}
	standard_error, serr := encode_call("Error(string)", error_types[:], error_values[:])
	testing.expect_value(t, serr, Error.None)
	defer delete(standard_error)
	testing.expect(t, [4]u8{standard_error[0], standard_error[1], standard_error[2],
		standard_error[3]} == REVERT_ERROR_SELECTOR)
	view, status = custom_error_view_decode(&index, standard_error)
	testing.expect(t, status == .Standard_Error && view.definition == nil && len(view.values) == 0)
	panic_types := [1]Abi_Type{Type_Uint{bits = 256}}
	panic_values := [1]Abi_Value{Val_Uint{value = types.u256_from_u64(7)}}
	standard_panic, perr := encode_call("Panic(uint256)", panic_types[:], panic_values[:])
	testing.expect_value(t, perr, Error.None)
	defer delete(standard_panic)
	testing.expect(t, [4]u8{standard_panic[0], standard_panic[1], standard_panic[2],
		standard_panic[3]} == REVERT_PANIC_SELECTOR)
	view, status = custom_error_view_decode(&index, standard_panic)
	testing.expect(t, status == .Standard_Panic && view.definition == nil)

	bad_std_offset := ce_copy_mut(standard_error)
	defer delete(bad_std_offset)
	ce_write_word_u64(bad_std_offset, 4, 64)
	_, status = custom_error_view_decode(&index, bad_std_offset)
	testing.expect_value(t, status, Custom_Error_View_Status.Malformed)
	bad_std_trailing := make([]u8, len(standard_error) + 1)
	defer delete(bad_std_trailing)
	copy(bad_std_trailing, standard_error)
	_, status = custom_error_view_decode(&index, bad_std_trailing)
	testing.expect_value(t, status, Custom_Error_View_Status.Malformed)
	bad_std_short := standard_error[:len(standard_error) - 1]
	_, status = custom_error_view_decode(&index, bad_std_short)
	testing.expect_value(t, status, Custom_Error_View_Status.Malformed)
	bad_panic_trailing := make([]u8, len(standard_panic) + 1)
	defer delete(bad_panic_trailing)
	copy(bad_panic_trailing, standard_panic)
	_, status = custom_error_view_decode(&index, bad_panic_trailing)
	testing.expect_value(t, status, Custom_Error_View_Status.Malformed)
	bad_panic_short := standard_panic[:len(standard_panic) - 1]
	_, status = custom_error_view_decode(&index, bad_panic_short)
	testing.expect_value(t, status, Custom_Error_View_Status.Malformed)
}

@(test)
test_custom_error_view_standard_not_shadowed :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [5]Selector_Entry
	scratch: [512]u8
	_ = ce_setup(t, &contract, entries[:], scratch[:])
	error_types := [1]Abi_Type{Type_String{}}
	error_values := [1]Abi_Value{Val_String{value = "boom"}}
	standard_error, serr := encode_call("Error(string)", error_types[:], error_values[:])
	testing.expect_value(t, serr, Error.None)
	defer delete(standard_error)
	bad_std_offset := ce_copy_mut(standard_error)
	defer delete(bad_std_offset)
	ce_write_word_u64(bad_std_offset, 4, 64)

	// A custom ABI definition matching a standard selector must not hide it.
	string_params := [1]Abi_Param{{type = Type_String{}}}
	std_defs := [1]Abi_Error{{name = "Error", inputs = string_params[:]}}
	std_entries: [1]Selector_Entry
	std_required, std_req := selector_errors_required_scratch(std_defs[:])
	testing.expect(t, std_req == .Ok && std_required <= len(scratch))
	std_index, std_status := selector_index_build_errors(
		std_defs[:], std_entries[:], scratch[:std_required],
	)
	testing.expect_value(t, std_status, Selector_Index_Status.Ok)
	view, status := custom_error_view_decode(&std_index, standard_error)
	testing.expect(t, status == .Standard_Error && view.definition == nil)
	view, status = custom_error_view_decode(&std_index, bad_std_offset)
	testing.expect_value(t, status, Custom_Error_View_Status.Malformed)
}

@(test)
test_custom_error_view_unknown_collisions_and_invalid_index :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [5]Selector_Entry
	scratch: [512]u8
	index := ce_setup(t, &contract, entries[:], scratch[:])

	unknown_sel := function_selector("UnknownError()")
	unknown := [36]u8{}
	copy(unknown[:4], unknown_sel[:])
	view, status := custom_error_view_decode(&index, unknown[:])
	testing.expect(t, status == .Unknown_Selector && view.definition == nil && len(view.values) == 0)

	burn_param := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	collate_param := [1]Abi_Param{{type = Type_Fixed_Bytes{len = 16}}}
	collision_errors := [2]Abi_Error{
		{name = "burn", inputs = burn_param[:]},
		{name = "collate_propagate_storage", inputs = collate_param[:]},
	}
	burn_sel := function_selector("burn(uint256)")
	testing.expect(t, burn_sel == function_selector("collate_propagate_storage(bytes16)"))
	collision_entries: [2]Selector_Entry
	collision_required, collision_req := selector_errors_required_scratch(collision_errors[:])
	testing.expect(t, collision_req == .Ok && collision_required <= len(scratch))
	collision_index, collision_status := selector_index_build_errors(
		collision_errors[:], collision_entries[:], scratch[:collision_required],
	)
	testing.expect_value(t, collision_status, Selector_Index_Status.Ok)
	ambiguous := [36]u8{}
	copy(ambiguous[:4], burn_sel[:])
	view, status = custom_error_view_decode(&collision_index, ambiguous[:])
	testing.expect(t, status == .Ambiguous_Selector && view.definition == nil && len(view.values) == 0)
	view, status = custom_error_view_decode(&collision_index, burn_sel[:])
	testing.expect(t, status == .Ambiguous_Selector && view.definition == nil)

	invalid_index := Error_Selector_Index{definitions = contract.errors, entries = entries[:1]}
	view, status = custom_error_view_decode(&invalid_index, ambiguous[:])
	testing.expect(t, status == .Invalid_Index && view.definition == nil && len(view.values) == 0)
	view, status = custom_error_view_decode(nil, ambiguous[:])
	testing.expect(t, status == .Invalid_Index && view.definition == nil)
	view, status = custom_error_view_decode(nil, nil)
	testing.expect_value(t, status, Custom_Error_View_Status.Empty)
}

@(test)
test_custom_error_view_strict_malformed_payloads :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [5]Selector_Entry
	scratch: [512]u8
	index := ce_setup(t, &contract, entries[:], scratch[:])
	balance := ce_find_error(&contract, "InsufficientBalance")
	bad_items := ce_find_error(&contract, "BadItems")
	testing.expect(t, balance != nil && bad_items != nil)
	if balance == nil || bad_items == nil {
		return
	}
	balance_values := [2]Abi_Value{
		Val_Uint{value = types.u256_from_u64(1)},
		Val_Uint{value = types.u256_from_u64(2)},
	}
	balance_call := ce_encode(t, balance, balance_values[:])
	defer delete(balance_call)
	view, status := custom_error_view_decode(&index, balance_call)
	testing.expect_value(t, status, Custom_Error_View_Status.Ok)
	custom_error_view_destroy(&view)
	truncated_static := balance_call[:len(balance_call) - 1]
	view, status = custom_error_view_decode(&index, truncated_static)
	testing.expect(t, status == .Malformed && view.error == .Input_Too_Short &&
		view.definition == nil && len(view.values) == 0)
	trailing_static := make([]u8, len(balance_call) + 1)
	defer delete(trailing_static)
	copy(trailing_static, balance_call)
	view, status = custom_error_view_decode(&index, trailing_static)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Length &&
		view.definition == nil && len(view.values) == 0)

	fields0 := [2]Abi_Value{Val_Address{value = ce_addr(0x11)}, Val_Uint{value = types.u256_from_u64(1)}}
	fields1 := [2]Abi_Value{Val_Address{value = ce_addr(0x22)}, Val_Uint{value = types.u256_from_u64(2)}}
	items := [2]Abi_Value{Val_Tuple{fields = fields0[:]}, Val_Tuple{fields = fields1[:]}}
	values := [2]Abi_Value{Val_Array{items = items[:]}, Val_String{value = "hello"}}
	call := ce_encode(t, bad_items, values[:])
	defer delete(call)
	view, status = custom_error_view_decode(&index, call)
	testing.expect_value(t, status, Custom_Error_View_Status.Ok)
	custom_error_view_destroy(&view)

	bad_offset := ce_copy_mut(call)
	defer delete(bad_offset)
	ce_write_word_u64(bad_offset, 4, 96)
	view, status = custom_error_view_decode(&index, bad_offset)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Offset &&
		view.definition == nil && len(view.values) == 0)
	bad_padding := ce_copy_mut(call)
	defer delete(bad_padding)
	bad_padding[len(bad_padding) - 1] = 1
	view, status = custom_error_view_decode(&index, bad_padding)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Padding && len(view.values) == 0)
	trailing := make([]u8, len(call) + 1)
	defer delete(trailing)
	copy(trailing, call)
	view, status = custom_error_view_decode(&index, trailing)
	testing.expect(t, status == .Malformed && view.error == .Invalid_Length && len(view.values) == 0)
	truncated := call[:len(call) - 1]
	view, status = custom_error_view_decode(&index, truncated)
	testing.expect(t, status == .Malformed && view.definition == nil && len(view.values) == 0)
}

@(private)
CE_Fail_Alloc_State :: struct {
	backing:   runtime.Allocator,
	remaining: int,
}

@(private)
ce_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^CE_Fail_Alloc_State)(allocator_data)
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
test_custom_error_view_oom_and_memory :: proc(t: ^testing.T) {
	contract: Contract_Abi
	defer contract_abi_destroy(&contract)
	entries: [5]Selector_Entry
	scratch: [512]u8
	index := ce_setup(t, &contract, entries[:], scratch[:])
	bad_items := ce_find_error(&contract, "BadItems")
	testing.expect(t, bad_items != nil)
	if bad_items == nil {
		return
	}
	fields0 := [2]Abi_Value{Val_Address{value = ce_addr(0x11)}, Val_Uint{value = types.u256_from_u64(1)}}
	fields1 := [2]Abi_Value{Val_Address{value = ce_addr(0x22)}, Val_Uint{value = types.u256_from_u64(2)}}
	items := [2]Abi_Value{Val_Tuple{fields = fields0[:]}, Val_Tuple{fields = fields1[:]}}
	values := [2]Abi_Value{Val_Array{items = items[:]}, Val_String{value = "oom"}}
	call := ce_encode(t, bad_items, values[:])
	defer delete(call)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fail_state := CE_Fail_Alloc_State{}
	fail_state.backing = mem.tracking_allocator(&track)
	fail_alloc := runtime.Allocator{procedure = ce_fail_alloc_proc, data = &fail_state}
	saw_oom, saw_ok := false, false
	for limit in 0 ..< 32 {
		mem.tracking_allocator_reset(&track)
		fail_state.remaining = limit
		view, status := custom_error_view_decode(&index, call, fail_alloc)
		if status == .Ok {
			saw_ok = true
			custom_error_view_destroy(&view, fail_alloc)
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			break
		}
		saw_oom = true
		testing.expect(t, status == .Alloc_Failed && view.error == .Alloc_Failed)
		testing.expect(t, view.definition == nil && len(view.values) == 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, saw_oom && saw_ok)

	input_types, terr := types_from_params(bad_items.inputs)
	testing.expect_value(t, terr, Error.None)
	defer delete(input_types)
	sig, serr := params_canonical_sig(bad_items.name, bad_items.inputs)
	testing.expect_value(t, serr, Error.None)
	defer delete(sig)
	sel := function_selector(sig)
	mem.tracking_allocator_reset(&track)
	ref_values, ref_err := decode_call(sel, input_types, call, mem.tracking_allocator(&track))
	ref_count := track.total_allocation_count
	ref_bytes := track.total_memory_allocated
	testing.expect_value(t, ref_err, Error.None)
	values_destroy(ref_values, mem.tracking_allocator(&track))
	testing.expect_value(t, track.current_memory_allocated, i64(0))

	mem.tracking_allocator_reset(&track)
	view, status := custom_error_view_decode(&index, call, mem.tracking_allocator(&track))
	view_count := track.total_allocation_count
	view_bytes := track.total_memory_allocated
	testing.expect_value(t, status, Custom_Error_View_Status.Ok)
	testing.expect(t, view_count == ref_count && view_bytes == ref_bytes)
	custom_error_view_destroy(&view, mem.tracking_allocator(&track))
	testing.expect_value(t, track.current_memory_allocated, i64(0))

	// Classification and malformed custom paths must not allocate.
	mem.tracking_allocator_reset(&track)
	tracked := mem.tracking_allocator(&track)
	error_types := [1]Abi_Type{Type_String{}}
	error_values := [1]Abi_Value{Val_String{value = "boom"}}
	standard_error, ederr := encode_call("Error(string)", error_types[:], error_values[:])
	testing.expect_value(t, ederr, Error.None)
	defer delete(standard_error)
	unknown_sel := function_selector("UnknownError()")
	unknown := [36]u8{}
	copy(unknown[:4], unknown_sel[:])
	bad_offset := ce_copy_mut(call)
	defer delete(bad_offset)
	ce_write_word_u64(bad_offset, 4, 96)
	short: [3]u8
	for data in ([][]u8{nil, short[:], standard_error, unknown[:], bad_offset}) {
		view, _ = custom_error_view_decode(&index, data, tracked)
		custom_error_view_destroy(&view, tracked)
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}
