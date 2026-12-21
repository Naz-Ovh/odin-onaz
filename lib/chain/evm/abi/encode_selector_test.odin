package abi

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
Encode_Selector_Fail_State :: struct {
	backing: runtime.Allocator,
}

@(private)
encode_selector_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Encode_Selector_Fail_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(test)
test_encode_call_selector_parity_buffers_and_errors :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "address", "uint256")
	defer destroy_types_test(param_types)
	values := []Abi_Value{
		Val_Address{value = address_fill_test(0x11)},
		Val_Uint{value = types.u256_from_u64(77)},
	}
	selector := function_selector("transfer(address,uint256)")
	with_sig, sig_err := encode_call("transfer(address,uint256)", param_types, values)
	testing.expect_value(t, sig_err, Error.None)
	defer delete(with_sig)
	with_sel, sel_err := encode_call_selector(selector, param_types, values)
	defer delete(with_sel)
	testing.expect_value(t, sel_err, Error.None)
	testing.expect(t, bytes_eq_test(with_sig, with_sel))
	testing.expect(t, with_sel[0] == selector[0] && with_sel[1] == selector[1] &&
		with_sel[2] == selector[2] && with_sel[3] == selector[3])

	buf: [128]u8
	buf_out, buf_err := encode_call_buf("transfer(address,uint256)", param_types, values, buf[:])
	testing.expect(t, buf_err == Error.None && bytes_eq_test(buf_out, with_sel))

	// Validation errors win over buffer-size errors in both shared and buffered paths.
	bad_types := [1]Abi_Type{Type_Uint{bits = 7}}
	bad_values := [1]Abi_Value{Val_Uint{value = types.u256_from_u64(1)}}
	_, bad_sel := encode_call_selector(selector, bad_types[:], bad_values[:])
	testing.expect_value(t, bad_sel, Error.Invalid_Type)
	_, bad_buf := encode_call_buf("f(uint7)", bad_types[:], bad_values[:], nil)
	testing.expect_value(t, bad_buf, Error.Invalid_Type)
	_, short_buf := encode_call_buf("transfer(address,uint256)", param_types, values, buf[:3])
	testing.expect_value(t, short_buf, Error.Buffer_Too_Small)
}

@(test)
test_encode_call_selector_allocations_and_oom :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "address", "uint256")
	defer destroy_types_test(param_types)
	values := []Abi_Value{
		Val_Address{value = address_fill_test(0x22)},
		Val_Uint{value = types.u256_from_u64(5)},
	}
	selector := function_selector("transfer(address,uint256)")

	track_sig: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_sig, context.allocator)
	defer mem.tracking_allocator_destroy(&track_sig)
	alloc_sig := mem.tracking_allocator(&track_sig)
	out_sig, sig_err := encode_call("transfer(address,uint256)", param_types, values, alloc_sig)
	testing.expect_value(t, sig_err, Error.None)
	testing.expect_value(t, track_sig.total_allocation_count, i64(1))
	testing.expect_value(t, track_sig.total_memory_allocated, i64(len(out_sig)))
	testing.expect_value(t, track_sig.current_memory_allocated, i64(len(out_sig)))
	delete(out_sig, alloc_sig)
	testing.expect_value(t, track_sig.current_memory_allocated, i64(0))

	track_sel: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_sel, context.allocator)
	defer mem.tracking_allocator_destroy(&track_sel)
	alloc_sel := mem.tracking_allocator(&track_sel)
	out_sel, sel_err := encode_call_selector(selector, param_types, values, alloc_sel)
	testing.expect_value(t, sel_err, Error.None)
	testing.expect_value(t, track_sel.total_allocation_count, i64(1))
	testing.expect_value(t, track_sel.total_memory_allocated, i64(len(out_sel)))
	delete(out_sel, alloc_sel)
	testing.expect_value(t, track_sel.current_memory_allocated, i64(0))

	fail_state := Encode_Selector_Fail_State{backing = context.allocator}
	fail_alloc := runtime.Allocator{procedure = encode_selector_fail_alloc_proc, data = &fail_state}
	_, sig_oom := encode_call("transfer(address,uint256)", param_types, values, fail_alloc)
	testing.expect_value(t, sig_oom, Error.Alloc_Failed)
	_, sel_oom := encode_call_selector(selector, param_types, values, fail_alloc)
	testing.expect_value(t, sel_oom, Error.Alloc_Failed)
}
