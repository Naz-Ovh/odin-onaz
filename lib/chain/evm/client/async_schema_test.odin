package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
Schema_Note_Params :: struct {
	label: string,
	id:    u64,
}

@(private)
Schema_Note_Result :: struct {
	text: string,
}

@(private)
schema_test_note_write :: proc(params: ^Schema_Note_Params, b: ^strings.Builder) {
	rpc.param_string(b, params.label)
	rpc.param_quantity_u64(b, params.id)
}

@(private)
schema_test_note_decode :: proc(raw: string, allocator: runtime.Allocator) -> (Schema_Note_Result, Error) {
	if len(raw) < 2 || raw[0] != '"' || raw[len(raw) - 1] != '"' {
		return {}, Error(rpc.Decode_Error.Wrong_Type)
	}
	inner := raw[1:len(raw) - 1]
	for i in 0 ..< len(inner) {
		c := inner[i]
		if c == '\\' || c == '"' || c < 0x20 {
			return {}, Error(rpc.Decode_Error.Invalid_Json)
		}
	}
	text, lerr := strings.clone(inner, allocator)
	if lerr != nil {
		return {}, Error(Client_Error.Alloc_Failed)
	}
	return Schema_Note_Result{text = text}, nil
}

@(private)
schema_test_panic_decode :: proc(raw: string, allocator: runtime.Allocator) -> (Schema_Note_Result, Error) {
	_ = raw
	_ = allocator
	panic("schema decoder called for terminal response")
}

@(private)
schema_test_error_decode :: proc(raw: string, allocator: runtime.Allocator) -> (Schema_Note_Result, Error) {
	_ = raw
	_ = allocator
	return {}, Error(Client_Error.Internal)
}

@(private)
schema_test_bad_write :: proc(params: ^Schema_Note_Params, b: ^strings.Builder) {
	_ = params
	strings.write_string(b, "{")
}

@(private)
Schema_Note_Spec :: Schema(Schema_Note_Params, Schema_Note_Result)

@(private)
schema_test_note_schema :: proc() -> Schema_Note_Spec {
	return schema_make(
		Schema_Note_Params,
		Schema_Note_Result,
		"app_note",
		schema_test_note_write,
		schema_test_note_decode,
	)
}

@(private)
schema_test_panic_schema :: proc() -> Schema_Note_Spec {
	return schema_make(
		Schema_Note_Params,
		Schema_Note_Result,
		"app_note",
		schema_test_note_write,
		schema_test_panic_decode,
	)
}

@(private)
schema_test_error_schema :: proc() -> Schema_Note_Spec {
	return schema_make(
		Schema_Note_Params,
		Schema_Note_Result,
		"app_note",
		schema_test_note_write,
		schema_test_error_decode,
	)
}

@(private)
Schema_Balance_Params :: struct {
	addr:  types.Address,
	block: rpc.Block_Tag,
}

@(private)
schema_test_balance_write :: proc(params: ^Schema_Balance_Params, b: ^strings.Builder) {
	rpc.param_address(b, params.addr)
	rpc.param_block_tag(b, params.block)
}

@(private)
schema_test_balance_decode :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, Error) {
	return async_balance_result(raw, allocator)
}

@(private)
Schema_Balance_Spec :: Schema(Schema_Balance_Params, types.U256)

@(private)
schema_test_balance_schema :: proc() -> Schema_Balance_Spec {
	return schema_make(
		Schema_Balance_Params,
		types.U256,
		"eth_getBalance",
		schema_test_balance_write,
		schema_test_balance_decode,
	)
}

