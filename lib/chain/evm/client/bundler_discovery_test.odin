package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
BD_RESULT_JSON :: `["` + ANVIL0_HEX + `","` + ANVIL1_HEX + `"]`

@(private)
BD_ESCAPED_RESULT_JSON :: `["\u0030x1111111111111111111111111111111111111111","\u0030x2222222222222222222222222222222222222222"]`

@(private)
BD_REQUEST_WIRE :: `{"jsonrpc":"2.0","id":1,"method":"eth_supportedEntryPoints","params":[]}`

@(private)
bd_test_address :: proc(index: int) -> types.Address {
	address: types.Address
	address[0] = 0x10
	address[18] = u8((index >> 8) & 0xff)
	address[19] = u8(index & 0xff)
	return address
}

@(private, require_results)
bd_test_address_list_json :: proc(count: int) -> string {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	hex: [40]u8
	for i in 0 ..< count {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		address := bd_test_address(i + 1)
		_, _ = types.hex_encode_buf(address[:], hex[:])
		strings.write_string(&b, `"0x`)
		strings.write_string(&b, string(hex[:]))
		strings.write_byte(&b, '"')
	}
	strings.write_byte(&b, ']')
	result, aerr := strings.clone(strings.to_string(b), context.allocator)
	if aerr != nil {
		return ""
	}
	return result
}

@(private, require_results)
bd_test_response :: proc(result: string, id: u64) -> string {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_uint(&b, uint(id))
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result)
	strings.write_byte(&b, '}')
	result_out, aerr := strings.clone(strings.to_string(b), context.allocator)
	if aerr != nil {
		return ""
	}
	return result_out
}

@(private)
bd_test_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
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
bd_test_expect_decode_error :: proc(t: ^testing.T, err: Error, want: rpc.Decode_Error) {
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
bd_test_expect_transport_error :: proc(t: ^testing.T, err: Error, want: rpc.Transport_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(rpc.Transport_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
bd_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

Bundler_Discovery_Test_State :: struct {
	response: string,
	calls:    int,
}

@(private)
bd_test_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, rpc.Error) {
	_ = request
	state := cast(^Bundler_Discovery_Test_State)user
	state.calls += 1
	out, aerr := make([]u8, len(state.response), allocator)
	if aerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)state.response)
	return out, nil
}

@(test)
test_bundler_discovery_native_wire_result_and_no_chain_verification :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = BUNDLER_SUPPORTED_ENTRY_POINTS_METHOD,
		params   = "[]",
		response = `{"jsonrpc":"2.0","id":1,"result":` + BD_RESULT_JSON + `}`,
	}}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, err := bundler_supported_entry_points(&c, ta)
	testing.expect(t, err == nil)
	if err == nil {
		testing.expect_value(t, len(got.entry_points), 2)
		testing.expect(t, got.entry_points[0] == must_addr(ANVIL0_HEX))
		testing.expect(t, got.entry_points[1] == must_addr(ANVIL1_HEX))
		bundler_discovery_result_destroy(&got, ta)
		testing.expect_value(t, len(got.entry_points), 0)
	}
	testing.expect_value(t, string(rec.last_request), BD_REQUEST_WIRE)
	testing.expect(t, c.chain_id == nil)
	bd_test_track_clean(t, &track)

	_, nil_err := bundler_supported_entry_points(nil)
	bd_test_expect_client_error(t, nil_err, .Null_Client)
	error_destroy(&nil_err)

	// Empty discovery is valid and owns no slice allocation.
	track2: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track2, context.allocator)
	defer mem.tracking_allocator_destroy(&track2)
	ta2 := mem.tracking_allocator(&track2)
	empty, empty_err := bundler_supported_entry_points_result("[]", ta2)
	testing.expect(t, empty_err == nil && len(empty.entry_points) == 0)
	testing.expect_value(t, track2.total_allocation_count, i64(0))
	bundler_discovery_result_destroy(&empty, ta2)
	bundler_discovery_result_destroy(&empty, ta2)
	bd_test_track_clean(t, &track2)
}

