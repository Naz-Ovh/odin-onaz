package client

import "base:runtime"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
CS_Browser_State :: struct {
	session:    ^rpc.Async_Session,
	allocator:  runtime.Allocator,
	body:       []u8,
	id:         u64,
	calls:      int,
	fail_error: rpc.Error,
}

@(private)
cs_browser_begin :: proc(user: rawptr, params: rpc.Eth_Call_Params) -> (u64, rpc.Error) {
	st := (^CS_Browser_State)(user)
	st.calls += 1
	if st.fail_error != nil {
		return 0, st.fail_error
	}
	id, body, err := rpc.simulate_call_begin(st.session, params, st.allocator)
	if err != nil {
		return 0, err
	}
	if len(st.body) > 0 {
		delete(st.body, st.allocator)
	}
	st.id = id
	st.body = body
	return id, nil
}

@(test)
test_contract_simulation_sync_call_wire_and_owned_results :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	int_spec := cs_balance_spec(t)
	str_spec := cs_string_spec(t)
	int_params := CS_Balance_Params{owner = owner}
	str_params: CS_String_Params
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	expected_int_call := cs_expected_calldata(t, owner)
	expected_int_params := base
	expected_int_params.call.to = to
	expected_int_params.call.data = expected_int_call
	expected_int_req := cs_expected_request(t, expected_int_params)
	defer delete(expected_int_call)
	defer delete(expected_int_req)

	// Native synchronous path: captured wire bytes match rpc exactly.
	transport_state := CS_Transport_State{
		response          = CS_U256_ENVELOPE_1,
		capture_allocator = context.allocator,
	}
	defer cs_transport_cleanup(&transport_state)
	c := client_init(rpc.client_init(rpc.Custom_Transport{user = &transport_state, send = cs_transport_send}))
	defer client_destroy(&c)
	got, call_err := contract_simulation_call(&c, to, int_spec, &int_params, base, context.allocator)
	testing.expect(t, call_err == nil && types.u256_eq(got, types.u256_from_u64(42)))
	testing.expect_value(t, string(transport_state.capture), string(expected_int_req))
	testing.expect_value(t, transport_state.send_count, 1)

	// String result remains owned after the response buffer is destroyed/mutated.
	str_transport := CS_Transport_State{response = CS_STRING_ENVELOPE_1}
	c2 := client_init(rpc.client_init(rpc.Custom_Transport{user = &str_transport, send = cs_transport_send}))
	defer client_destroy(&c2)
	got_str, str_err := contract_simulation_call(&c2, to, str_spec, &str_params, base, context.allocator)
	testing.expect(t, str_err == nil && got_str == "hello")
	if str_err == nil {
		delete(got_str, context.allocator)
	} else {
		error_destroy(&str_err)
	}
}

@(test)
test_contract_simulation_async_begin_complete_owned_results :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	str_spec := cs_string_spec(t)
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])
	str_params: CS_String_Params

	// Async begin/complete: response buffer mutation cannot affect owned result.
	s, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)
	response_owned, rcerr := strings.clone(CS_STRING_ENVELOPE_1, context.allocator)
	testing.expect(t, rcerr == nil)
	defer delete(response_owned)
	id, body, berr := contract_simulation_begin(&s, to, str_spec, &str_params, base, context.allocator)
	testing.expect(t, berr == nil && id == 1)
	if len(body) > 0 {
		delete(body)
	}
	// Copy into mutable bytes and mutate after completion.
	response_buf, rberr := make([]u8, len(response_owned), context.allocator)
	testing.expect(t, rberr == nil)
	copy(response_buf, transmute([]u8)response_owned)
	out_str, cerr := contract_simulation_complete(&s, str_spec, id, string(response_buf), context.allocator)
	testing.expect(t, cerr == nil && out_str == "hello")
	for i in 0 ..< len(response_buf) {
		response_buf[i] = 'x'
	}
	testing.expect(t, out_str == "hello")
	if cerr == nil {
		delete(out_str, context.allocator)
	} else {
		error_destroy(&cerr)
	}
	delete(response_buf, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
}

@(test)
test_contract_simulation_browser_begin_decode_and_errors :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	int_spec := cs_balance_spec(t)
	str_spec := cs_string_spec(t)
	int_params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])
	expected_int_call := cs_expected_calldata(t, owner)
	expected_int_params := base
	expected_int_params.call.to = to
	expected_int_params.call.data = expected_int_call
	expected_int_req := cs_expected_request(t, expected_int_params)
	defer delete(expected_int_call)
	defer delete(expected_int_req)

	// Browser composition callback receives owned request parity, calldata freed after begin.
	browser_session, bserr := rpc.async_session_init(2)
	testing.expect(t, bserr == nil)
	defer rpc.async_session_destroy(&browser_session)
	browser_state := CS_Browser_State{session = &browser_session, allocator = context.allocator}
	defer if len(browser_state.body) > 0 {
		delete(browser_state.body, browser_state.allocator)
	}
	bid, browser_err := contract_simulation_begin_browser(
		to, int_spec, &int_params, base, cs_browser_begin, &browser_state, context.allocator,
	)
	testing.expect(t, browser_err == nil && bid == 1 && browser_state.calls == 1)
	testing.expect_value(t, string(browser_state.body), string(expected_int_req))
	testing.expect_value(t, rpc.async_session_len(&browser_session), 1)
	if bid != 0 {
		testing.expect(t, rpc.async_cancel(&browser_session, bid))
	}

	// Browser result decoder uses existing JSON string + ABI path and owned result.
	result_json_buf, rjerr := make([]u8, len(CS_STRING_RESULT_JSON), context.allocator)
	testing.expect(t, rjerr == nil)
	if rjerr == nil {
		text := string(CS_STRING_RESULT_JSON)
		copy(result_json_buf, transmute([]u8)text)
	}
	browser_out, browser_decode_err := contract_simulation_decode(
		str_spec, string(result_json_buf), context.allocator,
	)
	testing.expect(t, browser_decode_err == nil && browser_out == "hello")
	for i in 0 ..< len(result_json_buf) {
		result_json_buf[i] = 'z'
	}
	testing.expect(t, browser_out == "hello")
	if browser_decode_err == nil {
		delete(browser_out, context.allocator)
	} else {
		error_destroy(&browser_decode_err)
	}
	delete(result_json_buf, context.allocator)

	// Callback transport error frees temporary calldata and maps the rpc error.
	fail_state := CS_Browser_State{
		session    = &browser_session,
		allocator  = context.allocator,
		fail_error = rpc.Transport_Error.Not_Configured,
	}
	_, fail_browser := contract_simulation_begin_browser(
		to, int_spec, &int_params, base, cs_browser_begin, &fail_state, context.allocator,
	)
	testing.expect(t, cs_is_client_error(fail_browser, .Internal) == false) // rpc error stays rpc error
	te, is_te := fail_browser.(rpc.Transport_Error)
	testing.expect(t, is_te && te == .Not_Configured)
	error_destroy(&fail_browser)
}