@(private)
schema_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_schema_balance_request_complete_and_allocation_parity :: proc(t: ^testing.T) {
	s1, ierr1 := rpc.async_session_init(2)
	testing.expect(t, ierr1 == nil)
	defer rpc.async_session_destroy(&s1)
	s2, ierr2 := rpc.async_session_init(2)
	testing.expect(t, ierr2 == nil)
	defer rpc.async_session_destroy(&s2)

	addr := must_addr(ANVIL0_HEX)
	q := Schema_Balance_Params{addr = addr, block = rpc.Block_Tag_Name.Latest}
	bq := Async_Balance_Query{addr = addr, block = rpc.Block_Tag_Name.Latest}
	spec := schema_test_balance_schema()

	track_a: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_a, context.allocator)
	defer mem.tracking_allocator_destroy(&track_a)
	alloc_a := mem.tracking_allocator(&track_a)
	track_b: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_b, context.allocator)
	defer mem.tracking_allocator_destroy(&track_b)
	alloc_b := mem.tracking_allocator(&track_b)

	id_a, body_a, berr_a := schema_begin(&s1, spec, &q, alloc_a)
	id_b, body_b, berr_b := async_read_begin(&s2, async_balance_request(&bq), alloc_b)
	testing.expect(t, berr_a == nil && berr_b == nil)
	testing.expect_value(t, id_a, id_b)
	testing.expect_value(t, string(body_a), string(body_b))
	testing.expect_value(
		t,
		string(body_a),
		`{"jsonrpc":"2.0","id":1,"method":"eth_getBalance","params":["` + ANVIL0_HEX + `","latest"]}`,
	)
	testing.expect_value(t, track_a.total_allocation_count, track_b.total_allocation_count)
	testing.expect_value(t, track_a.total_memory_allocated, track_b.total_memory_allocated)
	testing.expect(t, track_a.total_allocation_count > 0)
	if len(body_a) > 0 {
		delete(body_a, alloc_a)
	}
	if len(body_b) > 0 {
		delete(body_b, alloc_b)
	}
	schema_test_track_clean(t, &track_a)
	schema_test_track_clean(t, &track_b)

	response := `{"jsonrpc":"2.0","id":1,"result":"0xde0b6b3a7640000"}`
	track_c: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_c, context.allocator)
	defer mem.tracking_allocator_destroy(&track_c)
	alloc_c := mem.tracking_allocator(&track_c)
	track_d: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_d, context.allocator)
	defer mem.tracking_allocator_destroy(&track_d)
	alloc_d := mem.tracking_allocator(&track_d)

	val_a, cerr_a := schema_complete(&s1, spec, id_a, response, alloc_c)
	raw_b, rerr_b := async_read_complete(&s2, id_b, response, alloc_d)
	testing.expect(t, cerr_a == nil && rerr_b == nil)
	val_b, derr_b := async_balance_result(raw_b, alloc_d)
	testing.expect(t, derr_b == nil)
	if len(raw_b) > 0 {
		delete(raw_b, alloc_d)
	}
	testing.expect_value(t, val_a, val_b)
	testing.expect_value(t, val_a, types.u256_from_u64(1_000_000_000_000_000_000))
	testing.expect_value(t, track_c.total_allocation_count, track_d.total_allocation_count)
	testing.expect_value(t, track_c.total_memory_allocated, track_d.total_memory_allocated)
	schema_test_track_clean(t, &track_c)
	schema_test_track_clean(t, &track_d)

	// Standalone decode matches the existing typed decoder and allocates nothing.
	state_a := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	state_b := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	d_a, de_a := schema_decode(spec, `"0x2a"`, make_counting_allocator(&state_a))
	d_b, de_b := async_balance_result(`"0x2a"`, make_counting_allocator(&state_b))
	testing.expect(t, de_a == nil && de_b == nil)
	testing.expect_value(t, d_a, d_b)
	testing.expect_value(t, d_a, types.u256_from_u64(42))
	testing.expect_value(t, state_a.alloc_count, state_b.alloc_count)
	testing.expect_value(t, state_a.alloc_count, 0)
}

