package ens

import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
Async_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
async_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Async_Test_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.alloc_count
		st.alloc_count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private, require_results)
async_test_allocator :: proc(state: ^Async_Test_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = async_test_alloc_proc, data = state}
}

@(private)
async_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private, require_results)
async_test_addr :: proc(t: ^testing.T, hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	testing.expect_value(t, err, types.Error.None)
	return addr
}

@(private, require_results)
async_rpc_response :: proc(id: u64, result_json: string) -> string {
	id_buf: [24]u8
	id_text, _ := strconv.write_uint(id_buf[:], id, 10)
	return strings.concatenate({
		`{"jsonrpc":"2.0","id":`,
		id_text,
		`,"result":`,
		result_json,
		`}`,
	})
}

@(private, require_results)
async_rpc_error_response :: proc(id: u64, message: string, data: string) -> string {
	id_buf: [24]u8
	id_text, _ := strconv.write_uint(id_buf[:], id, 10)
	if len(data) == 0 {
		return strings.concatenate({
			`{"jsonrpc":"2.0","id":`,
			id_text,
			`,"error":{"code":-32000,"message":"`,
			message,
			`"}}`,
		})
	}
	return strings.concatenate({
		`{"jsonrpc":"2.0","id":`,
		id_text,
		`,"error":{"code":-32000,"message":"`,
		message,
		`","data":"`,
		data,
		`"}}`,
	})
}

@(private, require_results)
async_make_text_resolve_hex :: proc(t: ^testing.T, value: string) -> string {
	inner_types := [1]abi.Abi_Type{abi.Type_String{}}
	inner_values := [1]abi.Abi_Value{abi.Val_String{value = value}}
	inner, ierr := abi.encode_params(inner_types[:], inner_values[:], context.allocator)
	testing.expect_value(t, ierr, abi.Error.None)
	defer delete(inner, context.allocator)
	resolver, _ := types.address_from_hex("0x394d8eb4a4fdf599384deab25f31d111d755c398")
	outer_types := [2]abi.Abi_Type{abi.Type_Bytes{}, abi.Type_Address{}}
	outer_values := [2]abi.Abi_Value{
		abi.Val_Bytes{data = inner},
		abi.Val_Address{value = resolver},
	}
	outer, oerr := abi.encode_params(outer_types[:], outer_values[:], context.allocator)
	testing.expect_value(t, oerr, abi.Error.None)
	defer delete(outer, context.allocator)
	return encode_hex(outer)
}

@(private, require_results)
async_make_reverse_empty_hex :: proc(t: ^testing.T) -> string {
	resolver, _ := types.address_from_hex("0x394d8eb4a4fdf599384deab25f31d111d755c398")
	pts := [3]abi.Abi_Type{abi.Type_String{}, abi.Type_Address{}, abi.Type_Address{}}
	vals := [3]abi.Abi_Value{
		abi.Val_String{value = ""},
		abi.Val_Address{value = resolver},
		abi.Val_Address{value = resolver},
	}
	out, oerr := abi.encode_params(pts[:], vals[:], context.allocator)
	testing.expect_value(t, oerr, abi.Error.None)
	defer delete(out, context.allocator)
	return encode_hex(out)
}