@(test)
test_bundler_discovery_result_ownership_and_escaped_lists :: proc(t: ^testing.T) {
	// Unescaped decode copies into one owned slice; mutating the source keeps
	// the decoded addresses valid.
	source := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&source)
	strings.write_string(&source, BD_RESULT_JSON)
	source_bytes := transmute([]u8)strings.to_string(source)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, err := bundler_supported_entry_points_result(strings.to_string(source), ta)
	testing.expect(t, err == nil && len(got.entry_points) == 2)
	testing.expect_value(t, track.total_allocation_count, i64(1))
	for &b in source_bytes {
		b = 'x'
	}
	if err == nil {
		testing.expect(t, got.entry_points[0] == must_addr(ANVIL0_HEX))
		testing.expect(t, got.entry_points[1] == must_addr(ANVIL1_HEX))
	}
	bundler_discovery_result_destroy(&got, ta)
	bd_test_track_clean(t, &track)

	// Escaped JSON strings decode correctly and release the temporary scratch.
	escaped, escaped_err := bundler_supported_entry_points_result(BD_ESCAPED_RESULT_JSON, ta)
	testing.expect(t, escaped_err == nil && len(escaped.entry_points) == 2)
	if escaped_err == nil {
		testing.expect(t, escaped.entry_points[0] == must_addr("0x1111111111111111111111111111111111111111"))
		testing.expect(t, escaped.entry_points[1] == must_addr("0x2222222222222222222222222222222222222222"))
		bundler_discovery_result_destroy(&escaped, ta)
	}
	bd_test_track_clean(t, &track)
}

@(test)
test_bundler_discovery_result_rejects_invalid_lists_and_bounds :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	// Duplicate addresses across different hex casing are still duplicates.
	dup := `["0x1111111111111111111111111111111111111111","0x1111111111111111111111111111111111111111"]`
	_, dup_err := bundler_supported_entry_points_result(dup, ta)
	bd_test_expect_client_error(t, dup_err, .Invalid_Params)
	dup_case := `["0xabcdefabcdefabcdefabcdefabcdefabcdefabcd","0xABCDEFABCDEFABCDEFABCDEFABCDEFABCDEFABCD"]`
	_, dup_case_err := bundler_supported_entry_points_result(dup_case, ta)
	bd_test_expect_client_error(t, dup_case_err, .Invalid_Params)

	zero := `["0x0000000000000000000000000000000000000000"]`
	_, zero_err := bundler_supported_entry_points_result(zero, ta)
	bd_test_expect_client_error(t, zero_err, .Invalid_Params)

	bad_addresses := [?]string{
		`["0x1234"]`,
		`["1111111111111111111111111111111111111111"]`,
		`["0X1111111111111111111111111111111111111111"]`,
		`["0xgg11111111111111111111111111111111111111"]`,
		`["0x111111111111111111111111111111111111111"]`,
		`["0x11111111111111111111111111111111111111111"]`,
		`["0xf39Fd6e51aad88f6f4ce6ab8827279cfffb92266"]`,
	}
	for raw in bad_addresses {
		_, bad_err := bundler_supported_entry_points_result(raw, ta)
		bd_test_expect_decode_error(t, bad_err, .Invalid_Address)
	}
	wrong_types := [?]string{
		`null`, `{}`, `"0x1111111111111111111111111111111111111111"`, `1`,
		`[1]`, `[null]`, `[[]]`, `[{}]`,
	}
	for raw in wrong_types {
		_, type_err := bundler_supported_entry_points_result(raw, ta)
		bd_test_expect_decode_error(t, type_err, .Wrong_Type)
	}
	bad_json := [?]string{``, `[`, `["0x1111111111111111111111111111111111111111",]`, `[]x`}
	for raw in bad_json {
		_, json_err := bundler_supported_entry_points_result(raw, ta)
		bd_test_expect_decode_error(t, json_err, .Invalid_Json)
	}
	oversized := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&oversized)
	for _ in 0 ..< 64 * 1024 + 1 {
		strings.write_byte(&oversized, ' ')
	}
	_, oversized_err := bundler_supported_entry_points_result(strings.to_string(oversized), ta)
	bd_test_expect_client_error(t, oversized_err, .Invalid_Params)
	bd_test_track_clean(t, &track)

	// The list is bounded at BUNDLER_SUPPORTED_ENTRY_POINTS_MAX entries.
	max_json := bd_test_address_list_json(BUNDLER_SUPPORTED_ENTRY_POINTS_MAX)
	defer delete(max_json, context.allocator)
	max_result, max_err := bundler_supported_entry_points_result(max_json, ta)
	testing.expect(t, max_err == nil)
	if max_err == nil {
		testing.expect_value(t, len(max_result.entry_points), BUNDLER_SUPPORTED_ENTRY_POINTS_MAX)
		testing.expect(t, max_result.entry_points[0] == bd_test_address(1))
		testing.expect(t, max_result.entry_points[BUNDLER_SUPPORTED_ENTRY_POINTS_MAX - 1] ==
			bd_test_address(BUNDLER_SUPPORTED_ENTRY_POINTS_MAX))
		bundler_discovery_result_destroy(&max_result, ta)
	}
	over_json := bd_test_address_list_json(BUNDLER_SUPPORTED_ENTRY_POINTS_MAX + 1)
	defer delete(over_json, context.allocator)
	_, over_err := bundler_supported_entry_points_result(over_json, ta)
	bd_test_expect_client_error(t, over_err, .Invalid_Params)
	bd_test_track_clean(t, &track)

	// Invalid raw JSON and list policy failures leave no ownership.
	_, nil_destroy := bundler_supported_entry_points_result(`["bad"]`, ta)
	bd_test_expect_decode_error(t, nil_destroy, .Invalid_Address)
	bundler_discovery_result_destroy(nil)
	bd_test_track_clean(t, &track)
}

