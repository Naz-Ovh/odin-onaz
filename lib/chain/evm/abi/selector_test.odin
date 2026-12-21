package abi

import "core:mem"
import "core:testing"

SELECTOR_JSON_ABI: string = `[
{"type":"function","name":"setItems","inputs":[{"name":"items","type":"tuple[]","components":[{"name":"who","type":"address"},{"name":"amount","type":"uint256"}]},{"name":"note","type":"string"}],"outputs":[]},
{"type":"function","name":"alias","inputs":[{"name":"x","type":"uint"}],"outputs":[]},
{"type":"error","name":"BadItems","inputs":[{"name":"items","type":"tuple[]","components":[{"name":"who","type":"address"},{"name":"amount","type":"uint256"}]}]}
]`

@(test)
test_selector_one_off_lookup_overloads_collisions_and_scratch :: proc(t: ^testing.T) {
	f256 := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	f8 := [1]Abi_Param{{type = Type_Uint{bits = 8}}}
	overloads := [2]Abi_Function{
		{name = "f", inputs = f256[:]},
		{name = "f", inputs = f8[:]},
	}
	ov_contract := Contract_Abi{functions = overloads[:]}
	sel_f256 := function_selector("f(uint256)")
	sel_f8 := function_selector("f(uint8)")
	unknown_f := function_selector("f(uint128)")
	scratch: [128]u8
	fn, status := selector_lookup_function(&ov_contract, sel_f256[:], scratch[:])
	testing.expect(t, status == .Found && fn == &overloads[0])
	fn, status = selector_lookup_function(&ov_contract, sel_f8[:], scratch[:])
	testing.expect(t, status == .Found && fn == &overloads[1])
	fn, status = selector_lookup_function(&ov_contract, unknown_f[:], scratch[:])
	testing.expect(t, status == .Unknown && fn == nil)

	burn_param := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	collate_param := [1]Abi_Param{{type = Type_Fixed_Bytes{len = 16}}}
	collision := [2]Abi_Function{
		{name = "burn", inputs = burn_param[:]},
		{name = "collate_propagate_storage", inputs = collate_param[:]},
	}
	burn_sel := function_selector("burn(uint256)")
	testing.expect(t, burn_sel == function_selector("collate_propagate_storage(bytes16)"))
	collision_contract := Contract_Abi{functions = collision[:]}
	fn, status = selector_lookup_function(&collision_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Ambiguous && fn == nil)
	reversed := [2]Abi_Function{collision[1], collision[0]}
	reversed_contract := Contract_Abi{functions = reversed[:]}
	fn, status = selector_lookup_function(&reversed_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Ambiguous && fn == nil)
	dups := [2]Abi_Function{
		{name = "burn", inputs = burn_param[:]},
		{name = "burn", inputs = burn_param[:]},
	}
	dup_contract := Contract_Abi{functions = dups[:]}
	fn, status = selector_lookup_function(&dup_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Ambiguous && fn == nil)
	single := [1]Abi_Function{{name = "burn", inputs = burn_param[:]}}
	single_contract := Contract_Abi{functions = single[:]}
	fn, status = selector_lookup_function(&single_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Found && fn == &single[0])

	error_collision := [2]Abi_Error{
		{name = "burn", inputs = burn_param[:]},
		{name = "collate_propagate_storage", inputs = collate_param[:]},
	}
	error_contract := Contract_Abi{errors = error_collision[:]}
	er, estatus := selector_lookup_error(&error_contract, burn_sel[:], scratch[:])
	testing.expect(t, estatus == .Ambiguous && er == nil)
	er, estatus = selector_lookup_error(&single_contract, burn_sel[:], scratch[:])
	testing.expect(t, estatus == .Unknown && er == nil)
	fn, status = selector_lookup_function(&error_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Unknown && fn == nil)
	single_error := [1]Abi_Error{{name = "burn", inputs = burn_param[:]}}
	single_error_contract := Contract_Abi{errors = single_error[:]}
	er, estatus = selector_lookup_error(&single_error_contract, burn_sel[:], scratch[:])
	testing.expect(t, estatus == .Found && er == &single_error[0])

	short: [3]u8
	long: [5]u8
	empty: []u8
	fn, status = selector_lookup_function(&single_contract, nil, scratch[:])
	testing.expect(t, status == .Invalid_Selector && fn == nil)
	fn, status = selector_lookup_function(&single_contract, empty, scratch[:])
	testing.expect(t, status == .Invalid_Selector && fn == nil)
	fn, status = selector_lookup_function(&single_contract, short[:], scratch[:])
	testing.expect(t, status == .Invalid_Selector && fn == nil)
	fn, status = selector_lookup_function(&single_contract, long[:], scratch[:])
	testing.expect(t, status == .Invalid_Selector && fn == nil)
	er, estatus = selector_lookup_error(&single_error_contract, short[:], scratch[:])
	testing.expect(t, estatus == .Invalid_Selector && er == nil)
	fn, status = selector_lookup_function(nil, burn_sel[:], scratch[:])
	testing.expect(t, status == .Unknown && fn == nil)
	fn, status = selector_lookup_function(nil, short[:], scratch[:])
	testing.expect(t, status == .Invalid_Selector && fn == nil)
	empty_contract: Contract_Abi
	fn, status = selector_lookup_function(&empty_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Unknown && fn == nil)

}

