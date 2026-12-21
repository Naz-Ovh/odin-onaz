package client

import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"

@(private, require_results)
async_mc3_test_query :: proc(calls: []Multicall3_Call) -> Async_Multicall3_Query {
	return Async_Multicall3_Query{
		contract = async_mc3_addr(0x88),
		calls    = calls,
		block    = rpc.Block_Tag_Name.Latest,
	}
}

@(test)
test_async_multicall3_mixed_owned_results_and_no_per_result_copies :: proc(t: ^testing.T) {
	word: [32]u8
	for i in 0 ..< len(word) {
		word[i] = u8(i + 1)
	}
	failure := []u8{0x08, 0xc3, 0x79, 0xa0, 0xde, 0xad, 0xbe, 0xef, 1, 2}
	want := []Multicall3_Result_View{
		{success = true, return_data = word[:]},
		{success = false, return_data = failure},
		{success = true, return_data = nil},
	}
	calls := []Multicall3_Call{
		{target = async_mc3_addr(1), allow_failure = true},
		{target = async_mc3_addr(2), allow_failure = true},
		{target = async_mc3_addr(3), allow_failure = false},
	}
	q := async_mc3_test_query(calls)
	wire, werr := async_mc3_result_wire(want, context.allocator)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	response := async_mc3_json_result(wire, context.allocator)
	defer async_mc3_test_delete_string(response, context.allocator)

	// Owned decode uses two allocations total regardless of result count.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	owned, oerr := async_multicall3_decode_owned(&q, response, ta)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		testing.expect_value(t, len(owned.results), 3)
		testing.expect_value(t, len(track.allocation_map), 2)
		testing.expect_value(t, track.total_allocation_count, i64(2))
		base := uintptr(raw_data(owned.bytes))
		for i in 0 ..< 3 {
			testing.expect_value(t, owned.results[i].success, want[i].success)
			testing.expect_value(t, string(owned.results[i].return_data), string(want[i].return_data))
			if len(owned.results[i].return_data) > 0 {
				ptr := uintptr(raw_data(owned.results[i].return_data))
				testing.expect(t, ptr >= base && ptr + uintptr(len(owned.results[i].return_data)) <= base + uintptr(len(owned.bytes)))
			}
		}
		// Failure data remains retained until explicit destroy.
		testing.expect_value(t, string(owned.results[1].return_data), string(failure))
		async_multicall3_result_destroy(&owned, ta)
		testing.expect_value(t, len(owned.results), 0)
		testing.expect_value(t, len(owned.bytes), 0)
		async_mc3_test_track_clean(t, &track)
	}
}

@(test)
test_async_multicall3_borrowed_decode_no_alloc_and_scratch_lifetimes :: proc(t: ^testing.T) {
	word: [20]u8
	for i in 0 ..< len(word) {
		word[i] = u8(0x30 + i)
	}
	failure := []u8{0xaa, 0xbb, 0xcc}
	want := []Multicall3_Result_View{
		{success = false, return_data = failure},
		{success = true, return_data = word[:]},
	}
	calls := []Multicall3_Call{
		{target = async_mc3_addr(1), allow_failure = true},
		{target = async_mc3_addr(2), allow_failure = false},
	}
	q := async_mc3_test_query(calls)
	wire, werr := async_mc3_result_wire(want, context.allocator)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	response := async_mc3_json_result(wire, context.allocator)
	defer async_mc3_test_delete_string(response, context.allocator)
	bytes_buf: [512]u8
	views_buf: [2]Multicall3_Result_View

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	borrowed, berr := async_multicall3_decode_borrowed(
		&q, response, bytes_buf[:], views_buf[:], context.allocator,
	)
	context.allocator = old
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect(t, berr == nil)
	if berr == nil {
		testing.expect_value(t, len(borrowed.results), 2)
		base := uintptr(raw_data(bytes_buf[:]))
		for i in 0 ..< 2 {
			testing.expect_value(t, borrowed.results[i].success, want[i].success)
			testing.expect_value(t, string(borrowed.results[i].return_data), string(want[i].return_data))
			ptr := uintptr(raw_data(borrowed.results[i].return_data))
			testing.expect(t, ptr >= base && ptr + uintptr(len(borrowed.results[i].return_data)) <= base + uintptr(len(bytes_buf)))
		}
		// Raw JSON is not retained: changing the source leaves views intact.
		response_bytes := raw_data(response)
		if response_bytes != nil {
			response_bytes[len(response) - 3] = '0'
		}
		testing.expect_value(t, string(borrowed.results[0].return_data), string(failure))
	}
}

