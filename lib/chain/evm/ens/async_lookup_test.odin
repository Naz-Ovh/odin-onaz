package ens

import "core:mem"
import "core:strings"
import "core:testing"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"

@(test)
test_async_ens_reverse_known_answer_and_forward_mismatch :: proc(t: ^testing.T) {
	resolver := async_test_addr(t, "0x8888888888888888888888888888888888888888")
	addr := async_test_addr(t, VITALIK_ADDRESS)
	block := rpc.Block_Tag(u64(42))
	q := Async_Lookup_Address_Query{
		addr               = addr,
		universal_resolver = resolver,
		block              = block,
	}
	want_rev_params :: `[{"to":"0x8888888888888888888888888888888888888888","data":"` + VITALIK_REVERSE_CALL + `"},"0x2a"]`
	want_fwd_params :: `[{"to":"0x8888888888888888888888888888888888888888","data":"` + VITALIK_RESOLVE_CALL + `"},"0x2a"]`
	rev_result_json := strings.concatenate({`"`, VITALIK_REVERSE_RESULT, `"`})
	defer delete(rev_result_json, context.allocator)
	fwd_result_json := strings.concatenate({`"`, VITALIK_RESOLVE_RESULT, `"`})
	defer delete(fwd_result_json, context.allocator)
	rev_resp := async_rpc_response(1, rev_result_json)
	defer delete(rev_resp, context.allocator)
	fwd_resp := async_rpc_response(2, fwd_result_json)
	defer delete(fwd_resp, context.allocator)

	s, serr := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)
	state: Async_Lookup_Address_State
	id, body, berr := async_lookup_address_begin(&s, &state, &q, context.allocator)
	testing.expect(t, berr == .None && id == 1 && len(body) > 0)
	want_rev_body := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"method":"eth_call","params":`,
		want_rev_params,
		`}`,
	})
	testing.expect_value(t, string(body), want_rev_body)
	delete(want_rev_body, context.allocator)
	delete(body, context.allocator)
	out1, oerr1 := async_lookup_address_complete(&s, &state, id, rev_resp)
	testing.expect(t, oerr1 == .None && !out1.done && out1.id == 2 && len(out1.body) > 0)
	testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Forward)
	testing.expect_value(t, state.query.universal_resolver, resolver)
	testing.expect_value(t, state.query.block, block)
	want_fwd_body := strings.concatenate({
		`{"jsonrpc":"2.0","id":2,"method":"eth_call","params":`,
		want_fwd_params,
		`}`,
	})
	testing.expect_value(t, string(out1.body), want_fwd_body)
	delete(want_fwd_body, context.allocator)
	delete(out1.body, context.allocator)
	out2, oerr2 := async_lookup_address_complete(&s, &state, out1.id, fwd_resp)
	testing.expect(t, oerr2 == .None && out2.done && out2.name == "vitalik.eth")
	testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Done)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Sync lookup on the same exact wire yields the same confirmed name.
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_call", params = want_rev_params, response = rev_resp},
		{method = "eth_call", params = want_fwd_params, response = fwd_resp},
	}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	sync_name, sync_err := lookup_address(&c, addr, resolver, block)
	testing.expect(t, sync_err == .None && sync_name == out2.name)
	delete(sync_name, context.allocator)
	delete(out2.name, context.allocator)

	// Forward mismatch returns Forward_Mismatch and frees the primary name.
	bad_hex, _ := strings.replace(
		VITALIK_RESOLVE_RESULT,
		"d8da6bf26964af9d7eed9e03e53415d37aa96045",
		"f39fd6e51aad88f6f4ce6ab8827279cfffb92266",
		1,
	)
	defer delete(bad_hex, context.allocator)
	bad_result_json := strings.concatenate({`"`, bad_hex, `"`})
	defer delete(bad_result_json, context.allocator)
	bad_resp := async_rpc_response(2, bad_result_json)
	defer delete(bad_resp, context.allocator)
	s_bad, serr2 := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr2 == nil)
	defer rpc.async_session_destroy(&s_bad)
	state_bad: Async_Lookup_Address_State
	id1, body1, berr1 := async_lookup_address_begin(&s_bad, &state_bad, &q, context.allocator)
	testing.expect(t, berr1 == .None && id1 == 1 && len(body1) > 0)
	delete(body1, context.allocator)
	out1, oerr1 = async_lookup_address_complete(&s_bad, &state_bad, id1, rev_resp)
	testing.expect(t, oerr1 == .None && !out1.done && out1.id == 2 && len(out1.body) > 0)
	delete(out1.body, context.allocator)
	bad_out, bad_err := async_lookup_address_complete(&s_bad, &state_bad, out1.id, bad_resp)
	testing.expect(t, bad_err == .Forward_Mismatch && !bad_out.done && len(bad_out.name) == 0)
	testing.expect_value(t, state_bad.phase, Async_Lookup_Address_Phase.Failed)
	testing.expect_value(t, rpc.async_session_len(&s_bad), 0)
	async_lookup_address_abort(&state_bad)

	mock_bad := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_call", params = want_rev_params, response = rev_resp},
		{method = "eth_call", params = want_fwd_params, response = bad_resp},
	}}
	c_bad := client.client_init(rpc.client_init(mock_bad))
	defer client.client_destroy(&c_bad)
	_, sync_bad_err := lookup_address(&c_bad, addr, resolver, block)
	testing.expect_value(t, sync_bad_err, .Forward_Mismatch)

	// Empty primary name returns Name_Not_Found on both paths.
	empty_rev_hex := async_make_reverse_empty_hex(t)
	defer delete(empty_rev_hex, context.allocator)
	empty_rev_result := strings.concatenate({`"`, empty_rev_hex, `"`})
	defer delete(empty_rev_result, context.allocator)
	empty_rev_resp := async_rpc_response(1, empty_rev_result)
	defer delete(empty_rev_resp, context.allocator)
	s_empty, serr3 := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr3 == nil)
	defer rpc.async_session_destroy(&s_empty)
	state_empty: Async_Lookup_Address_State
	id_e, body_e, berr_e := async_lookup_address_begin(&s_empty, &state_empty, &q, context.allocator)
	testing.expect(t, berr_e == .None && id_e == 1 && len(body_e) > 0)
	delete(body_e, context.allocator)
	_, empty_err := async_lookup_address_complete(&s_empty, &state_empty, id_e, empty_rev_resp)
	testing.expect_value(t, empty_err, .Name_Not_Found)
	testing.expect_value(t, state_empty.phase, Async_Lookup_Address_Phase.Failed)
	testing.expect_value(t, rpc.async_session_len(&s_empty), 0)

	mock_empty := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = want_rev_params,
		response = empty_rev_resp,
	}}}
	c_empty := client.client_init(rpc.client_init(mock_empty))
	defer client.client_destroy(&c_empty)
	_, sync_empty_err := lookup_address(&c_empty, addr, resolver, block)
	testing.expect_value(t, sync_empty_err, .Name_Not_Found)
}

@(test)
test_async_ens_browser_start_step_and_validation :: proc(t: ^testing.T) {
	resolver := async_test_addr(t, "0x8888888888888888888888888888888888888888")
	addr := async_test_addr(t, VITALIK_ADDRESS)
	q := Async_Lookup_Address_Query{
		addr               = addr,
		universal_resolver = resolver,
		block              = rpc.Block_Tag(u64(42)),
	}
	rev_result_json := strings.concatenate({`"`, VITALIK_REVERSE_RESULT, `"`})
	defer delete(rev_result_json, context.allocator)
	fwd_result_json := strings.concatenate({`"`, VITALIK_RESOLVE_RESULT, `"`})
	defer delete(fwd_result_json, context.allocator)

	s, serr := rpc.async_session_init(8, context.allocator)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)
	state: Async_Lookup_Address_State
	req, rerr := async_lookup_address_start(&state, &q, context.allocator)
	testing.expect(t, rerr == .None && req.build != nil && len(req.state.data) > 0)
	desc := async_request_descriptor(&req)
	testing.expect(t, desc.method == "eth_call" && desc.user != nil && desc.build != nil)
	id, body, berr := client.async_read_begin(&s, desc, context.allocator)
	testing.expect(t, berr == nil && id == 1 && len(body) > 0)
	delete(body, context.allocator)
	async_request_destroy(&req)
	testing.expect_value(t, req.build, rpc.Async_Params_Builder(nil))
	testing.expect_value(t, async_lookup_address_on_sent(&state, id), Error.None)
	testing.expect_value(t, async_lookup_address_pending_id(&state), u64(1))
	testing.expect_value(t, async_lookup_address_on_sent(&state, id + 1), .Invalid_Query)
	upd1, uerr1 := async_lookup_address_step(&state, id, rev_result_json)
	testing.expect(t, uerr1 == .None && !upd1.done && upd1.request.build != nil)
	testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Forward)
	id2, body2, berr2 := client.async_read_begin(
		&s, async_request_descriptor(&upd1.request), context.allocator,
	)
	testing.expect(t, berr2 == nil && id2 == 2 && len(body2) > 0)
	delete(body2, context.allocator)
	async_request_destroy(&upd1.request)
	testing.expect_value(t, async_lookup_address_on_sent(&state, id2), Error.None)
	upd2, uerr2 := async_lookup_address_step(&state, id2, fwd_result_json)
	testing.expect(t, uerr2 == .None && upd2.done && upd2.name == "vitalik.eth")
	delete(upd2.name, context.allocator)
	testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Done)

	// Validation and reusable terminal state.
	_, bad_q := async_lookup_address_start(&state, nil, context.allocator)
	testing.expect_value(t, bad_q, .Invalid_Query)
	empty_q := q
	empty_q.block = nil
	_, no_block := async_lookup_address_start(&state, &empty_q, context.allocator)
	testing.expect_value(t, no_block, .Invalid_Query)
	zero_q := q
	zero_q.universal_resolver = {}
	_, zero_res := async_lookup_address_start(&state, &zero_q, context.allocator)
	testing.expect_value(t, zero_res, .Invalid_Query)
	req2, reuse_err := async_lookup_address_start(&state, &q, context.allocator)
	testing.expect(t, reuse_err == .None && req2.build != nil)
	async_request_destroy(&req2)
	testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Reverse)
	_, active_err := async_lookup_address_start(&state, &q, context.allocator)
	testing.expect_value(t, active_err, .Invalid_Query)
	async_lookup_address_abort(&state)
	testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Cancelled)
	req3, after_abort := async_lookup_address_start(&state, &q, context.allocator)
	testing.expect(t, after_abort == .None && req3.build != nil)
	async_request_destroy(&req3)
	async_lookup_address_abort(&state)
	testing.expect_value(t, state.pending_id, u64(0))
}

@(test)
test_async_ens_allocation_failure_sweeps :: proc(t: ^testing.T) {
	resolver := async_test_addr(t, "0x8888888888888888888888888888888888888888")
	addr := async_test_addr(t, VITALIK_ADDRESS)
	want_addr := async_test_addr(t, VITALIK_ADDRESS)
	q_addr := Async_Resolve_Address_Query{
		name               = "vitalik.eth",
		universal_resolver = resolver,
		block              = rpc.Block_Tag(u64(7)),
	}
	q_text := Async_Get_Text_Query{
		name               = "vitalik.eth",
		key                = "com.twitter",
		universal_resolver = resolver,
		block              = rpc.Block_Tag(u64(7)),
	}

	// Encoder/request/builder sweep for addr and text begins.
	saw_addr_begin := false
	for fail_at in 0 ..< 256 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		s, serr := rpc.async_session_init(4, ta)
		testing.expect(t, serr == nil)
		st := Async_Test_Alloc_State{backing = ta, fail_at = fail_at}
		id, body, berr := async_resolve_address_begin(&s, &q_addr, async_test_allocator(&st))
		if berr == .None {
			testing.expect(t, id == 1 && len(body) > 0)
			saw_addr_begin = true
			delete(body, ta)
			_ = rpc.async_cancel(&s, id)
		} else {
			testing.expect(t, id == 0 && len(body) == 0)
			testing.expect_value(t, rpc.async_session_len(&s), 0)
		}
		rpc.async_session_destroy(&s)
		async_test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, saw_addr_begin)

	saw_text_begin := false
	for fail_at in 0 ..< 256 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		s, serr := rpc.async_session_init(4, ta)
		testing.expect(t, serr == nil)
		st := Async_Test_Alloc_State{backing = ta, fail_at = fail_at}
		id, body, berr := async_get_text_begin(&s, &q_text, async_test_allocator(&st))
		if berr == .None {
			testing.expect(t, id == 1 && len(body) > 0)
			saw_text_begin = true
			delete(body, ta)
			_ = rpc.async_cancel(&s, id)
		} else {
			testing.expect(t, id == 0 && len(body) == 0)
			testing.expect_value(t, rpc.async_session_len(&s), 0)
		}
		rpc.async_session_destroy(&s)
		async_test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, saw_text_begin)

	saw_request := false
	for fail_at in 0 ..< 256 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		st := Async_Test_Alloc_State{backing = ta, fail_at = fail_at}
		req, rerr := async_resolve_address_request(&q_addr, async_test_allocator(&st))
		if rerr == .None {
			saw_request = true
			async_request_destroy(&req)
		}
		async_test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, saw_request)

	// Completion sweep through escaped JSON and strict ABI decode.
	escaped := strings.concatenate({`"\u0030`, VITALIK_RESOLVE_RESULT[1:], `"`})
	defer delete(escaped, context.allocator)
	escaped_resp := async_rpc_response(1, escaped)
	defer delete(escaped_resp, context.allocator)
	saw_complete := false
	for fail_at in 0 ..< 256 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		s, serr := rpc.async_session_init(2, ta)
		testing.expect(t, serr == nil)
		id, body, berr := async_resolve_address_begin(&s, &q_addr, ta)
		testing.expect(t, berr == .None && id == 1 && len(body) > 0)
		if len(body) > 0 {
			delete(body, ta)
		}
		st := Async_Test_Alloc_State{backing = ta, fail_at = fail_at}
		got, err := async_resolve_address_complete(
			&s, id, escaped_resp, async_test_allocator(&st),
		)
		if err == .None {
			testing.expect(t, got == want_addr)
			saw_complete = true
		} else {
			testing.expect(t, err != .None)
		}
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		rpc.async_session_destroy(&s)
		async_test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, saw_complete)

	// Full reverse-plus-forward flow sweep with one counting allocator.
	q_lookup := Async_Lookup_Address_Query{
		addr               = addr,
		universal_resolver = resolver,
		block              = rpc.Block_Tag(u64(7)),
	}
	rev_result_json := strings.concatenate({`"`, VITALIK_REVERSE_RESULT, `"`})
	defer delete(rev_result_json, context.allocator)
	fwd_result_json := strings.concatenate({`"`, VITALIK_RESOLVE_RESULT, `"`})
	defer delete(fwd_result_json, context.allocator)
	rev_resp := async_rpc_response(1, rev_result_json)
	defer delete(rev_resp, context.allocator)
	fwd_resp := async_rpc_response(2, fwd_result_json)
	defer delete(fwd_resp, context.allocator)
	saw_lookup := false
	for fail_at in 0 ..< 256 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		s, serr := rpc.async_session_init(4, ta)
		testing.expect(t, serr == nil)
		state: Async_Lookup_Address_State
		st := Async_Test_Alloc_State{backing = ta, fail_at = fail_at}
		alloc := async_test_allocator(&st)
		id1, body1, berr := async_lookup_address_begin(&s, &state, &q_lookup, alloc)
		if berr != .None {
			testing.expect(t, id1 == 0 && len(body1) == 0)
			testing.expect_value(t, rpc.async_session_len(&s), 0)
		} else {
			testing.expect(t, id1 == 1 && len(body1) > 0)
			delete(body1, ta)
			out1, oerr1 := async_lookup_address_complete(&s, &state, id1, rev_resp)
			if oerr1 != .None {
				testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Failed)
				testing.expect_value(t, rpc.async_session_len(&s), 0)
			} else {
				testing.expect(t, !out1.done && out1.id == 2 && len(out1.body) > 0)
				delete(out1.body, ta)
				out2, oerr2 := async_lookup_address_complete(
					&s, &state, out1.id, fwd_resp,
				)
				if oerr2 == .None {
					testing.expect(t, out2.done && out2.name == "vitalik.eth")
					saw_lookup = true
					delete(out2.name, ta)
				} else {
					testing.expect(t, !out2.done && len(out2.name) == 0)
					testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Failed)
					testing.expect_value(t, rpc.async_session_len(&s), 0)
				}
			}
		}
		async_lookup_address_abort(&state)
		rpc.async_session_destroy(&s)
		async_test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, saw_lookup)
}