@(test)
test_selector_invalid_definitions_and_exact_scratch :: proc(t: ^testing.T) {
	burn_param := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	burn_sel := function_selector("burn(uint256)")
	single := [1]Abi_Function{{name = "burn", inputs = burn_param[:]}}
	single_contract := Contract_Abi{functions = single[:]}
	scratch: [64]u8
	bad_name := [1]Abi_Function{{name = "not a name"}}
	bad_name_contract := Contract_Abi{functions = bad_name[:]}
	fn, status := selector_lookup_function(&bad_name_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Invalid_Definition && fn == nil)
	bad_type_param := [1]Abi_Param{{type = Type_Uint{bits = 7}}}
	bad_type := [1]Abi_Function{{name = "f", inputs = bad_type_param[:]}}
	bad_type_contract := Contract_Abi{functions = bad_type[:]}
	fn, status = selector_lookup_function(&bad_type_contract, burn_sel[:], scratch[:])
	testing.expect(t, status == .Invalid_Definition && fn == nil)
	bad_error := [1]Abi_Error{{name = "bad name"}}
	bad_error_contract := Contract_Abi{errors = bad_error[:]}
	er, estatus := selector_lookup_error(&bad_error_contract, burn_sel[:], scratch[:])
	testing.expect(t, estatus == .Invalid_Definition && er == nil)
	bad_error_type := [1]Abi_Error{{name = "Bad", inputs = bad_type_param[:]}}
	bad_error_type_contract := Contract_Abi{errors = bad_error_type[:]}
	er, estatus = selector_lookup_error(&bad_error_type_contract, burn_sel[:], scratch[:])
	testing.expect(t, estatus == .Invalid_Definition && er == nil)

	required, req_status := selector_functions_required_scratch(single_contract.functions)
	testing.expect(t, req_status == .Ok && required == len("burn(uint256)"))
	fn, status = selector_lookup_function(&single_contract, burn_sel[:], scratch[:required - 1])
	testing.expect(t, status == .Buffer_Too_Small && fn == nil)
	fn, status = selector_lookup_function(&single_contract, burn_sel[:], scratch[:required])
	testing.expect(t, status == .Found && fn == &single[0])
	// Byte-aligned view of exactly the live array, used only to test rejection before writes.
	alias_bytes := ([^]u8)(raw_data(single_contract.functions))[:len(single_contract.functions) * size_of(Abi_Function)]
	fn, status = selector_lookup_function(&single_contract, burn_sel[:], alias_bytes)
	testing.expect(t, status == .Aliasing && fn == nil)
}

