package ens

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(test)
test_async_ens_address_and_text_known_answers :: proc(t: ^testing.T) {
	resolver := async_test_addr(t, "0x9999999999999999999999999999999999999999")
	block := rpc.Block_Tag(u64(42))
	want_addr := async_test_addr(t, VITALIK_ADDRESS)

	// Address lookup: exact request wire and known answer.
	s, serr := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)
	q_addr := Async_Resolve_Address_Query{
		name               = "vitalik.eth",
		universal_resolver = resolver,
		block              = block,
	}
	id, body, berr := async_resolve_address_begin(&s, &q_addr, context.allocator)
	testing.expect(t, berr == .None && id == 1 && len(body) > 0)
	want_params :: `[{"to":"0x9999999999999999999999999999999999999999","data":"` + VITALIK_RESOLVE_CALL + `"},"0x2a"]`
	want_body := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"method":"eth_call","params":`,
		want_params,
		`}`,
	})
	testing.expect_value(t, string(body), want_body)
	delete(want_body, context.allocator)
	delete(body, context.allocator)
	result_json := strings.concatenate({`"`, VITALIK_RESOLVE_RESULT, `"`})
	defer delete(result_json, context.allocator)
	response := async_rpc_response(1, result_json)
	defer delete(response, context.allocator)
	got_addr, aerr := async_resolve_address_complete(&s, id, response, context.allocator)
	testing.expect(t, aerr == .None && got_addr == want_addr)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Sync equality for the same recorded response.
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = want_params,
		response = response,
	}}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	sync_addr, sync_err := resolve_address(&c, "vitalik.eth", resolver, block)
	testing.expect(t, sync_err == .None && sync_addr == got_addr)

	// Text lookup: shared encoder, strict decoder and known answer.
	text_hex := async_make_text_resolve_hex(t, "hello")
	defer delete(text_hex, context.allocator)
	text_result := strings.concatenate({`"`, text_hex, `"`})
	defer delete(text_result, context.allocator)
	q_text := Async_Get_Text_Query{
		name               = "vitalik.eth",
		key                = "com.twitter",
		universal_resolver = resolver,
		block              = block,
	}
	id2, body2, berr2 := async_get_text_begin(&s, &q_text, context.allocator)
	testing.expect(t, berr2 == .None && id2 == 2 && len(body2) > 0)
	body2_text := string(body2)
	testing.expect(t, strings.contains(body2_text, `"method":"eth_call"`))
	testing.expect(t, strings.contains(body2_text, `"to":"0x9999999999999999999999999999999999999999"`))
	testing.expect(t, strings.contains(body2_text, `"data":"0x9061b923`))
	testing.expect(t, strings.contains(body2_text, `,"0x2a"]}`))
	delete(body2, context.allocator)
	text_resp := async_rpc_response(2, text_result)
	defer delete(text_resp, context.allocator)
	got_text, terr := async_get_text_complete(&s, id2, text_resp, context.allocator)
	testing.expect(t, terr == .None && got_text == "hello")
	delete(got_text, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	mock_text := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = "",
		response = text_resp,
	}}}
	c_text := client.client_init(rpc.client_init(mock_text))
	defer client.client_destroy(&c_text)
	sync_text, sync_terr := get_text(&c_text, "vitalik.eth", "com.twitter", resolver, block)
	testing.expect(t, sync_terr == .None && sync_text == "hello")
	delete(sync_text, context.allocator)

	// Invalid names fail before touching the session; sync error matches.
	bad_q := Async_Resolve_Address_Query{
		name               = "bad name.eth",
		universal_resolver = resolver,
		block              = block,
	}
	_, _, bad_err := async_resolve_address_begin(&s, &bad_q, context.allocator)
	testing.expect_value(t, bad_err, .Disallowed_Character)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Query and session validation.
	_, _, nil_q_err := async_resolve_address_begin(&s, nil, context.allocator)
	testing.expect_value(t, nil_q_err, .Invalid_Query)
	_, _, nil_s_err := async_resolve_address_begin(nil, &q_addr, context.allocator)
	testing.expect_value(t, nil_s_err, .Rpc_Transport_Error)
	_, _, nil_s_nil_q := async_resolve_address_begin(nil, nil, context.allocator)
	testing.expect_value(t, nil_s_nil_q, .Invalid_Query)
	no_block := q_addr
	no_block.block = nil
	_, _, block_err := async_resolve_address_begin(&s, &no_block, context.allocator)
	testing.expect_value(t, block_err, .Invalid_Query)
	zero_resolver := q_addr
	zero_resolver.universal_resolver = {}
	_, _, resolver_err := async_resolve_address_begin(&s, &zero_resolver, context.allocator)
	testing.expect_value(t, resolver_err, .Invalid_Query)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
}