@(test)
test_async_multicall3_result_count_order_and_allow_failure_validation :: proc(t: ^testing.T) {
	payload := []u8{1, 2, 3, 4}
	result := []Multicall3_Result_View{{success = false, return_data = payload}}
	wire, werr := async_mc3_result_wire(result, context.allocator)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	response := async_mc3_json_result(wire, context.allocator)
	defer async_mc3_test_delete_string(response, context.allocator)
	bytes_buf: [512]u8
	views_buf: [2]Multicall3_Result_View

	// allowFailure=false cannot carry success=false.
	denied := async_mc3_test_query([]Multicall3_Call{{target = async_mc3_addr(1), allow_failure = false}})
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	owned, oerr := async_multicall3_decode_owned(&denied, response, ta)
	if e, ok := oerr.(Client_Error); !ok || e != .Invalid_Params {
		testing.expect(t, false)
	}
	testing.expect_value(t, len(owned.results), 0)
	testing.expect_value(t, len(owned.bytes), 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	_, berr := async_multicall3_decode_borrowed(&denied, response, bytes_buf[:], views_buf[:], ta)
	if e, ok := berr.(Client_Error); !ok || e != .Invalid_Params {
		testing.expect(t, false)
	}

	// Exact array count is checked against the query, not just wire validity.
	two_calls := async_mc3_test_query([]Multicall3_Call{
		{target = async_mc3_addr(1), allow_failure = true},
		{target = async_mc3_addr(2), allow_failure = true},
	})
	_, count_err := async_multicall3_decode_owned(&two_calls, response, ta)
	async_mc3_expect_abi_error(t, count_err, .Invalid_Length)
	testing.expect_value(t, len(track.allocation_map), 0)

	// Order policy is checked by index: swapping allowFailure flags changes
	// whether success=false is permitted at that index.
	reversed := async_mc3_test_query([]Multicall3_Call{
		{target = async_mc3_addr(1), allow_failure = false},
		{target = async_mc3_addr(2), allow_failure = true},
	})
	two_wire, two_err := async_mc3_result_wire(
		[]Multicall3_Result_View{
			{success = false, return_data = payload},
			{success = true, return_data = nil},
		},
		context.allocator,
	)
	testing.expect_value(t, two_err, abi.Error.None)
	if two_err != .None {
		return
	}
	defer delete(two_wire, context.allocator)
	two_resp := async_mc3_json_result(two_wire, context.allocator)
	defer async_mc3_test_delete_string(two_resp, context.allocator)
	_, rev_err := async_multicall3_decode_owned(&reversed, two_resp, ta)
	if e, ok := rev_err.(Client_Error); !ok || e != .Invalid_Params {
		testing.expect(t, false)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	ordered := async_mc3_test_query([]Multicall3_Call{
		{target = async_mc3_addr(1), allow_failure = true},
		{target = async_mc3_addr(2), allow_failure = false},
	})
	ok_owned, ok_err := async_multicall3_decode_owned(&ordered, two_resp, ta)
	testing.expect(t, ok_err == nil)
	if ok_err == nil {
		async_multicall3_result_destroy(&ok_owned, ta)
	}
	async_mc3_test_track_clean(t, &track)
}

@(test)
test_async_multicall3_borrowed_error_paths_and_escaped_oom :: proc(t: ^testing.T) {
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
	response := async_mc3_json_result(wire, context.allocator)
	defer async_mc3_test_delete_string(response, context.allocator)
	q := async_mc3_test_query([]Multicall3_Call{{target = async_mc3_addr(1), allow_failure = false}})
	bytes_buf: [256]u8
	for i in 0 ..< len(bytes_buf) {
		bytes_buf[i] = 0xa5
	}
	sentinel := Multicall3_Result_View{success = true, return_data = bytes_buf[:1]}
	views_buf: [1]Multicall3_Result_View
	views_buf[0] = sentinel

	// Capacity and hex checks happen before scratch writes.
	_, small_err := async_multicall3_decode_borrowed(&q, response, bytes_buf[:2], views_buf[:])
	async_mc3_expect_types_error(t, small_err, .Buffer_Too_Small)
	testing.expect_value(t, bytes_buf[0], u8(0xa5))
	_, views_err := async_multicall3_decode_borrowed(&q, response, bytes_buf[:], nil)
	async_mc3_expect_abi_error(t, views_err, .Buffer_Too_Small)
	testing.expect_value(t, bytes_buf[0], u8(0xa5))
	_, hex_err := async_multicall3_decode_borrowed(&q, `"0x0g"`, bytes_buf[:], views_buf[:])
	async_mc3_expect_decode_error(t, hex_err, .Invalid_Hex)
	_, odd_err := async_multicall3_decode_borrowed(&q, `"0x123"`, bytes_buf[:], views_buf[:])
	async_mc3_expect_decode_error(t, odd_err, .Invalid_Hex)

	// Valid hex but truncated ABI wire changes bytes scratch, not view headers.
	short_wire := wire[:len(wire) - 1]
	short_resp := async_mc3_json_result(short_wire, context.allocator)
	defer async_mc3_test_delete_string(short_resp, context.allocator)
	_, wire_err := async_multicall3_decode_borrowed(&q, short_resp, bytes_buf[:], views_buf[:])
	async_mc3_expect_abi_error(t, wire_err, .Input_Too_Short)
	testing.expect_value(t, views_buf[0].success, sentinel.success)
	testing.expect_value(t, raw_data(views_buf[0].return_data), raw_data(sentinel.return_data))

	// Escaped JSON borrows caller buffers but uses allocator only to unescape,
	// and OOM at that temporary allocation leaves no live state.
	escaped := strings.builder_make(context.allocator)
	strings.write_string(&escaped, `"\u0030`)
	strings.write_string(&escaped, response[2:])
	escaped_raw := strings.to_string(escaped)
	defer strings.builder_destroy(&escaped)
	saw_escape_fail := false
	saw_escape_ok := false
	for fail_at in 0 ..< 6 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		state := Async_Mc3_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_at,
		}
		alloc := async_mc3_test_allocator(&state)
		borrowed, err := async_multicall3_decode_borrowed(&q, escaped_raw, bytes_buf[:], views_buf[:], alloc)
		if err != nil {
			saw_escape_fail = true
			if fail_at == 0 {
				async_mc3_expect_decode_error(t, err, .Allocation_Failed)
			}
		} else {
			saw_escape_ok = true
			testing.expect_value(t, len(borrowed.results), 1)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	testing.expect(t, saw_escape_fail && saw_escape_ok)
}

@(test)
test_async_multicall3_owned_decode_oom_and_complete_oom :: proc(t: ^testing.T) {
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
	response := async_mc3_json_result(wire, context.allocator)
	defer async_mc3_test_delete_string(response, context.allocator)
	q := async_mc3_test_query([]Multicall3_Call{{target = async_mc3_addr(1), allow_failure = false}})

	saw_decode_fail := false
	saw_decode_ok := false
	for fail_at in 0 ..< 5 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		backing := mem.tracking_allocator(&track)
		state := Async_Mc3_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := async_mc3_test_allocator(&state)
		res, err := async_multicall3_decode_owned(&q, response, alloc)
		if err != nil {
			saw_decode_fail = true
			testing.expect_value(t, len(res.results), 0)
		} else {
			saw_decode_ok = true
			async_multicall3_result_destroy(&res, alloc)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	testing.expect(t, saw_decode_fail && saw_decode_ok)

	envelope := async_mc3_rpc_response(response, 1, context.allocator)
	defer async_mc3_test_delete_string(envelope, context.allocator)
	saw_complete_fail := false
	saw_complete_ok := false
	for fail_at in 0 ..< 12 {
		s, ierr := rpc.async_session_init(1, context.allocator)
		testing.expect(t, ierr == nil)
		id, body, berr := async_multicall3_begin(&s, &q, context.allocator)
		testing.expect(t, berr == nil)
		if berr != nil {
			rpc.async_session_destroy(&s)
			continue
		}
		async_mc3_test_delete_bytes(body, context.allocator)
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		backing := mem.tracking_allocator(&track)
		state := Async_Mc3_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := async_mc3_test_allocator(&state)
		res, err := async_multicall3_complete(&s, &q, id, envelope, alloc)
		if err != nil {
			saw_complete_fail = true
			testing.expect_value(t, len(res.results), 0)
		} else {
			saw_complete_ok = true
			async_multicall3_result_destroy(&res, alloc)
		}
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		rpc.async_session_destroy(&s)
	}
	testing.expect(t, saw_complete_fail && saw_complete_ok)
}