@(test)
test_selector_index_build_lookup_collisions_and_failures :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(Selector_Entry), 8)
	burn_param := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	collate_param := [1]Abi_Param{{type = Type_Fixed_Bytes{len = 16}}}
	burn_sel := function_selector("burn(uint256)")
	collision := [2]Abi_Function{
		{name = "burn", inputs = burn_param[:]},
		{name = "collate_propagate_storage", inputs = collate_param[:]},
	}
	entries: [2]Selector_Entry
	scratch: [64]u8
	should_scratch, req_status := selector_functions_required_scratch(collision[:])
	testing.expect(t, req_status == .Ok && should_scratch == 34)
	idx, status := selector_index_build_functions(collision[:], entries[:], scratch[:should_scratch])
	testing.expect(t, status == .Ok && len(idx.definitions) == 2 && len(idx.entries) == 2)
	testing.expect(t, entries[0].selector == entries[1].selector && entries[0].ordinal != entries[1].ordinal)
	fn, lstatus := selector_index_lookup_function(&idx, burn_sel[:])
	testing.expect(t, lstatus == .Ambiguous && fn == nil)
	unknown_sel := function_selector("missing()")
	fn, lstatus = selector_index_lookup_function(&idx, unknown_sel[:])
	testing.expect(t, lstatus == .Unknown && fn == nil)
	short: [3]u8
	fn, lstatus = selector_index_lookup_function(&idx, short[:])
	testing.expect(t, lstatus == .Invalid_Selector && fn == nil)
	fn, lstatus = selector_index_lookup_function(nil, burn_sel[:])
	testing.expect(t, lstatus == .Invalid_Index && fn == nil)
	zero_index: Function_Selector_Index
	fn, lstatus = selector_index_lookup_function(&zero_index, burn_sel[:])
	testing.expect(t, lstatus == .Unknown && fn == nil)

	f256 := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	f8 := [1]Abi_Param{{type = Type_Uint{bits = 8}}}
	overloads := [2]Abi_Function{
		{name = "f", inputs = f256[:]},
		{name = "f", inputs = f8[:]},
	}
	ov_entries: [2]Selector_Entry
	ov_required, ov_req_status := selector_functions_required_scratch(overloads[:])
	testing.expect(t, ov_req_status == .Ok)
	ov_idx, ov_status := selector_index_build_functions(
		overloads[:], ov_entries[:], scratch[:ov_required],
	)
	testing.expect(t, ov_status == .Ok)
	sel_f256 := function_selector("f(uint256)")
	sel_f8 := function_selector("f(uint8)")
	fn, lstatus = selector_index_lookup_function(&ov_idx, sel_f256[:])
	testing.expect(t, lstatus == .Found && fn == &overloads[0])
	fn, lstatus = selector_index_lookup_function(&ov_idx, sel_f8[:])
	testing.expect(t, lstatus == .Found && fn == &overloads[1])

	single := [1]Abi_Function{{name = "burn", inputs = burn_param[:]}}
	single_entries: [1]Selector_Entry
	single_required, single_req := selector_functions_required_scratch(single[:])
	testing.expect(t, single_req == .Ok)
	single_idx, single_status := selector_index_build_functions(
		single[:], single_entries[:], scratch[:single_required],
	)
	testing.expect(t, single_status == .Ok)
	fn, lstatus = selector_index_lookup_function(&single_idx, burn_sel[:])
	testing.expect(t, lstatus == .Found && fn == &single[0])
	saved_entry := single_entries[0]
	single_entries[0].ordinal = 1
	fn, lstatus = selector_index_lookup_function(&single_idx, burn_sel[:])
	testing.expect(t, lstatus == .Invalid_Index && fn == nil)
	single_entries[0] = saved_entry
	short_idx := single_idx
	short_idx.entries = single_entries[:0]
	fn, lstatus = selector_index_lookup_function(&short_idx, burn_sel[:])
	testing.expect(t, lstatus == .Invalid_Index && fn == nil)

}