@(test)
test_schema_balance_oom_failure_parity :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)
	q := Schema_Balance_Params{addr = addr, block = rpc.Block_Tag_Name.Latest}
	bq := Async_Balance_Query{addr = addr, block = rpc.Block_Tag_Name.Latest}
	spec := schema_test_balance_schema()
	saw_failure := false
	saw_success := false
	for fail_at in 0 ..< 10 {
		s1, e1 := rpc.async_session_init(2)
		testing.expect(t, e1 == nil)
		s2, e2 := rpc.async_session_init(2)
		testing.expect(t, e2 == nil)
		state_s := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = fail_at}
		state_b := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = fail_at}
		id_s, bytes_s, err_s := schema_begin(&s1, spec, &q, make_counting_allocator(&state_s))
		id_b, bytes_b, err_b := async_read_begin(&s2, async_balance_request(&bq), make_counting_allocator(&state_b))
		testing.expect_value(t, id_s, id_b)
		testing.expect_value(t, len(bytes_s), len(bytes_b))
		testing.expect_value(t, string(bytes_s), string(bytes_b))
		testing.expect_value(t, state_s.alloc_count, state_b.alloc_count)
		testing.expect_value(t, rpc.async_session_len(&s1), rpc.async_session_len(&s2))
		if err_s != nil || err_b != nil {
			saw_failure = true
			testing.expect(t, err_s != nil && err_b != nil)
			if fail_at == 0 {
				testing.expect(t, is_decode_error(err_s, .Allocation_Failed))
				testing.expect(t, is_decode_error(err_b, .Allocation_Failed))
			}
			if err_s != nil {
				error_destroy(&err_s, context.allocator)
			}
			if err_b != nil {
				error_destroy(&err_b, context.allocator)
			}
		} else {
			saw_success = true
		}
		if len(bytes_s) > 0 {
			delete(bytes_s, context.allocator)
		}
		if len(bytes_b) > 0 {
			delete(bytes_b, context.allocator)
		}
		rpc.async_session_destroy(&s1)
		rpc.async_session_destroy(&s2)
	}
	testing.expect(t, saw_failure && saw_success)
}

@(test)
test_schema_custom_note_wire_and_browser_descriptor :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(2)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	spec := schema_test_note_schema()
	params := Schema_Note_Params{label = "main", id = 42}
	want_wire := `{"jsonrpc":"2.0","id":1,"method":"app_note","params":["main","0x2a"]}`

	id, body, berr := schema_begin(&s, spec, &params)
	testing.expect(t, berr == nil)
	testing.expect_value(t, id, u64(1))
	testing.expect_value(t, string(body), want_wire)
	if len(body) > 0 {
		delete(body)
	}

	// Browser descriptors use the same typed thunk without a rawptr cast;
	// adapters forward req.method/req.user/req.build to async_begin_builder.
	bs, bierr := rpc.async_session_init(2)
	testing.expect(t, bierr == nil)
	defer rpc.async_session_destroy(&bs)
	req := schema_request(spec, &params)
	testing.expect_value(t, req.method, "app_note")
	testing.expect(t, req.user != nil && req.build != nil)
	bid, bbody, bbegin_err := rpc.async_begin_builder(&bs, req.method, req.user, req.build)
	testing.expect(t, bbegin_err == nil)
	testing.expect_value(t, bid, u64(1))
	testing.expect_value(t, string(bbody), want_wire)
	if len(bbody) > 0 {
		delete(bbody)
	}

	// Adapter_Event.result is borrowed; schema_decode returns owned result.
	event_res, derr := schema_decode(spec, `"hello"`, context.allocator)
	testing.expect(t, derr == nil)
	testing.expect_value(t, event_res.text, "hello")
	if len(event_res.text) > 0 {
		delete(event_res.text)
	}

	// Native completion frees raw and returns the decoder-owned result.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	out, cerr := schema_complete(
		&s,
		spec,
		id,
		`{"jsonrpc":"2.0","id":1,"result":"hello"}`,
		ta,
	)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, out.text, "hello")
	testing.expect_value(t, track.current_memory_allocated, i64(len(out.text)))
	if len(out.text) > 0 {
		delete(out.text, ta)
	}
	schema_test_track_clean(t, &track)
}