@(private, require_results)
async_test_sync_address_from_response :: proc(response: string) -> (types.Address, Error) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = "",
		response = response,
	}}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	return resolve_address(&c, "vitalik.eth")
}

@(private, require_results)
async_make_resolve_hex :: proc(
	t: ^testing.T,
	inner: []u8,
	resolver: types.Address,
) -> string {
	pts := [2]abi.Abi_Type{abi.Type_Bytes{}, abi.Type_Address{}}
	vals := [2]abi.Abi_Value{
		abi.Val_Bytes{data = inner},
		abi.Val_Address{value = resolver},
	}
	out, oerr := abi.encode_params(pts[:], vals[:], context.allocator)
	testing.expect_value(t, oerr, abi.Error.None)
	defer delete(out, context.allocator)
	return encode_hex(out)
}


@(private)
Async_Raw_Transport :: struct {
	response: string,
}

@(private)
async_test_raw_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, rpc.Error) {
	_ = request
	st := (^Async_Raw_Transport)(user)
	out, aerr := make([]u8, len(st.response), allocator)
	if aerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, st.response)
	return out, nil
}

@(private, require_results)
async_test_sync_address_raw :: proc(raw_response: string) -> (types.Address, Error) {
	st := Async_Raw_Transport{response = raw_response}
	c := client.client_init(rpc.client_init(rpc.Custom_Transport{
		user = &st,
		send = async_test_raw_send,
	}))
	defer client.client_destroy(&c)
	return resolve_address(&c, "vitalik.eth")
}

