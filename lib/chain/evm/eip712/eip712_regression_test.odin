package eip712

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(test)
test_array_then_direct_field_is_not_cyclic :: proc(t: ^testing.T) {
	defs := []Struct_Def{
		{
			name   = "A",
			fields = []Field{
				{name = "ds", type = "D[]"},
				{name = "d", type = "D"},
			},
		},
		{
			name   = "D",
			fields = []Field{
				{name = "x", type = "uint256"},
			},
		},
	}
	leaf := Val_Struct{
		fields = []Named_Value{
			{name = "x", value = Val_Uint{value = types.u256_from_u64(1)}},
		},
	}
	msg := Val_Struct{
		fields = []Named_Value{
			{name = "ds", value = Val_Array{items = []Value{leaf}}},
			{name = "d", value = leaf},
		},
	}
	h, err := hash_struct(defs, "A", msg)
	testing.expect_value(t, err, Error.None)
	// ethers v6 TypedDataEncoder.hashStruct("A", types, value) (ethers 6.18.0).
	expect_hash_hex(t, h, "0xd946ecbe2a793e6526a8d59f81c2481c6832125b71c9e55d5cd8d3a80e95a7ed")
}

@(test)
test_array_element_direct_cycle_still_rejected :: proc(t: ^testing.T) {
	defs := []Struct_Def{
		{name = "A", fields = []Field{{name = "items", type = "B[]"}}},
		{name = "B", fields = []Field{{name = "self", type = "B"}}},
	}
	item := Val_Struct{fields = []Named_Value{
		{name = "self", value = Val_Struct{}},
	}}
	msg := Val_Struct{fields = []Named_Value{
		{name = "items", value = Val_Array{items = []Value{item}}},
	}}
	_, err := hash_struct(defs, "A", msg)
	testing.expect_value(t, err, Error.Cyclic_Type)
}

@(test)
test_malformed_field_entry_does_not_leak :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	payload := `{"types":{"EIP712Domain":[{"name":"chainId","type":"uint256"}],"W":[{"name":"v"}]},"primaryType":"W","domain":{"chainId":1},"message":{"v":1}}`
	td, err := parse_typed_data_json(transmute([]u8)payload, alloc)
	testing.expect_value(t, err, Error.Invalid_Json)
	if err == .None {
		typed_data_destroy(&td, alloc)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, 0)
}

@(test)
test_noncanonical_primitive_spellings_reject :: proc(t: ^testing.T) {
	bad := []string{
		"uint08", "uint008", "uint0256",
		"int08", "int0016",
		"bytes01", "bytes032",
	}
	for name in bad {
		_, err := classify_base(name)
		testing.expectf(t, err == Error.Invalid_Type, "%s should reject, got %v", name, err)
	}
	good := []string{"uint8", "uint256", "int8", "int256", "bytes1", "bytes32", "uint", "int"}
	for name in good {
		_, err := classify_base(name)
		testing.expectf(t, err == Error.None, "%s should accept, got %v", name, err)
	}
}

@(private)
EIP712_Fail_Alloc_State :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
}

@(private)
eip712_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^EIP712_Fail_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.count
		st.count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
eip712_fail_allocator :: proc(st: ^EIP712_Fail_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = eip712_fail_alloc_proc, data = st}
}

@(private, require_results)
eip712_large_schema_payload :: proc() -> string {
	b := strings.builder_make()
	_, _ = strings.write_string(&b, `{"types":{"EIP712Domain":[{"name":"chainId","type":"uint256"}]`)
	for i in 0 ..< 20 {
		_, _ = strings.write_string(&b, `,"T`)
		_, _ = strings.write_uint(&b, uint(i))
		_, _ = strings.write_string(&b, `":[{"name":"v","type":"uint256"}]`)
	}
	_, _ = strings.write_string(&b, `},"primaryType":"T0","domain":{"chainId":1},"message":{"v":1}}`)
	return strings.to_string(b)
}

@(private)
eip712_sweep_hash_alloc_failures :: proc(
	t: ^testing.T,
	td: Typed_Data,
	want: types.Hash,
) {
	count_state := EIP712_Fail_Alloc_State{backing = context.allocator, fail_at = -1}
	count_alloc := eip712_fail_allocator(&count_state)
	ok_hash, ok_err := typed_data_signing_hash(td, count_alloc)
	testing.expect_value(t, ok_err, Error.None)
	testing.expect(t, ok_hash == want)
	total := count_state.count
	testing.expect(t, total > 0)
	for fail_idx in 0 ..< total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := EIP712_Fail_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := eip712_fail_allocator(&fail_state)
		got, err := typed_data_signing_hash(td, fail_alloc)
		testing.expectf(t, err == Error.Alloc_Failed, "fail_at=%d returned %v", fail_idx, err)
		if err == Error.None {
			testing.expectf(t, got == want, "fail_at=%d returned a different hash", fail_idx)
		} else {
			testing.expect_value(t, got, types.Hash{})
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, track.current_memory_allocated, 0)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_typed_data_hash_allocation_failure_sweep :: proc(t: ^testing.T) {
	mail_payload, _ := strings.concatenate([]string{MAIL_JSON_HEAD, "1", MAIL_JSON_TAIL})
	defer delete(mail_payload)
	{
		td, err := parse_typed_data_json(transmute([]u8)mail_payload)
		testing.expect_value(t, err, Error.None)
		defer typed_data_destroy(&td)
		want, herr := typed_data_signing_hash(td)
		testing.expect_value(t, herr, Error.None)
		expect_hash_hex(t, want, MAIL_SIGNING_HASH)
		eip712_sweep_hash_alloc_failures(t, td, want)
	}
	{
		td, err := parse_typed_data_json(transmute([]u8)string(PERMIT_JSON))
		testing.expect_value(t, err, Error.None)
		defer typed_data_destroy(&td)
		want, herr := typed_data_signing_hash(td)
		testing.expect_value(t, herr, Error.None)
		eip712_sweep_hash_alloc_failures(t, td, want)
	}
	{
		td, err := parse_typed_data_json(transmute([]u8)string(BATCH_JSON))
		testing.expect_value(t, err, Error.None)
		defer typed_data_destroy(&td)
		want, herr := typed_data_signing_hash(td)
		testing.expect_value(t, herr, Error.None)
		eip712_sweep_hash_alloc_failures(t, td, want)
	}
	large_payload := eip712_large_schema_payload()
	defer delete(large_payload)
	{
		td, err := parse_typed_data_json(transmute([]u8)large_payload)
		testing.expect_value(t, err, Error.None)
		defer typed_data_destroy(&td)
		want, herr := typed_data_signing_hash(td)
		testing.expect_value(t, herr, Error.None)
		eip712_sweep_hash_alloc_failures(t, td, want)
	}
}