@(test)
test_bundler_discovery_async_browser_wire_and_stale_ids :: proc(t: ^testing.T) {
	q: Async_Bundler_Discovery_Query
	req := async_bundler_supported_entry_points_request(&q)
	testing.expect(t, req.method == BUNDLER_SUPPORTED_ENTRY_POINTS_METHOD && req.user != nil && req.build != nil)
	testing.expect(t, async_bundler_supported_entry_points_request(nil) == Async_Read_Request{})

	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	id, body, berr := async_bundler_supported_entry_points_begin(&s)
	testing.expect(t, berr == nil && id == 1)
	testing.expect_value(t, string(body), BD_REQUEST_WIRE)
	async_read_test_delete_bytes(body)

	s_browser, bierr := rpc.async_session_init(4)
	testing.expect(t, bierr == nil)
	defer rpc.async_session_destroy(&s_browser)
	browser_id, browser_body, browser_begin_err := rpc.async_begin_builder(
		&s_browser, req.method, req.user, req.build,
	)
	testing.expect(t, browser_begin_err == nil && browser_id == id)
	testing.expect_value(t, string(browser_body), BD_REQUEST_WIRE)
	async_read_test_delete_bytes(browser_body)

	// Invalid/empty descriptors fail before touching the session.
	s_empty, eerr := rpc.async_session_init(2)
	testing.expect(t, eerr == nil)
	defer rpc.async_session_destroy(&s_empty)
	empty_id, empty_body, empty_err := async_read_begin(&s_empty, Async_Read_Request{})
	testing.expect(t, empty_id == 0 && len(empty_body) == 0)
	bd_test_expect_client_error(t, empty_err, .Invalid_Params)
	testing.expect_value(t, rpc.async_session_len(&s_empty), 0)

	response := bd_test_response(BD_RESULT_JSON, 1)
	defer delete(response, context.allocator)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, cerr := async_bundler_supported_entry_points_complete(&s, id, response, ta)
	testing.expect(t, cerr == nil)
	if cerr == nil {
		testing.expect_value(t, len(got.entry_points), 2)
		testing.expect(t, got.entry_points[0] == must_addr(ANVIL0_HEX))
		testing.expect(t, got.entry_points[1] == must_addr(ANVIL1_HEX))
		bundler_discovery_result_destroy(&got, ta)
	}
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	bd_test_track_clean(t, &track)

	// Duplicate completion is stale and allocates nothing.
	stale, stale_err := async_bundler_supported_entry_points_complete(&s, id, response, ta)
	testing.expect_value(t, len(stale.entry_points), 0)
	bd_test_expect_transport_error(t, stale_err, .Not_Found)
	bd_test_track_clean(t, &track)

	// Decode errors consume the id terminally.
	id2, body2, berr2 := async_bundler_supported_entry_points_begin(&s)
	testing.expect(t, berr2 == nil && id2 == 2)
	async_read_test_delete_bytes(body2)
	bad_response := bd_test_response(`["0x1234"]`, id2)
	defer delete(bad_response, context.allocator)
	bad_result, bad_err := async_bundler_supported_entry_points_complete(&s, id2, bad_response, ta)
	testing.expect_value(t, len(bad_result.entry_points), 0)
	bd_test_expect_decode_error(t, bad_err, .Invalid_Address)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	_, stale2 := async_bundler_supported_entry_points_complete(&s, id2, response, ta)
	bd_test_expect_transport_error(t, stale2, .Not_Found)
	bd_test_track_clean(t, &track)

	// Cancelled ids are stale and nil sessions are Not_Configured.
	id3, body3, berr3 := async_bundler_supported_entry_points_begin(&s)
	testing.expect(t, berr3 == nil && id3 == 3)
	async_read_test_delete_bytes(body3)
	testing.expect(t, rpc.async_cancel(&s, id3))
	_, cancel_err := async_bundler_supported_entry_points_complete(&s, id3, response, ta)
	bd_test_expect_transport_error(t, cancel_err, .Not_Found)
	_, _, nil_begin_err := async_bundler_supported_entry_points_begin(nil)
	bd_test_expect_transport_error(t, nil_begin_err, .Not_Configured)
	_, nil_complete_err := async_bundler_supported_entry_points_complete(nil, 1, response, ta)
	bd_test_expect_transport_error(t, nil_complete_err, .Not_Configured)
	bd_test_track_clean(t, &track)
}