@(test)
test_async_ens_malformed_empty_oversized_revert_and_parity :: proc(t: ^testing.T) {
	resolver := async_test_addr(t, "0x9999999999999999999999999999999999999999")
	q := Async_Resolve_Address_Query{
		name               = "vitalik.eth",
		universal_resolver = resolver,
		block              = rpc.Block_Tag_Name.Latest,
	}
	want_addr := async_test_addr(t, VITALIK_ADDRESS)

	cases := [?]struct {
		result_json: string,
		want:        Error,
	}{
		{`"0x"`, .Invalid_Response},
		{`"0x1234"`, .Invalid_Response},
		{`"0xzz"`, .Rpc_Decode_Error},
		{`42`, .Rpc_Decode_Error},
		{`null`, .Rpc_Decode_Error},
	}
	for tc in cases {
		response := async_rpc_response(1, tc.result_json)
		defer delete(response, context.allocator)
		s, serr := rpc.async_session_init(2, context.allocator)
		testing.expect(t, serr == nil)
		id, body, berr := async_resolve_address_begin(&s, &q, context.allocator)
		testing.expect(t, berr == .None && id == 1 && len(body) > 0)
		delete(body, context.allocator)
		_, aerr := async_resolve_address_complete(&s, id, response, context.allocator)
		testing.expect_value(t, aerr, tc.want)
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		_, s_err := async_test_sync_address_from_response(response)
		testing.expect_value(t, s_err, tc.want)
		rpc.async_session_destroy(&s)
	}

	// Malformed envelopes are decode errors on both paths.
	bad_envelopes := [?]string{
		`not json`,
		`{"jsonrpc":"2.0","id":1}`,
		`{"jsonrpc":"2.0","id":1,"result":"0x12`,
	}
	for raw_resp in bad_envelopes {
		s, serr := rpc.async_session_init(2, context.allocator)
		testing.expect(t, serr == nil)
		id, body, berr := async_resolve_address_begin(&s, &q, context.allocator)
		testing.expect(t, berr == .None && id == 1 && len(body) > 0)
		delete(body, context.allocator)
		_, aerr := async_resolve_address_complete(&s, id, raw_resp, context.allocator)
		testing.expect_value(t, aerr, .Rpc_Decode_Error)
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		_, s_err := async_test_sync_address_raw(raw_resp)
		testing.expect_value(t, s_err, .Rpc_Decode_Error)
		rpc.async_session_destroy(&s)
	}

	// Revert maps to Rpc_Server_Error and frees the owned RPC error strings.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	revert_resp := async_rpc_error_response(1, "execution reverted", "0x08c379a0")
	defer delete(revert_resp, context.allocator)
	s_rev, serr2 := rpc.async_session_init(2, ta)
	testing.expect(t, serr2 == nil)
	id, body, berr := async_resolve_address_begin(&s_rev, &q, ta)
	testing.expect(t, berr == .None && id == 1 && len(body) > 0)
	delete(body, ta)
	_, rev_err := async_resolve_address_complete(&s_rev, id, revert_resp, ta)
	testing.expect_value(t, rev_err, .Rpc_Server_Error)
	testing.expect_value(t, rpc.async_session_len(&s_rev), 0)
	rpc.async_session_destroy(&s_rev)
	async_test_track_clean(t, &track)
	_, sync_rev := async_test_sync_address_from_response(revert_resp)
	testing.expect_value(t, sync_rev, .Rpc_Server_Error)

	// Escaped JSON result decodes to the same address.
	escaped := strings.concatenate({`"\u0030`, VITALIK_RESOLVE_RESULT[1:], `"`})
	defer delete(escaped, context.allocator)
	s_esc, serr3 := rpc.async_session_init(2, context.allocator)
	testing.expect(t, serr3 == nil)
	id, body, berr = async_resolve_address_begin(&s_esc, &q, context.allocator)
	testing.expect(t, berr == .None && id == 1 && len(body) > 0)
	delete(body, context.allocator)
	esc_resp := async_rpc_response(1, escaped)
	defer delete(esc_resp, context.allocator)
	got_esc, esc_err := async_resolve_address_complete(&s_esc, id, esc_resp, context.allocator)
	testing.expect(t, esc_err == .None && got_esc == want_addr)
	rpc.async_session_destroy(&s_esc)

	// Oversized response is rejected by the session bound before decode.
	big_result := strings.concatenate({`"`, VITALIK_RESOLVE_RESULT, `"`})
	defer delete(big_result, context.allocator)
	big_resp := async_rpc_response(1, big_result)
	defer delete(big_resp, context.allocator)
	testing.expect(t, u64(len(big_resp)) > 64)
	s_cap, serr4 := rpc.async_session_init(2, context.allocator, 64)
	testing.expect(t, serr4 == nil)
	id, body, berr = async_resolve_address_begin(&s_cap, &q, context.allocator)
	testing.expect(t, berr == .None && id == 1 && len(body) > 0)
	delete(body, context.allocator)
	_, cap_err := async_resolve_address_complete(&s_cap, id, big_resp, context.allocator)
	testing.expect_value(t, cap_err, .Rpc_Transport_Error)
	testing.expect_value(t, rpc.async_session_len(&s_cap), 0)
	rpc.async_session_destroy(&s_cap)
	mock_cap := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = "",
		response = big_resp,
	}}}
	c_cap := client.client_init(rpc.client_init(mock_cap))
	c_cap.rpc.max_response_bytes = 64
	defer client.client_destroy(&c_cap)
	_, sync_cap_err := resolve_address(&c_cap, "vitalik.eth")
	testing.expect_value(t, sync_cap_err, .Rpc_Transport_Error)

	// Oversized ABI result (huge zero body) rejects as an invalid response.
	zeros := strings.repeat("00", 4096, context.allocator)
	defer delete(zeros, context.allocator)
	huge_hex := strings.concatenate({`"0x`, zeros, `"`})
	defer delete(huge_hex, context.allocator)
	_, huge_async_err := async_resolve_address_result(huge_hex, context.allocator)
	testing.expect_value(t, huge_async_err, .Invalid_Response)
	huge_resp := async_rpc_response(1, huge_hex)
	defer delete(huge_resp, context.allocator)
	_, huge_sync_err := async_test_sync_address_from_response(huge_resp)
	testing.expect_value(t, huge_sync_err, .Invalid_Response)

	// Stale duplicate completion is terminal and allocates nothing.
	s_dup, serr5 := rpc.async_session_init(2, context.allocator)
	testing.expect(t, serr5 == nil)
	id, body, berr = async_resolve_address_begin(&s_dup, &q, context.allocator)
	testing.expect(t, berr == .None && id == 1 && len(body) > 0)
	delete(body, context.allocator)
	ok_resp := async_rpc_response(1, big_result)
	defer delete(ok_resp, context.allocator)
	addr_ok, ok_err := async_resolve_address_complete(&s_dup, id, ok_resp, context.allocator)
	testing.expect(t, ok_err == .None && addr_ok == want_addr)
	_, dup_err := async_resolve_address_complete(&s_dup, id, ok_resp, context.allocator)
	testing.expect_value(t, dup_err, .Rpc_Transport_Error)
	rpc.async_session_destroy(&s_dup)

	// Empty text ABI value is valid and owned; empty data is invalid.
	empty_text_hex := async_make_text_resolve_hex(t, "")
	defer delete(empty_text_hex, context.allocator)
	empty_text_result := strings.concatenate({`"`, empty_text_hex, `"`})
	defer delete(empty_text_result, context.allocator)
	got_empty, empty_err := async_get_text_result(empty_text_result, context.allocator)
	testing.expect(t, empty_err == .None && got_empty == "")
	if len(got_empty) > 0 {
		delete(got_empty, context.allocator)
	}
	_, empty_data_err := async_get_text_result(`"0x"`, context.allocator)
	testing.expect_value(t, empty_data_err, .Invalid_Response)

	// Zero resolver and zero address are strict decoder errors on both paths.
	zero_inner_hex := async_make_resolve_hex(t, nil, {})
	defer delete(zero_inner_hex, context.allocator)
	zero_inner_result := strings.concatenate({`"`, zero_inner_hex, `"`})
	defer delete(zero_inner_result, context.allocator)
	_, zero_resolver_err := async_resolve_address_result(zero_inner_result, context.allocator)
	testing.expect_value(t, zero_resolver_err, .Resolver_Not_Found)
	zero_resp := async_rpc_response(1, zero_inner_result)
	defer delete(zero_resp, context.allocator)
	_, zero_resolver_sync := async_test_sync_address_from_response(zero_resp)
	testing.expect_value(t, zero_resolver_sync, .Resolver_Not_Found)

	addr_inner_types := [1]abi.Abi_Type{abi.Type_Address{}}
	addr_inner_vals := [1]abi.Abi_Value{abi.Val_Address{value = {}}}
	addr_inner, addr_inner_err := abi.encode_params(
		addr_inner_types[:], addr_inner_vals[:], context.allocator,
	)
	testing.expect_value(t, addr_inner_err, abi.Error.None)
	defer delete(addr_inner, context.allocator)
	nonzero_resolver := async_test_addr(t, "0x394d8eb4a4fdf599384deab25f31d111d755c398")
	zero_addr_hex := async_make_resolve_hex(t, addr_inner, nonzero_resolver)
	defer delete(zero_addr_hex, context.allocator)
	zero_addr_result := strings.concatenate({`"`, zero_addr_hex, `"`})
	defer delete(zero_addr_result, context.allocator)
	_, zero_addr_err := async_resolve_address_result(zero_addr_result, context.allocator)
	testing.expect_value(t, zero_addr_err, .Address_Not_Found)
	zero_addr_resp := async_rpc_response(1, zero_addr_result)
	defer delete(zero_addr_resp, context.allocator)
	_, zero_addr_sync := async_test_sync_address_from_response(zero_addr_resp)
	testing.expect_value(t, zero_addr_sync, .Address_Not_Found)
}