@(test)
test_schema_validation_nil_incomplete_and_empty_name :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	good := schema_test_note_schema()
	params := Schema_Note_Params{label = "v", id = 1}
	empty_name := schema_make(
		Schema_Note_Params,
		Schema_Note_Result,
		"",
		schema_test_note_write,
		schema_test_note_decode,
	)
	bad_specs := [5]Schema_Note_Spec{
		{},
		{method = "app_note", decode = good.decode},
		{method = "app_note", build = good.build},
		{build = good.build, decode = good.decode},
		empty_name,
	}
	for bad in bad_specs {
		id, body, berr := schema_begin(&s, bad, &params)
		testing.expect(t, id == 0 && len(body) == 0)
		testing.expect(t, is_client_error(berr, .Invalid_Params))
		error_destroy(&berr, context.allocator)

		req := schema_request(bad, &params)
		testing.expect(t, len(req.method) == 0 && req.user == nil && req.build == nil)

		out, serr := schema_complete(&s, bad, 1, `{"jsonrpc":"2.0","id":1,"result":"x"}`, context.allocator)
		testing.expect(t, out.text == "")
		testing.expect(t, is_client_error(serr, .Invalid_Params))
		error_destroy(&serr, context.allocator)

		dout, derr := schema_decode(bad, `"x"`, context.allocator)
		testing.expect(t, dout.text == "")
		testing.expect(t, is_client_error(derr, .Invalid_Params))
		error_destroy(&derr, context.allocator)
	}
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	id, body, berr := schema_begin(&s, good, nil)
	testing.expect(t, id == 0 && len(body) == 0)
	testing.expect(t, is_client_error(berr, .Invalid_Params))
	error_destroy(&berr, context.allocator)
	nil_req := schema_request(good, nil)
	testing.expect(t, len(nil_req.method) == 0 && nil_req.user == nil && nil_req.build == nil)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	nid, nbody, nerr := schema_begin(nil, good, &params)
	testing.expect(t, nid == 0 && len(nbody) == 0)
	testing.expect(t, is_transport_error(nerr, .Not_Configured))
	error_destroy(&nerr, context.allocator)
	nout, ncerr := schema_complete(nil, good, 1, `{"jsonrpc":"2.0","id":1,"result":"x"}`, context.allocator)
	testing.expect(t, nout.text == "")
	testing.expect(t, is_transport_error(ncerr, .Not_Configured))
	error_destroy(&ncerr, context.allocator)
	bid, bbody, bberr := schema_begin(nil, bad_specs[0], &params)
	testing.expect(t, bid == 0 && len(bbody) == 0)
	testing.expect(t, is_client_error(bberr, .Invalid_Params))
	error_destroy(&bberr, context.allocator)

	// Rejected invalid specs and params burned no id; an incomplete spec
	// passed to complete does not consume a pending id.
	first_id, first_body, first_err := schema_begin(&s, good, &params, context.allocator)
	testing.expect(t, first_err == nil && first_id == 1)
	if len(first_body) > 0 {
		delete(first_body)
	}
	_, inv_err := schema_complete(&s, bad_specs[0], first_id, `{"jsonrpc":"2.0","id":1,"result":"x"}`, context.allocator)
	testing.expect(t, is_client_error(inv_err, .Invalid_Params))
	error_destroy(&inv_err, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 1)
	testing.expect(t, rpc.async_session_contains(&s, first_id))
	out, ok_err := schema_complete(
		&s,
		good,
		first_id,
		`{"jsonrpc":"2.0","id":1,"result":"still-pending"}`,
		context.allocator,
	)
	testing.expect(t, ok_err == nil)
	testing.expect_value(t, out.text, "still-pending")
	if len(out.text) > 0 {
		delete(out.text)
	}
	testing.expect_value(t, rpc.async_session_len(&s), 0)
}