@(test)
test_bundler_discovery_preserves_rpc_errors_native_async_browser :: proc(t: ^testing.T) {
	payload, perr := async_read_test_encode_revert_string("boom")
	testing.expect_value(t, perr, abi.Error.None)
	if perr != .None {
		return
	}
	defer delete(payload, context.allocator)
	error_response, rok := make_revert_response(abi.REVERT_ERROR_SELECTOR, payload, context.allocator)
	testing.expect(t, rok)
	if !rok {
		return
	}
	defer delete(error_response, context.allocator)

	// Native path keeps Rpc_Error rather than mapping revert data to Revert.
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = BUNDLER_SUPPORTED_ENTRY_POINTS_METHOD,
		params   = "[]",
		response = error_response,
	}}}
	c := client_init(rpc.client_init(mock))
	defer client_destroy(&c)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	native_result, native_err := bundler_supported_entry_points(&c, ta)
	testing.expect_value(t, len(native_result.entry_points), 0)
	native_rpc, native_ok := native_err.(rpc.Rpc_Error)
	testing.expect(t, native_ok)
	expected_message := "execution reverted"
	expected_data: string
	if native_ok {
		testing.expect_value(t, native_rpc.code, i64(3))
		testing.expect_value(t, native_rpc.message, expected_message)
		testing.expect(t, strings.has_prefix(native_rpc.data, "0x08c379a0"))
		expected_data, _ = strings.clone(native_rpc.data, context.allocator)
	}
	defer if len(expected_data) > 0 {
		delete(expected_data, context.allocator)
	}
	error_destroy(&native_err, ta)
	testing.expect(t, len(expected_data) > 0)
	bd_test_track_clean(t, &track)

	// Async complete keeps the same owned Rpc_Error and consumes the id.
	s, ierr := rpc.async_session_init(2)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	id, body, berr := async_bundler_supported_entry_points_begin(&s)
	testing.expect(t, berr == nil)
	async_read_test_delete_bytes(body)
	async_result, async_err := async_bundler_supported_entry_points_complete(&s, id, error_response, ta)
	testing.expect_value(t, len(async_result.entry_points), 0)
	async_rpc, async_ok := async_err.(rpc.Rpc_Error)
	testing.expect(t, async_ok)
	if async_ok {
		testing.expect_value(t, async_rpc.code, i64(3))
		testing.expect_value(t, async_rpc.message, expected_message)
		testing.expect(t, async_rpc.data == expected_data)
	}
	error_destroy(&async_err, ta)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	bd_test_track_clean(t, &track)

	// Browser Adapter_Event.err clone preserves Rpc_Error strings and
	// ownership; source destruction does not affect the clone.
	msg, _ := strings.clone(expected_message, context.allocator)
	data, _ := strings.clone(expected_data, context.allocator)
	borrowed: rpc.Error = rpc.Rpc_Error{code = 3, message = msg, data = data}
	cloned := bundler_supported_entry_points_error_clone(borrowed, ta)
	testing.expect(t, cloned != nil)
	cloned_rpc, cloned_ok := cloned.(rpc.Rpc_Error)
	testing.expect(t, cloned_ok)
	if cloned_ok {
		testing.expect_value(t, cloned_rpc.code, i64(3))
		testing.expect_value(t, cloned_rpc.message, expected_message)
		testing.expect(t, cloned_rpc.data == expected_data)
	}
	source := borrowed
	rpc.error_destroy(&source, context.allocator)
	if cloned_ok {
		testing.expect(t, cloned_rpc.message == expected_message)
		testing.expect(t, cloned_rpc.data == expected_data)
	}
	error_destroy(&cloned, ta)
	bd_test_track_clean(t, &track)

	// Browser plain transport/decode errors pass through unchanged.
	testing.expect(t, bundler_supported_entry_points_error_clone(nil) == nil)
	transport_clone := bundler_supported_entry_points_error_clone(rpc.Transport_Error.Not_Found)
	bd_test_expect_transport_error(t, transport_clone, .Not_Found)
	decode_clone := bundler_supported_entry_points_error_clone(rpc.Decode_Error.Invalid_Json)
	bd_test_expect_decode_error(t, decode_clone, .Invalid_Json)
}

