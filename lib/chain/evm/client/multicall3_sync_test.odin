package client

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

Mc_Sync_Test_Transport :: struct {
	response: string,
	entries:  [1]rpc.Mock_Entry,
}

@(private, require_results)
mcsync_test_make_client :: proc(st: ^Mc_Sync_Test_Transport) -> Client {
	st.entries[0] = rpc.Mock_Entry{method = "eth_call", params = "", response = st.response}
	return client_init(rpc.client_init(rpc.Mock_Transport{entries = st.entries[:]}))
}

@(private)
mcsync_test_addr :: proc(last: u8) -> types.Address {
	addr: types.Address
	for i in 0 ..< len(addr) {
		addr[i] = last
	}
	return addr
}

@(private, require_results)
mcsync_test_result_wire :: proc(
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
mcsync_test_response :: proc(
	raw_wire: []u8,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":1,"result":"0x`)
	digits := types.HEX_DIGITS_LOWER
	for byte in raw_wire {
		strings.write_byte(&b, digits[byte >> 4])
		strings.write_byte(&b, digits[byte & 0x0f])
	}
	strings.write_string(&b, `"}`)
	return strings.to_string(b)
}

@(private, require_results)
mcsync_test_mixed_fixture :: proc(
	allocator := context.allocator,
) -> (calls: []Multicall3_Call, response: string, ok: bool) {
	calls = make([]Multicall3_Call, 3, allocator)
	calls[0] = Multicall3_Call{target = mcsync_test_addr(1), allow_failure = true, call_data = []u8{0xa9, 0x05}}
	calls[1] = Multicall3_Call{target = mcsync_test_addr(2), allow_failure = true, call_data = []u8{0x70, 0xa0}}
	calls[2] = Multicall3_Call{target = mcsync_test_addr(3), allow_failure = false, call_data = []u8{}}
	payload_a := []u8{0x11, 0x22, 0x33}
	payload_b := []u8{0xde, 0xad, 0xbe, 0xef, 0x01}
	wire, werr := mcsync_test_result_wire([]Multicall3_Result_View{
		{success = true, return_data = payload_a},
		{success = false, return_data = payload_b},
		{success = true, return_data = nil},
	}, allocator)
	if werr != .None {
		delete(calls, allocator)
		return nil, "", false
	}
	response = mcsync_test_response(wire, allocator)
	delete(wire, allocator)
	return calls, response, true
}

Mc_Sync_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
mcsync_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Mc_Sync_Test_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		index := state.alloc_count
		state.alloc_count += 1
		if state.fail_at >= 0 && index >= state.fail_at {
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
mcsync_test_allocator :: proc(state: ^Mc_Sync_Test_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = mcsync_test_alloc_proc, data = state}
}

@(private, require_results)
mcsync_test_bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
mcsync_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_multicall3_sync_calldata_single_allocation_and_oom :: proc(t: ^testing.T) {
	calls, response, ok := mcsync_test_mixed_fixture(context.allocator)
	testing.expect(t, ok)
	if !ok {
		return
	}
	defer delete(calls, context.allocator)
	defer delete(response, context.allocator)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	calldata, cerr := multicall3_aggregate3_calldata(calls, ta)
	testing.expect(t, cerr == nil)
	if cerr == nil {
		testing.expect_value(t, track.total_allocation_count, i64(1))
		testing.expect_value(t, track.total_memory_allocated, i64(len(calldata)))
		testing.expect_value(t, track.peak_memory_allocated, i64(len(calldata)))
		delete(calldata, ta)
	}
	mcsync_test_track_clean(t, &track)

	fail_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&fail_track, context.allocator)
	defer mem.tracking_allocator_destroy(&fail_track)
	fail_state := Mc_Sync_Test_Alloc_State{
		backing = mem.tracking_allocator(&fail_track),
		fail_at = 0,
	}
	fail_alloc := mcsync_test_allocator(&fail_state)
	bad, berr := multicall3_aggregate3_calldata(calls, fail_alloc)
	testing.expect_value(t, len(bad), 0)
	re, is_client := berr.(Client_Error)
	testing.expect(t, is_client && re == .Alloc_Failed)
	mcsync_test_track_clean(t, &fail_track)
}

