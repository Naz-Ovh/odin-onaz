package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
async_mc3_addr :: proc(last: u8) -> types.Address {
	addr: types.Address
	for i in 0 ..< len(addr) {
		addr[i] = last
	}
	return addr
}

@(private, require_results)
async_mc3_result_wire :: proc(
	results: []Multicall3_Result_View,
	allocator := context.allocator,
) -> ([]u8, abi.Error) {
	components := [2]abi.Abi_Param{
		{name = "success", type = abi.Type_Bool{}},
		{name = "returnData", type = abi.Type_Bytes{}},
	}
	fields := make([][2]abi.Abi_Value, len(results), allocator)
	defer delete(fields, allocator)
	items := make([]abi.Abi_Value, len(results), allocator)
	defer delete(items, allocator)
	for result, i in results {
		fields[i][0] = abi.Abi_Value(abi.Val_Bool{value = result.success})
		fields[i][1] = abi.Abi_Value(abi.Val_Bytes{data = result.return_data})
		items[i] = abi.Abi_Value(abi.Val_Tuple{fields = fields[i][:]})
	}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Array{items = items})}
	tuple_type := abi.Abi_Type(abi.Type_Tuple{components = components[:]})
	array_type := abi.Abi_Type(abi.Type_Array{elem = &tuple_type})
	param_types := [1]abi.Abi_Type{array_type}
	return abi.encode_params(param_types[:], values[:], allocator)
}

@(private, require_results)
async_mc3_json_result :: proc(payload: []u8, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `"0x`)
	digits := types.HEX_DIGITS_LOWER
	for byte in payload {
		strings.write_byte(&b, digits[byte >> 4])
		strings.write_byte(&b, digits[byte & 0x0f])
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

@(private, require_results)
async_mc3_rpc_response :: proc(
	raw_result: string,
	id: u64,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_uint(&b, uint(id))
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, raw_result)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
async_mc3_test_delete_string :: proc(s: string, allocator := context.allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

@(private)
async_mc3_test_delete_bytes :: proc(s: []u8, allocator := context.allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

Async_Mc3_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
async_mc3_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Async_Mc3_Test_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := state.alloc_count
		state.alloc_count += 1
		if state.fail_at >= 0 && idx >= state.fail_at {
			return nil, .Out_Of_Memory
		}
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private, require_results)
async_mc3_test_allocator :: proc(state: ^Async_Mc3_Test_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = async_mc3_test_alloc_proc, data = state}
}

@(private)
async_mc3_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}