@(test)
test_selector_index_preflight_errors :: proc(t: ^testing.T) {
	burn_param := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	single := [1]Abi_Function{{name = "burn", inputs = burn_param[:]}}
	single_required := len("burn(uint256)")
	scratch: [64]u8
	// Failure paths must not publish an index or modify entries.
	sentinel := [2]Selector_Entry{{selector = {1, 2, 3, 4}, ordinal = 77},
		{selector = {5, 6, 7, 8}, ordinal = 88}}
	bad_entries := sentinel
	bad_name := [2]Abi_Function{
		{name = "burn", inputs = burn_param[:]},
		{name = "not a name"},
	}
	bad_idx, bad_status := selector_index_build_functions(
		bad_name[:], bad_entries[:], scratch[:single_required],
	)
	testing.expect(t, bad_status == .Invalid_Definition)
	testing.expect(t, bad_idx.definitions == nil && bad_idx.entries == nil)
	testing.expect(t, bad_entries == sentinel)
	small_entries := sentinel
	small_idx, small_status := selector_index_build_functions(
		single[:1], small_entries[:1], scratch[:single_required - 1],
	)
	testing.expect(t, small_status == .Buffer_Too_Small)
	testing.expect(t, small_idx.definitions == nil && small_idx.entries == nil)
	testing.expect(t, small_entries == sentinel)
	len_idx, len_status := selector_index_build_functions(
		single[:], bad_entries[:0], scratch[:single_required],
	)
	testing.expect(t, len_status == .Invalid_Index)
	testing.expect(t, len_idx.definitions == nil && len_idx.entries == nil)
	testing.expect(t, bad_entries == sentinel)
	// Byte-aligned view spans the live sentinel array; alias rejection must precede writes.
	alias_dst := ([^]u8)(raw_data(sentinel[:]))[:len(sentinel) * size_of(Selector_Entry)]
	alias_idx, alias_status := selector_index_build_functions(
		single[:1], sentinel[:1], alias_dst,
	)
	testing.expect(t, alias_status == .Aliasing)
	testing.expect(t, alias_idx.definitions == nil && alias_idx.entries == nil)
	testing.expect(t, sentinel == bad_entries)

}

@(test)
test_selector_custom_error_index :: proc(t: ^testing.T) {
	burn_param := [1]Abi_Param{{type = Type_Uint{bits = 256}}}
	collate_param := [1]Abi_Param{{type = Type_Fixed_Bytes{len = 16}}}
	burn_sel := function_selector("burn(uint256)")
	scratch: [64]u8
	err_collision := [2]Abi_Error{
		{name = "burn", inputs = burn_param[:]},
		{name = "collate_propagate_storage", inputs = collate_param[:]},
	}
	err_entries: [2]Selector_Entry
	err_required, err_req := selector_errors_required_scratch(err_collision[:])
	testing.expect(t, err_req == .Ok && err_required == 34)
	err_idx, err_status := selector_index_build_errors(
		err_collision[:], err_entries[:], scratch[:err_required],
	)
	testing.expect(t, err_status == .Ok)
	er, estatus := selector_index_lookup_error(&err_idx, burn_sel[:])
	testing.expect(t, estatus == .Ambiguous && er == nil)
	single_err := [1]Abi_Error{{name = "burn", inputs = burn_param[:]}}
	single_err_entries: [1]Selector_Entry
	single_err_required, single_err_req := selector_errors_required_scratch(single_err[:])
	testing.expect(t, single_err_req == .Ok && single_err_required == 13)
	single_err_idx, single_err_status := selector_index_build_errors(
		single_err[:], single_err_entries[:], scratch[:single_err_required],
	)
	testing.expect(t, single_err_status == .Ok)
	er, estatus = selector_index_lookup_error(&single_err_idx, burn_sel[:])
	testing.expect(t, estatus == .Found && er == &single_err[0])
	er, estatus = selector_index_lookup_error(nil, burn_sel[:])
	testing.expect(t, estatus == .Invalid_Index && er == nil)
}