@(test)
test_multicall3_sync_decode_checked_and_policy :: proc(t: ^testing.T) {
	calls, response, ok := mcsync_test_mixed_fixture(context.allocator)
	testing.expect(t, ok)
	if !ok {
		return
	}
	defer delete(calls, context.allocator)
	defer delete(response, context.allocator)
	wire, werr := mcsync_test_result_wire([]Multicall3_Result_View{
		{success = true, return_data = []u8{0x11, 0x22, 0x33}},
		{success = false, return_data = []u8{0xde, 0xad, 0xbe, 0xef, 0x01}},
		{success = true, return_data = nil},
	}, context.allocator)
	testing.expect_value(t, werr, .None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)

	// Standalone checked decode preserves per-result ownership.
	results, derr := multicall3_decode_aggregate3(wire, context.allocator)
	testing.expect(t, derr == nil)
	if derr == nil {
		testing.expect_value(t, len(results), 3)
		if len(results) == 3 {
			testing.expect(t, results[0].success && !results[1].success && results[2].success)
			testing.expect(t, mcsync_test_bytes_equal(results[0].return_data, []u8{0x11, 0x22, 0x33}))
			testing.expect(t, mcsync_test_bytes_equal(results[1].return_data, []u8{0xde, 0xad, 0xbe, 0xef, 0x01}))
			testing.expect_value(t, len(results[2].return_data), 0)
		}
		slice := results
		multicall3_destroy_results(&slice, context.allocator)
	}

	// Trailing bytes are rejected by the checked decoder.
	trailing := make([]u8, len(wire) + 1, context.allocator)
	defer delete(trailing, context.allocator)
	copy(trailing, wire)
	_, trailing_err := multicall3_decode_aggregate3(trailing, context.allocator)
	te, is_abi := trailing_err.(abi.Error)
	testing.expect(t, is_abi && te == .Invalid_Length)

	transport := Mc_Sync_Test_Transport{response = response}
	client := mcsync_test_make_client(&transport)
	defer client_destroy(&client)

	legacy, lerr := multicall3_aggregate3(&client, calls)
	testing.expect(t, lerr == nil)
	if lerr == nil {
		testing.expect_value(t, len(legacy), 3)
		if len(legacy) == 3 {
			testing.expect(t, legacy[0].success && !legacy[1].success && legacy[2].success)
			testing.expect(t, mcsync_test_bytes_equal(legacy[0].return_data, []u8{0x11, 0x22, 0x33}))
			testing.expect(t, mcsync_test_bytes_equal(legacy[1].return_data, []u8{0xde, 0xad, 0xbe, 0xef, 0x01}))
		}
		slice := legacy
		multicall3_destroy_results(&slice, context.allocator)
	}

	owned, oerr := multicall3_aggregate3_owned_view(&client, calls)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		testing.expect_value(t, len(owned.results), 3)
		base := uintptr(raw_data(owned.bytes))
		for view in owned.results {
			if len(view.return_data) > 0 {
				ptr := uintptr(raw_data(view.return_data))
				testing.expect(t, ptr >= base && ptr + uintptr(len(view.return_data)) <= base + uintptr(len(owned.bytes)))
			}
		}
		async_multicall3_result_destroy(&owned, context.allocator)
	}

	// Disallowed failure and count mismatch follow the async policy.
	deny_transport := Mc_Sync_Test_Transport{response = response}
	deny_response, _ := mcsync_test_result_wire([]Multicall3_Result_View{
		{success = false, return_data = []u8{1, 2}},
	}, context.allocator)
	defer delete(deny_response, context.allocator)
	deny_text := mcsync_test_response(deny_response, context.allocator)
	defer delete(deny_text, context.allocator)
	deny_transport.response = deny_text
	deny_client := mcsync_test_make_client(&deny_transport)
	defer client_destroy(&deny_client)
	deny_calls := []Multicall3_Call{{target = mcsync_test_addr(9), allow_failure = false}}
	/* deny_response wire has one failed result; calls has one disallowed call */
	_, deny_err := multicall3_aggregate3(&deny_client, deny_calls)
	de, is_deny_client := deny_err.(Client_Error)
	testing.expect(t, is_deny_client && de == .Invalid_Params)
	count_calls := []Multicall3_Call{
		{target = mcsync_test_addr(9), allow_failure = true},
		{target = mcsync_test_addr(10), allow_failure = true},
	}
	_, count_err := multicall3_aggregate3_owned_view(&deny_client, count_calls)
	ae, is_count_abi := count_err.(abi.Error)
	testing.expect(t, is_count_abi && ae == .Invalid_Length)
}