@(test)
test_schema_malformed_and_rpc_errors :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(8)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	spec := schema_test_note_schema()
	panic_spec := schema_test_panic_schema()
	params := Schema_Note_Params{label = "q", id = 2}

	bad_writer := schema_make(
		Schema_Note_Params,
		Schema_Note_Result,
		"app_bad",
		schema_test_bad_write,
		schema_test_note_decode,
	)
	sb, sb_err := rpc.async_session_init(2)
	testing.expect(t, sb_err == nil)
	// Request_Builder reports allocation failure, not malformed writer output:
	// the request bytes pass through and occupy a pending id until cancelled.
	bid, bbody, bw_err := schema_begin(&sb, bad_writer, &params)
	testing.expect(t, bid == 1 && len(bbody) > 0)
	testing.expect(t, bw_err == nil)
	if len(bbody) > 0 { delete(bbody, context.allocator) }
	testing.expect_value(t, rpc.async_session_len(&sb), 1)
	testing.expect(t, rpc.async_cancel(&sb, bid))
	rpc.async_session_destroy(&sb)

	_, me0 := schema_decode(spec, "", context.allocator)
	testing.expect(t, is_decode_error(me0, .Wrong_Type))
	error_destroy(&me0, context.allocator)
	_, me1 := schema_decode(spec, `null`, context.allocator)
	testing.expect(t, is_decode_error(me1, .Wrong_Type))
	error_destroy(&me1, context.allocator)
	_, me2 := schema_decode(spec, `"bad\q"`, context.allocator)
	testing.expect(t, is_decode_error(me2, .Invalid_Json))
	error_destroy(&me2, context.allocator)
	_, me3 := schema_decode(spec, `"`, context.allocator)
	testing.expect(t, is_decode_error(me3, .Wrong_Type))
	error_destroy(&me3, context.allocator)

	// Malformed and mismatched responses consume the id but never decode.
	id1, body1, err1 := schema_begin(&s, spec, &params)
	testing.expect(t, err1 == nil)
	if len(body1) > 0 {
		delete(body1)
	}
	_, malformed_err := schema_complete(&s, panic_spec, id1, `not json`, context.allocator)
	testing.expect(t, is_decode_error(malformed_err, .Invalid_Json))
	error_destroy(&malformed_err, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	id2, body2, err2 := schema_begin(&s, spec, &params)
	testing.expect(t, err2 == nil)
	if len(body2) > 0 {
		delete(body2)
	}
	_, id_err := schema_complete(
		&s,
		panic_spec,
		id2,
		`{"jsonrpc":"2.0","id":99,"result":"x"}`,
		context.allocator,
	)
	testing.expect(t, is_decode_error(id_err, .Invalid_Id))
	error_destroy(&id_err, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// RPC error responses return owned errors without calling decode.
	id3, body3, err3 := schema_begin(&s, spec, &params)
	testing.expect(t, err3 == nil)
	if len(body3) > 0 {
		delete(body3)
	}
	_, rpc_err := schema_complete(
		&s,
		panic_spec,
		id3,
		`{"jsonrpc":"2.0","id":3,"error":{"code":-32000,"message":"boom"}}`,
		context.allocator,
	)
	if re, ok := rpc_err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, re.code, i64(-32000))
		testing.expect_value(t, re.message, "boom")
		testing.expect_value(t, re.data, "")
	} else {
		testing.expect(t, false, "expected Rpc_Error")
	}
	error_destroy(&rpc_err, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

}