@(test)
test_selector_canonical_tuples_required_scratch_and_no_heap :: proc(t: ^testing.T) {
	contract, err := parse_json_abi(transmute([]u8)SELECTOR_JSON_ABI)
	testing.expect_value(t, err, Error.None)
	defer contract_abi_destroy(&contract)
	fn_required, fn_req_status := selector_functions_required_scratch(contract.functions)
	testing.expect_value(t, fn_req_status, .Ok)
	err_required, err_req_status := selector_errors_required_scratch(contract.errors)
	testing.expect_value(t, err_req_status, .Ok)
	fn_sig, fn_sig_err := function_canonical_sig(contract.functions[0])
	testing.expect_value(t, fn_sig_err, Error.None)
	testing.expect_value(t, fn_required, len(fn_sig))
	delete(fn_sig, context.allocator)
	err_sig, err_sig_err := params_canonical_sig(
		contract.errors[0].name, contract.errors[0].inputs,
	)
	testing.expect_value(t, err_sig_err, Error.None)
	testing.expect_value(t, err_required, len(err_sig))
	delete(err_sig, context.allocator)

	scratch: [128]u8
	sel_items := function_selector("setItems((address,uint256)[],string)")
	fn, status := selector_lookup_function(&contract, sel_items[:], scratch[:fn_required])
	testing.expect(t, status == .Found && fn == &contract.functions[0])
	fn, status = selector_lookup_function(&contract, sel_items[:], scratch[:fn_required - 1])
	testing.expect(t, status == .Buffer_Too_Small && fn == nil)
	sel_alias := function_selector("alias(uint256)")
	fn, status = selector_lookup_function(&contract, sel_alias[:], scratch[:fn_required])
	testing.expect(t, status == .Found && fn == &contract.functions[1])
	missing_sel := function_selector("missing()")
	fn, status = selector_lookup_function(&contract, missing_sel[:], scratch[:fn_required])
	testing.expect(t, status == .Unknown && fn == nil)
	sel_error := function_selector("BadItems((address,uint256)[])")
	er, estatus := selector_lookup_error(&contract, sel_error[:], scratch[:err_required])
	testing.expect(t, estatus == .Found && er == &contract.errors[0])

	fn_entries: [2]Selector_Entry
	er_entries: [1]Selector_Entry
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	previous_allocator := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = previous_allocator

	fn_idx, fn_idx_status := selector_index_build_functions(
		contract.functions, fn_entries[:], scratch[:fn_required],
	)
	testing.expect(t, fn_idx_status == .Ok)
	fn, status = selector_index_lookup_function(&fn_idx, sel_items[:])
	testing.expect(t, status == .Found && fn == &contract.functions[0])
	fn, status = selector_index_lookup_function(&fn_idx, sel_alias[:])
	testing.expect(t, status == .Found && fn == &contract.functions[1])
	fn, status = selector_lookup_function(&contract, sel_items[:], scratch[:fn_required])
	testing.expect(t, status == .Found && fn == &contract.functions[0])
	er_idx, er_idx_status := selector_index_build_errors(
		contract.errors, er_entries[:], scratch[:err_required],
	)
	testing.expect(t, er_idx_status == .Ok)
	er, estatus = selector_index_lookup_error(&er_idx, sel_error[:])
	testing.expect(t, estatus == .Found && er == &contract.errors[0])
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_selector_index_lifetime_scratch_reuse_and_rebind :: proc(t: ^testing.T) {
	defs_a := [1]Abi_Function{{name = "alpha"}}
	defs_b := [1]Abi_Function{{name = "beta"}}
	entries: [1]Selector_Entry
	scratch: [64]u8
	alpha_sel := function_selector("alpha()")
	beta_sel := function_selector("beta()")
	required_a, req_a := selector_functions_required_scratch(defs_a[:])
	required_b, req_b := selector_functions_required_scratch(defs_b[:])
	testing.expect(t, req_a == .Ok && req_b == .Ok && required_a == 7 && required_b == 6)
	idx_a, status_a := selector_index_build_functions(
		defs_a[:], entries[:], scratch[:required_a],
	)
	testing.expect(t, status_a == .Ok)
	fn, lstatus := selector_index_lookup_function(&idx_a, alpha_sel[:])
	testing.expect(t, lstatus == .Found && fn == &defs_a[0])
	fn, lstatus = selector_index_lookup_function(&idx_a, beta_sel[:])
	testing.expect(t, lstatus == .Unknown && fn == nil)
	for i in 0 ..< len(scratch) {
		scratch[i] = 0
	}
	fn, lstatus = selector_index_lookup_function(&idx_a, alpha_sel[:])
	testing.expect(t, lstatus == .Found && fn == &defs_a[0])

	// Reusing entries requires invalidating every live index that aliases them.
	idx_a = {}
	idx_b, status_b := selector_index_build_functions(
		defs_b[:], entries[:], scratch[:required_b],
	)
	testing.expect(t, status_b == .Ok)
	fn, lstatus = selector_index_lookup_function(&idx_b, beta_sel[:])
	testing.expect(t, lstatus == .Found && fn == &defs_b[0])
	fn, lstatus = selector_index_lookup_function(&idx_b, alpha_sel[:])
	testing.expect(t, lstatus == .Unknown && fn == nil)
	testing.expect_value(t, defs_a[0].name, "alpha")
	testing.expect_value(t, defs_b[0].name, "beta")
}