@(test)
test_multicall3_sync_oom_and_owned_view_cleanup :: proc(t: ^testing.T) {
	calls, response, ok := mcsync_test_mixed_fixture(context.allocator)
	testing.expect(t, ok)
	if !ok {
		return
	}
	defer delete(calls, context.allocator)
	defer delete(response, context.allocator)
	wire, werr := mcsync_test_result_wire([]Multicall3_Result_View{
		{success = true, return_data = []u8{0x11, 0x22, 0x33}},
		{success = false, return_data = []u8{0xde, 0xad, 0xbe, 0xef, 0x01}},
		{success = true, return_data = nil},
	}, context.allocator)
	testing.expect_value(t, werr, .None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)

	// Decode OOM at every allocation leaves no state.
	count_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&count_track, context.allocator)
	count_state := Mc_Sync_Test_Alloc_State{backing = mem.tracking_allocator(&count_track), fail_at = -1}
	count_alloc := mcsync_test_allocator(&count_state)
	results, derr := multicall3_decode_aggregate3(wire, count_alloc)
	testing.expect(t, derr == nil)
	total_decode := count_state.alloc_count
	if derr == nil {
		slice := results
		multicall3_destroy_results(&slice, count_alloc)
	}
	mcsync_test_track_clean(t, &count_track)
	mem.tracking_allocator_destroy(&count_track)
	testing.expect(t, total_decode >= 3)

	for fail_at in 0 ..< total_decode {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		state := Mc_Sync_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_at,
		}
		alloc := mcsync_test_allocator(&state)
		bad, err := multicall3_decode_aggregate3(wire, alloc)
		testing.expect(t, err != nil && len(bad) == 0)
		mcsync_test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}

	// High-level legacy and owned-view OOM loops clean all partial state.
	transport := Mc_Sync_Test_Transport{response = response}
	client := mcsync_test_make_client(&transport)
	defer client_destroy(&client)
	for use_owned in 0 ..< 2 {
		count_track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&count_track2, context.allocator)
		state2 := Mc_Sync_Test_Alloc_State{
			backing = mem.tracking_allocator(&count_track2),
			fail_at = -1,
		}
		alloc2 := mcsync_test_allocator(&state2)
		if use_owned != 0 {
			owned, err := multicall3_aggregate3_owned_view(&client, calls, allocator = alloc2)
			testing.expect(t, err == nil)
			if err == nil {
				async_multicall3_result_destroy(&owned, alloc2)
			}
		} else {
			res, err := multicall3_aggregate3(&client, calls, allocator = alloc2)
			testing.expect(t, err == nil)
			if err == nil {
				slice := res
				multicall3_destroy_results(&slice, alloc2)
			}
		}
		total := state2.alloc_count
		mcsync_test_track_clean(t, &count_track2)
		mem.tracking_allocator_destroy(&count_track2)
		for fail_at in 0 ..< total {
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			state := Mc_Sync_Test_Alloc_State{
				backing = mem.tracking_allocator(&track),
				fail_at = fail_at,
			}
			alloc := mcsync_test_allocator(&state)
			if use_owned != 0 {
				owned, err := multicall3_aggregate3_owned_view(&client, calls, allocator = alloc)
				testing.expect(t, err != nil && len(owned.results) == 0 && len(owned.bytes) == 0)
			} else {
				res, err := multicall3_aggregate3(&client, calls, allocator = alloc)
				testing.expect(t, err != nil && len(res) == 0)
			}
			mcsync_test_track_clean(t, &track)
			mem.tracking_allocator_destroy(&track)
		}
	}
}

@(test)
test_multicall3_sync_alloc_time_compare :: proc(t: ^testing.T) {
	calls, response, ok := mcsync_test_mixed_fixture(context.allocator)
	testing.expect(t, ok)
	if !ok {
		return
	}
	defer delete(calls, context.allocator)
	defer delete(response, context.allocator)
	transport := Mc_Sync_Test_Transport{response = response}
	client := mcsync_test_make_client(&transport)
	defer client_destroy(&client)

	// Legacy vs owned-view allocation counts for one call.
	legacy_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&legacy_track, context.allocator)
	legacy_alloc := mem.tracking_allocator(&legacy_track)
	res, lerr := multicall3_aggregate3(&client, calls, allocator = legacy_alloc)
	testing.expect(t, lerr == nil)
	legacy_allocs := legacy_track.total_allocation_count
	if lerr == nil {
		slice := res
		multicall3_destroy_results(&slice, legacy_alloc)
	}
	mcsync_test_track_clean(t, &legacy_track)
	mem.tracking_allocator_destroy(&legacy_track)

	owned_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&owned_track, context.allocator)
	owned_alloc := mem.tracking_allocator(&owned_track)
	owned, oerr := multicall3_aggregate3_owned_view(&client, calls, allocator = owned_alloc)
	testing.expect(t, oerr == nil)
	owned_allocs := owned_track.total_allocation_count
	if oerr == nil {
		async_multicall3_result_destroy(&owned, owned_alloc)
	}
	mcsync_test_track_clean(t, &owned_track)
	mem.tracking_allocator_destroy(&owned_track)
	testing.expect(t, owned_allocs < legacy_allocs)

	ITERS :: 500
	sink: u64 = 0
	t0 := time.tick_now()
	for _ in 0 ..< ITERS {
		res2, err := multicall3_aggregate3(&client, calls)
		if err == nil {
			sink += u64(len(res2))
			slice := res2
			multicall3_destroy_results(&slice, context.allocator)
		}
	}
	legacy_ns := time.duration_seconds(time.tick_since(t0)) * 1.0e9 / f64(ITERS)
	t1 := time.tick_now()
	for _ in 0 ..< ITERS {
		owned2, err := multicall3_aggregate3_owned_view(&client, calls)
		if err == nil {
			sink += u64(len(owned2.results))
			async_multicall3_result_destroy(&owned2, context.allocator)
		}
	}
	owned_ns := time.duration_seconds(time.tick_since(t1)) * 1.0e9 / f64(ITERS)
	testing.expect(t, sink > 0)
	fmt.printfln(
		"multicall3 sync compare: legacy_allocs=%d owned_view_allocs=%d legacy_ns_op=%.1f owned_view_ns_op=%.1f",
		legacy_allocs, owned_allocs, legacy_ns, owned_ns,
	)
}