@(test)
test_bundler_discovery_decode_and_begin_oom_cleanup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	// Unescaped result owns one allocation; escaped result also has scratch
	// that must be released on every failure path.
	saw_plain_fail, saw_plain_ok := false, false
	for fail_at in 0 ..< 4 {
		mem.tracking_allocator_reset(&track)
		state := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := make_counting_allocator(&state)
		got, err := bundler_supported_entry_points_result(BD_RESULT_JSON, alloc)
		if err == nil {
			saw_plain_ok = true
			testing.expect_value(t, len(got.entry_points), 2)
			bundler_discovery_result_destroy(&got, alloc)
		} else {
			saw_plain_fail = true
			testing.expect_value(t, len(got.entry_points), 0)
			bd_test_expect_decode_error(t, err, .Allocation_Failed)
		}
		bd_test_track_clean(t, &track)
	}
	testing.expect(t, saw_plain_fail && saw_plain_ok)

	saw_escaped_fail, saw_escaped_ok := false, false
	for fail_at in 0 ..< 20 {
		mem.tracking_allocator_reset(&track)
		state := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := make_counting_allocator(&state)
		got, err := bundler_supported_entry_points_result(BD_ESCAPED_RESULT_JSON, alloc)
		if err == nil {
			saw_escaped_ok = true
			testing.expect_value(t, len(got.entry_points), 2)
			bundler_discovery_result_destroy(&got, alloc)
		} else {
			saw_escaped_fail = true
			testing.expect_value(t, len(got.entry_points), 0)
			bd_test_expect_decode_error(t, err, .Allocation_Failed)
		}
		bd_test_track_clean(t, &track)
	}
	testing.expect(t, saw_escaped_fail && saw_escaped_ok)

	// Async begin OOM leaves no pending id and frees the request allocation.
	s_begin, sberr := rpc.async_session_init(2)
	testing.expect(t, sberr == nil)
	defer rpc.async_session_destroy(&s_begin)
	mem.tracking_allocator_reset(&track)
	begin_state := Async_Read_Test_Alloc_State{backing = backing, fail_at = 0}
	begin_alloc := make_counting_allocator(&begin_state)
	begin_id, begin_body, begin_err := async_bundler_supported_entry_points_begin(&s_begin, begin_alloc)
	testing.expect(t, begin_id == 0 && len(begin_body) == 0)
	bd_test_expect_decode_error(t, begin_err, .Allocation_Failed)
	testing.expect_value(t, rpc.async_session_len(&s_begin), 0)
	bd_test_track_clean(t, &track)

	mem.tracking_allocator_reset(&track)
	begin_state = Async_Read_Test_Alloc_State{backing = backing, fail_at = -1}
	begin_alloc = make_counting_allocator(&begin_state)
	begin_id, begin_body, begin_err = async_bundler_supported_entry_points_begin(&s_begin, begin_alloc)
	testing.expect(t, begin_err == nil && begin_id == 1)
	testing.expect_value(t, string(begin_body), BD_REQUEST_WIRE)
	delete(begin_body, begin_alloc)
	testing.expect(t, rpc.async_cancel(&s_begin, begin_id))
	bd_test_track_clean(t, &track)
}