@(test)
test_schema_terminal_stale_ids :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(3)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	spec := schema_test_note_schema()
	panic_spec := schema_test_panic_schema()
	params := Schema_Note_Params{label = "q", id = 2}

	// A completed id is terminal; duplicate completion is stale and decode
	// is not called again.
	id4, body4, err4 := schema_begin(&s, spec, &params)
	testing.expect(t, err4 == nil)
	if len(body4) > 0 {
		delete(body4)
	}
	done, done_err := schema_complete(
		&s,
		spec,
		id4,
		`{"jsonrpc":"2.0","id":1,"result":"ok"}`,
		context.allocator,
	)
	testing.expect(t, done_err == nil)
	testing.expect_value(t, done.text, "ok")
	if len(done.text) > 0 {
		delete(done.text)
	}
	dup_out, dup_err := schema_complete(
		&s,
		panic_spec,
		id4,
		`{"jsonrpc":"2.0","id":1,"result":"ok"}`,
		context.allocator,
	)
	testing.expect(t, dup_out.text == "")
	testing.expect(t, is_transport_error(dup_err, .Not_Found))
	error_destroy(&dup_err, context.allocator)

	// Cancelled and never-issued ids are stale too.
	id5, body5, err5 := schema_begin(&s, spec, &params)
	testing.expect(t, err5 == nil)
	if len(body5) > 0 {
		delete(body5)
	}
	testing.expect(t, rpc.async_cancel(&s, id5))
	_, cancel_err := schema_complete(
		&s,
		panic_spec,
		id5,
		`{"jsonrpc":"2.0","id":2,"result":"x"}`,
		context.allocator,
	)
	testing.expect(t, is_transport_error(cancel_err, .Not_Found))
	error_destroy(&cancel_err, context.allocator)
	_, never_err := schema_complete(
		&s,
		panic_spec,
		999,
		`{"jsonrpc":"2.0","id":999,"result":"x"}`,
		context.allocator,
	)
	testing.expect(t, is_transport_error(never_err, .Not_Found))
	error_destroy(&never_err, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Decoder failure frees raw and consumes the id; replay never decodes.
	id6, body6, err6 := schema_begin(&s, spec, &params)
	testing.expect(t, err6 == nil)
	if len(body6) > 0 {
		delete(body6)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	_, dec_err := schema_complete(
		&s,
		schema_test_error_schema(),
		id6,
		`{"jsonrpc":"2.0","id":3,"result":"x"}`,
		ta,
	)
	testing.expect(t, is_client_error(dec_err, .Internal))
	error_destroy(&dec_err, ta)
	schema_test_track_clean(t, &track)
	_, replay_err := schema_complete(
		&s,
		panic_spec,
		id6,
		`{"jsonrpc":"2.0","id":3,"result":"x"}`,
		context.allocator,
	)
	testing.expect(t, is_transport_error(replay_err, .Not_Found))
	error_destroy(&replay_err, context.allocator)
}

@(test)
test_schema_no_hidden_alloc_and_decoder_oom :: proc(t: ^testing.T) {
	spec := schema_test_note_schema()
	params := Schema_Note_Params{label = "noheap", id = 3}

	base := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base, base)
	ta := mem.tracking_allocator(&track)
	context.allocator = ta
	made := schema_test_note_schema()
	req := schema_request(made, &params)
	context.allocator = base
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, req.method, "app_note")
	mem.tracking_allocator_destroy(&track)

	track2: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track2, base, base)
	defer mem.tracking_allocator_destroy(&track2)
	ta2 := mem.tracking_allocator(&track2)
	out, derr := schema_decode(spec, `"owned"`, ta2)
	testing.expect(t, derr == nil)
	testing.expect_value(t, out.text, "owned")
	testing.expect_value(t, track2.current_memory_allocated, i64(len(out.text)))
	if len(out.text) > 0 {
		delete(out.text, ta2)
	}
	schema_test_track_clean(t, &track2)

	oom_state := Async_Read_Test_Alloc_State{backing = base, fail_at = 0}
	_, oom_err := schema_decode(spec, `"owned"`, make_counting_allocator(&oom_state))
	testing.expect(t, is_client_error(oom_err, .Alloc_Failed))
	error_destroy(&oom_err, base)
}

@(test)
test_schema_not_wired_into_eip1193_permissions :: proc(t: ^testing.T) {
	testing.expect(t, !is_safe_read_method("app_note"))
	testing.expect(t, !is_safe_read_method("eth_customRead"))
	perms := origin_permissions_init(context.allocator)
	defer origin_permissions_destroy(&perms)
	c := client_init(rpc.client_init(rpc.Mock_Transport{}))
	defer client_destroy(&c)
	caller := Wallet_Caller{origin = "https://app.example", permissions = &perms}
	for method in ([2]string{"app_note", "eth_customRead"}) {
		_, err := wallet_handle_request_from(&c, caller, method, `[]`, context.allocator)
		if ee, ok := err.(Eip1193_Error); ok {
			testing.expect_value(t, ee.code, EIP1193_UNSUPPORTED_METHOD)
		} else {
			testing.expect(t, false, "expected Eip1193_Error")
		}
		error_destroy(&err, context.allocator)
	}
}