@(private)
async_mc3_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(abi.Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
async_mc3_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(Client_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
async_mc3_expect_decode_error :: proc(t: ^testing.T, err: Error, want: rpc.Decode_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(rpc.Decode_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
async_mc3_expect_types_error :: proc(t: ^testing.T, err: Error, want: types.Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(types.Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(test)
test_async_multicall3_request_wire_parity_and_explicit_fields :: proc(t: ^testing.T) {
	contract := async_mc3_addr(0x42)
	block := rpc.Block_Tag(u64(42))
	call_data := []u8{0x70, 0xa0, 0x82, 0x31}
	calls := []Multicall3_Call{{
		target        = async_mc3_addr(0x11),
		allow_failure = true,
		call_data     = call_data,
	}}
	q := Async_Multicall3_Query{contract = contract, calls = calls, block = block}
	encoded, eerr := multicall3_aggregate3_calldata(calls, context.allocator)
	testing.expect(t, eerr == nil)
	if eerr != nil {
		return
	}
	defer delete(encoded, context.allocator)

	s1, s1err := rpc.async_session_init(4)
	testing.expect(t, s1err == nil)
	defer rpc.async_session_destroy(&s1)
	id1, body1, b1err := async_multicall3_begin(&s1, &q)
	testing.expect(t, b1err == nil && id1 == 1)
	if b1err != nil {
		return
	}
	defer delete(body1, context.allocator)

	// Parity with the existing typed async eth_call descriptor and ABI path.
	s2, s2err := rpc.async_session_init(4)
	testing.expect(t, s2err == nil)
	defer rpc.async_session_destroy(&s2)
	q_call := Async_Call_Query{to = contract, calldata = encoded, block = block}
	id2, body2, b2err := async_read_begin(&s2, async_call_request(&q_call))
	testing.expect(t, b2err == nil && id2 == 1)
	if b2err != nil {
		return
	}
	defer delete(body2, context.allocator)
	testing.expect_value(t, string(body1), string(body2))
	testing.expect(t, strings.contains(string(body1), `"to":"0x4242424242424242424242424242424242424242"`))
	testing.expect(t, strings.ends_with(string(body1), `,"0x2a"]}`))

	// Browser adapter descriptor uses the same owned wire builder.
	req, rerr := async_multicall3_request(&q)
	testing.expect(t, rerr == nil)
	if rerr != nil {
		return
	}
	defer async_multicall3_request_destroy(&req)
	s3, s3err := rpc.async_session_init(4)
	testing.expect(t, s3err == nil)
	defer rpc.async_session_destroy(&s3)
	id3, body3, b3err := rpc.async_begin_builder(&s3, req.method, req.user, req.build)
	testing.expect(t, b3err == nil && id3 == 1)
	if b3err != nil {
		return
	}
	defer delete(body3, context.allocator)
	testing.expect_value(t, string(body3), string(body1))

	// Explicit contract and block are required; invalid queries touch nothing.
	missing_block := q
	missing_block.block = nil
	_, _, err_mb := async_multicall3_begin(&s1, &missing_block)
	if e, ok := err_mb.(Client_Error); !ok || e != .Invalid_Params {
		testing.expect(t, false)
	}
	zero_contract := q
	zero_contract.contract = {}
	_, _, err_zc := async_multicall3_begin(&s1, &zero_contract)
	if e, ok := err_zc.(Client_Error); !ok || e != .Invalid_Params {
		testing.expect(t, false)
	}
	_, err_nil := async_multicall3_request(nil)
	if e, ok := err_nil.(Client_Error); !ok || e != .Invalid_Params {
		testing.expect(t, false)
	}
	testing.expect_value(t, rpc.async_session_len(&s1), 1)
}

@(test)
test_async_multicall3_request_lifetimes_and_oom :: proc(t: ^testing.T) {
	target := async_mc3_addr(0x22)
	calls := []Multicall3_Call{{
		target        = target,
		allow_failure = false,
		call_data     = []u8{1, 2, 3},
	}}
	q := Async_Multicall3_Query{
		contract = async_mc3_addr(0x99),
		calls    = calls,
		block    = rpc.Block_Tag_Name.Safe,
	}

	// Prepared request owns calldata/state and releases everything on destroy.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	req, rerr := async_multicall3_request(&q, ta)
	testing.expect(t, rerr == nil && req.state != nil)
	if rerr == nil {
		testing.expect(t, len(track.allocation_map) == 2)
		async_multicall3_request_destroy(&req)
		testing.expect_value(t, req.state, nil)
		async_mc3_test_track_clean(t, &track)
	}

	// Every request allocation failure leaves no state and reports OOM.
	saw_failure := false
	saw_success := false
	for fail_at in 0 ..< 5 {
		track_oom: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track_oom, context.allocator)
		defer mem.tracking_allocator_destroy(&track_oom)
		backing := mem.tracking_allocator(&track_oom)
		state := Async_Mc3_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := async_mc3_test_allocator(&state)
		got, err := async_multicall3_request(&q, alloc)
		if err != nil {
			saw_failure = true
			testing.expect(t, got.state == nil)
		} else {
			saw_success = true
			async_multicall3_request_destroy(&got)
		}
		testing.expect_value(t, len(track_oom.allocation_map), 0)
		testing.expect_value(t, len(track_oom.bad_free_array), 0)
	}
	testing.expect(t, saw_failure && saw_success)

	// Native begin OOM unwinds calldata and pending session registration.
	saw_native_failure := false
	saw_native_success := false
	for fail_at in 0 ..< 20 {
		s, ierr := rpc.async_session_init(2, context.allocator)
		testing.expect(t, ierr == nil)
		track_n: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track_n, context.allocator)
		backing := mem.tracking_allocator(&track_n)
		state := Async_Mc3_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := async_mc3_test_allocator(&state)
		id, body, err := async_multicall3_begin(&s, &q, alloc)
		if err != nil {
			saw_native_failure = true
			testing.expect_value(t, len(body), 0)
			testing.expect_value(t, rpc.async_session_len(&s), 0)
		} else {
			saw_native_success = true
			testing.expect(t, id == 1)
			async_mc3_test_delete_bytes(body, alloc)
		}
		testing.expect_value(t, len(track_n.allocation_map), 0)
		testing.expect_value(t, len(track_n.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track_n)
		rpc.async_session_destroy(&s)
	}
	testing.expect(t, saw_native_failure && saw_native_success)
}

@(test)
test_async_multicall3_stale_ids_and_query_preservation :: proc(t: ^testing.T) {
	contract := async_mc3_addr(0x55)
	payload := []u8{1, 2, 3, 4}
	wire, werr := async_mc3_result_wire(
		[]Multicall3_Result_View{{success = true, return_data = payload}},
		context.allocator,
	)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	raw_result := async_mc3_json_result(wire, context.allocator)
	defer async_mc3_test_delete_string(raw_result, context.allocator)
	response := async_mc3_rpc_response(raw_result, 1, context.allocator)
	defer async_mc3_test_delete_string(response, context.allocator)
	q := Async_Multicall3_Query{
		contract = contract,
		calls    = []Multicall3_Call{{target = async_mc3_addr(0x11), allow_failure = false}},
		block    = rpc.Block_Tag_Name.Latest,
	}
	s, ierr := rpc.async_session_init(1)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	id, body, berr := async_multicall3_begin(&s, &q)
	testing.expect(t, berr == nil)
	if berr != nil {
		return
	}
	async_mc3_test_delete_bytes(body, context.allocator)

	// Invalid query does not consume the pending id.
	bad_q := q
	bad_q.block = nil
	_, bad_err := async_multicall3_complete(&s, &bad_q, id, response)
	if e, ok := bad_err.(Client_Error); !ok || e != .Invalid_Params {
		testing.expect(t, false)
	}
	testing.expect_value(t, rpc.async_session_len(&s), 1)

	res, cerr := async_multicall3_complete(&s, &q, id, response)
	testing.expect(t, cerr == nil)
	if cerr == nil {
		testing.expect_value(t, len(res.results), 1)
		testing.expect_value(t, string(res.results[0].return_data), string(payload))
		async_multicall3_result_destroy(&res)
	}
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Duplicate completion is stale and allocates nothing.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	stale, stale_err := async_multicall3_complete(&s, &q, id, response, ta)
	if e, ok := stale_err.(rpc.Transport_Error); !ok || e != .Not_Found {
		testing.expect(t, false)
	}
	testing.expect_value(t, len(stale.results), 0)
	testing.expect_value(t, len(track.allocation_map), 0)

	// Cancelled id is stale too.
	id2, body2, berr2 := async_multicall3_begin(&s, &q)
	testing.expect(t, berr2 == nil && id2 != id)
	if berr2 == nil {
		async_mc3_test_delete_bytes(body2, context.allocator)
		testing.expect(t, rpc.async_cancel(&s, id2))
		_, cancel_err := async_multicall3_complete(&s, &q, id2, response, ta)
		if e, ok := cancel_err.(rpc.Transport_Error); !ok || e != .Not_Found {
			testing.expect(t, false)
		}
	}
	testing.expect_value(t, len(track.allocation_map), 0)
}