@(test)
test_async_ens_cancel_and_stale :: proc(t: ^testing.T) {
	resolver := async_test_addr(t, "0x9999999999999999999999999999999999999999")
	addr := async_test_addr(t, VITALIK_ADDRESS)
	q := Async_Resolve_Address_Query{
		name               = "vitalik.eth",
		universal_resolver = resolver,
		block              = rpc.Block_Tag_Name.Latest,
	}
	result_json := strings.concatenate({`"`, VITALIK_RESOLVE_RESULT, `"`})
	defer delete(result_json, context.allocator)
	rev_result_json := strings.concatenate({`"`, VITALIK_REVERSE_RESULT, `"`})
	defer delete(rev_result_json, context.allocator)

	// Single-step cancel drops the id and ignores the late reply.
	s1, serr := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s1)
	response := async_rpc_response(1, result_json)
	defer delete(response, context.allocator)
	id, body, berr := async_resolve_address_begin(&s1, &q, context.allocator)
	testing.expect(t, berr == .None && id == 1 && len(body) > 0)
	delete(body, context.allocator)
	testing.expect(t, async_resolve_address_cancel(&s1, id))
	testing.expect_value(t, rpc.async_session_len(&s1), 0)
	testing.expect(t, !async_resolve_address_cancel(&s1, id))
	_, late_err := async_resolve_address_complete(&s1, id, response, context.allocator)
	testing.expect_value(t, late_err, .Rpc_Transport_Error)

	lq := Async_Lookup_Address_Query{
		addr               = addr,
		universal_resolver = resolver,
		block              = rpc.Block_Tag_Name.Latest,
	}

	// Lookup cancel at the reverse step.
	s2, serr2 := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr2 == nil)
	defer rpc.async_session_destroy(&s2)
	state: Async_Lookup_Address_State
	id1, body1, lerr := async_lookup_address_begin(&s2, &state, &lq, context.allocator)
	testing.expect(t, lerr == .None && id1 == 1 && len(body1) > 0)
	delete(body1, context.allocator)
	testing.expect(t, async_lookup_address_cancel(&s2, &state))
	testing.expect_value(t, state.phase, Async_Lookup_Address_Phase.Cancelled)
	testing.expect_value(t, rpc.async_session_len(&s2), 0)
	_, cancel_err := async_lookup_address_complete(&s2, &state, id1, response)
	testing.expect_value(t, cancel_err, .Stale_Response)
	_, step_err := async_lookup_address_step(&state, id1, rev_result_json)
	testing.expect_value(t, step_err, .Stale_Response)

	// Lookup cancel at the forward step after reverse succeeds.
	s3, serr3 := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr3 == nil)
	defer rpc.async_session_destroy(&s3)
	rev_resp := async_rpc_response(1, rev_result_json)
	defer delete(rev_resp, context.allocator)
	fwd_resp := async_rpc_response(2, result_json)
	defer delete(fwd_resp, context.allocator)
	state3: Async_Lookup_Address_State
	id1, body1, lerr = async_lookup_address_begin(&s3, &state3, &lq, context.allocator)
	testing.expect(t, lerr == .None && id1 == 1 && len(body1) > 0)
	delete(body1, context.allocator)
	out1, oerr1 := async_lookup_address_complete(&s3, &state3, id1, rev_resp)
	testing.expect(t, oerr1 == .None && !out1.done && out1.id == 2 && len(out1.body) > 0)
	delete(out1.body, context.allocator)
	testing.expect(t, async_lookup_address_cancel(&s3, &state3))
	testing.expect_value(t, state3.phase, Async_Lookup_Address_Phase.Cancelled)
	testing.expect_value(t, rpc.async_session_len(&s3), 0)
	_, fwd_cancel_err := async_lookup_address_complete(&s3, &state3, out1.id, fwd_resp)
	testing.expect_value(t, fwd_cancel_err, .Stale_Response)

	// Stale id while forward is pending leaves state and session untouched.
	s4, serr4 := rpc.async_session_init(4, context.allocator)
	testing.expect(t, serr4 == nil)
	defer rpc.async_session_destroy(&s4)
	state4: Async_Lookup_Address_State
	id1, body1, lerr = async_lookup_address_begin(&s4, &state4, &lq, context.allocator)
	testing.expect(t, lerr == .None && id1 == 1 && len(body1) > 0)
	delete(body1, context.allocator)
	out1, oerr1 = async_lookup_address_complete(&s4, &state4, id1, rev_resp)
	testing.expect(t, oerr1 == .None && !out1.done && out1.id == 2 && len(out1.body) > 0)
	delete(out1.body, context.allocator)
	stale_out, stale_err := async_lookup_address_complete(&s4, &state4, id1, rev_resp)
	testing.expect(t, stale_err == .Stale_Response && !stale_out.done && stale_out.id == 0)
	testing.expect_value(t, state4.phase, Async_Lookup_Address_Phase.Forward)
	testing.expect_value(t, state4.pending_id, u64(2))
	testing.expect_value(t, rpc.async_session_len(&s4), 1)
	out2, oerr2 := async_lookup_address_complete(&s4, &state4, out1.id, fwd_resp)
	testing.expect(t, oerr2 == .None && out2.done && out2.name == "vitalik.eth")
	testing.expect_value(t, rpc.async_session_len(&s4), 0)
	delete(out2.name, context.allocator)
	async_lookup_address_abort(&state4)
}