@(test)
test_bundler_discovery_native_and_complete_oom_cleanup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	// Native call OOM loop cleans every partial allocation.
	response_holder := `{"jsonrpc":"2.0","id":1,"result":` + BD_RESULT_JSON + `}`
	saw_native_fail, saw_native_ok := false, false
	for fail_at in 0 ..< 30 {
		mem.tracking_allocator_reset(&track)
		state := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := make_counting_allocator(&state)
		transport_state := Bundler_Discovery_Test_State{response = response_holder}
		transport := rpc.Transport(rpc.Custom_Transport{user = &transport_state, send = bd_test_send})
		c := client_init(rpc.client_init(transport, alloc), nil, alloc)
		got, err := bundler_supported_entry_points(&c, alloc)
		if err == nil {
			saw_native_ok = true
			testing.expect_value(t, len(got.entry_points), 2)
			bundler_discovery_result_destroy(&got, alloc)
		} else {
			saw_native_fail = true
			testing.expect_value(t, len(got.entry_points), 0)
			bd_test_expect_decode_error(t, err, .Allocation_Failed)
			error_destroy(&err, alloc)
		}
		client_destroy(&c)
		bd_test_track_clean(t, &track)
	}
	testing.expect(t, saw_native_fail && saw_native_ok)

	// Async complete OOM loop consumes the id and leaves no result storage.
	response := bd_test_response(BD_RESULT_JSON, 1)
	defer delete(response, context.allocator)
	saw_complete_fail, saw_complete_ok := false, false
	for fail_at in 0 ..< 20 {
		s, ierr := rpc.async_session_init(2)
		testing.expect(t, ierr == nil)
		id, body, berr := async_bundler_supported_entry_points_begin(&s)
		testing.expect(t, berr == nil)
		async_read_test_delete_bytes(body)
		mem.tracking_allocator_reset(&track)
		state := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := make_counting_allocator(&state)
		got, err := async_bundler_supported_entry_points_complete(&s, id, response, alloc)
		if err == nil {
			saw_complete_ok = true
			testing.expect_value(t, len(got.entry_points), 2)
			bundler_discovery_result_destroy(&got, alloc)
		} else {
			saw_complete_fail = true
			testing.expect_value(t, len(got.entry_points), 0)
			bd_test_expect_decode_error(t, err, .Allocation_Failed)
		}
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		bd_test_track_clean(t, &track)
		rpc.async_session_destroy(&s)
	}
	testing.expect(t, saw_complete_fail && saw_complete_ok)
}

@(test)
test_bundler_discovery_error_clone_oom_cleanup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	// Browser error clone OOM frees the first string when the second fails.
	msg, _ := strings.clone("rpc failure", context.allocator)
	data, _ := strings.clone("0xdeadbeef", context.allocator)
	borrowed: rpc.Error = rpc.Rpc_Error{code = -32000, message = msg, data = data}
	for fail_at in 0 ..< 2 {
		mem.tracking_allocator_reset(&track)
		state := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := make_counting_allocator(&state)
		cloned := bundler_supported_entry_points_error_clone(borrowed, alloc)
		bd_test_expect_client_error(t, cloned, .Alloc_Failed)
		error_destroy(&cloned, alloc)
		bd_test_track_clean(t, &track)
	}
	source := borrowed
	rpc.error_destroy(&source, context.allocator)
}
