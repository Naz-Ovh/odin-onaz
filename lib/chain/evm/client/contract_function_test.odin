package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
CF_Balance_Params :: struct {
	owner: types.Address,
}

@(private)
CF_Balance_Spec :: Contract_Function(CF_Balance_Params, types.U256)

@(private)
CF_BAL_INPUTS := [1]abi.Abi_Param{{name = "owner", type = abi.Type_Address{}}}
@(private)
CF_BAL_OUTPUTS := [1]abi.Abi_Param{{name = "", type = abi.Type_Uint{bits = 256}}}

@(private)
CF_RESULT_HEX :: "0x000000000000000000000000000000000000000000000000000000000000002a"
@(private)
CF_RESULT_JSON :: `"0x000000000000000000000000000000000000000000000000000000000000002a"`
@(private)
CF_ENVELOPE_1_OK :: `{"jsonrpc":"2.0","id":1,"result":"0x000000000000000000000000000000000000000000000000000000000000002a"}`
@(private)
CF_ENVELOPE_1_ERR :: `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"execution failed"}}`
@(private)
CF_ENVELOPE_2_BAD :: `{"jsonrpc":"2.0","id":2,"result":"0x12"}`

@(private)
cf_balance_function :: proc() -> abi.Abi_Function {
	return abi.Abi_Function{name = "balanceOf", inputs = CF_BAL_INPUTS[:], outputs = CF_BAL_OUTPUTS[:]}
}

@(private)
cf_balance_encode :: proc(params: ^CF_Balance_Params, selector: [4]u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	values := [1]abi.Abi_Value{abi.Val_Address{value = params.owner}}
	return contract_function_encode_call(selector, param_types[:], values[:], allocator)
}

@(private)
cf_balance_decode :: proc(raw: []u8, allocator: runtime.Allocator) -> (types.U256, Error) {
	return_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	values, err := abi.decode_params(return_types[:], raw, allocator)
	if err != .None {
		return {}, Error(err)
	}
	defer abi.values_destroy(values, allocator)
	if len(values) != 1 {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	value, ok := values[0].(abi.Val_Uint)
	if !ok {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return value.value, nil
}

@(private)
cf_balance_panic_decode :: proc(raw: []u8, allocator: runtime.Allocator) -> (types.U256, Error) {
	_ = raw
	_ = allocator
	panic("decoder called for stale response")
}

@(private)
cf_wrong_selector_encode :: proc(params: ^CF_Balance_Params, selector: [4]u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = params
	_ = selector
	wrong := [4]u8{0x06, 0xfd, 0xde, 0x03}
	return contract_function_encode_call(wrong, nil, nil, allocator)
}

@(private)
cf_balance_spec :: proc(t: ^testing.T, allocator := context.allocator) -> CF_Balance_Spec {
	spec, err := contract_function_make(
		CF_Balance_Params,
		types.U256,
		cf_balance_function(),
		cf_balance_encode,
		cf_balance_decode,
		allocator,
	)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, allocator)
	}
	return spec
}

@(private)
cf_bytes_equal :: proc(a, b: []u8) -> bool {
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
cf_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
cf_expected_call :: proc(t: ^testing.T, owner: types.Address) -> []u8 {
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	values := [1]abi.Abi_Value{abi.Val_Address{value = owner}}
	call, err := abi.encode_call("balanceOf(address)", param_types[:], values[:], context.allocator)
	testing.expect_value(t, err, abi.Error.None)
	return call
}

@(private)
cf_extract_params :: proc(body: string) -> string {
	needle := `"params":`
	at := strings.index(body, needle)
	if at < 0 || len(body) < 1 {
		return ""
	}
	start := at + len(needle)
	return body[start:len(body) - 1]
}

@(test)
test_contract_function_native_and_browser_parity :: proc(t: ^testing.T) {
	owner := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	spec := cf_balance_spec(t)
	testing.expect(t, spec.selector == abi.function_selector("balanceOf(address)"))
	params := CF_Balance_Params{owner = owner}
	block := rpc.Block_Tag(u64(0x10))
	expected_call := cf_expected_call(t, owner)
	defer delete(expected_call)

	ref_session, rerr := rpc.async_session_init(2)
	testing.expect(t, rerr == nil)
	defer rpc.async_session_destroy(&ref_session)
	ref_query := Async_Call_Query{to = to, calldata = expected_call, block = block}
	ref_id, ref_body, berr := async_read_begin(&ref_session, async_call_request(&ref_query))
	testing.expect(t, berr == nil && ref_id == 1)
	defer delete(ref_body)
	expected_params := cf_extract_params(string(ref_body))
	testing.expect(t, strings.contains(expected_params, `"0x10"`))

	response := strings.builder_make()
	defer strings.builder_destroy(&response)
	strings.write_string(&response, `{"jsonrpc":"2.0","id":1,"result":`)
	strings.write_string(&response, CF_RESULT_JSON)
	strings.write_byte(&response, '}')
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method = "eth_call",
		params = expected_params,
		response = strings.to_string(response),
	}}}
	client := client_init(rpc.client_init(mock))
	defer client_destroy(&client)
	got, call_err := contract_function_call(&client, to, spec, &params, block, context.allocator)
	testing.expect(t, call_err == nil && types.u256_eq(got, types.u256_from_u64(42)))

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	query: Async_Call_Query
	prep_err := contract_function_request(spec, to, &params, block, &query, ta)
	testing.expect(t, prep_err == nil)
	testing.expect_value(t, query.to, to)
	testing.expect(t, query.block == block)
	testing.expect(t, cf_bytes_equal(query.calldata, expected_call))

	browser_session, sierr := rpc.async_session_init(2)
	testing.expect(t, sierr == nil)
	defer rpc.async_session_destroy(&browser_session)
	browser_req := async_call_request(&query)
	bid, bbody, bberr := rpc.async_begin_builder(
		&browser_session, browser_req.method, browser_req.user, browser_req.build,
	)
	testing.expect(t, bberr == nil && bid == ref_id && string(bbody) == string(ref_body))
	if len(bbody) > 0 {
		delete(bbody)
	}
	contract_function_request_destroy(&query, ta)
	cf_track_clean(t, &track)

	browser_result, decode_err := contract_function_decode(spec, CF_RESULT_JSON, context.allocator)
	testing.expect(t, decode_err == nil && types.u256_eq(browser_result, types.u256_from_u64(42)))
}

@(test)
test_contract_function_async_stale_malformed_errors_and_selector :: proc(t: ^testing.T) {
	owner := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	spec := cf_balance_spec(t)
	params := CF_Balance_Params{owner = owner}
	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	id, body, berr := contract_function_begin(&s, to, spec, &params)
	testing.expect(t, berr == nil && id == 1)
	if len(body) > 0 {
		delete(body)
	}
	got, cerr := contract_function_complete(&s, spec, id, CF_ENVELOPE_1_OK, context.allocator)
	testing.expect(t, cerr == nil && types.u256_eq(got, types.u256_from_u64(42)))
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Stale completion fails before invoking the decoder.
	panic_spec, pmerr := contract_function_make(
		CF_Balance_Params,
		types.U256,
		cf_balance_function(),
		cf_balance_encode,
		cf_balance_panic_decode,
		context.allocator,
	)
	testing.expect(t, pmerr == nil)
	stale, stale_err := contract_function_complete(&s, panic_spec, id, CF_ENVELOPE_1_OK, context.allocator)
	testing.expect(t, stale_err != nil && types.u256_is_zero(stale))
	error_destroy(&stale_err, context.allocator)

	// Error envelope and malformed result both consume the id and return errors.
	id, body, berr = contract_function_begin(&s, to, spec, &params)
	testing.expect(t, berr == nil && id == 2)
	if len(body) > 0 {
		delete(body)
	}
	err_envelope := `{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"execution failed"}}`
	_, rpc_err := contract_function_complete(&s, spec, id, err_envelope, context.allocator)
	testing.expect(t, rpc_err != nil)
	error_destroy(&rpc_err, context.allocator)

	id, body, berr = contract_function_begin(&s, to, spec, &params)
	testing.expect(t, berr == nil && id == 3)
	if len(body) > 0 {
		delete(body)
	}
	bad_envelope := `{"jsonrpc":"2.0","id":3,"result":"0x12"}`
	bad_val, bad_err := contract_function_complete(&s, spec, id, bad_envelope, context.allocator)
	testing.expect(t, bad_err != nil && types.u256_is_zero(bad_val))
	error_destroy(&bad_err, context.allocator)
	_, bad_browser := contract_function_decode(spec, `"0x12"`, context.allocator)
	testing.expect(t, bad_browser != nil)
	error_destroy(&bad_browser, context.allocator)

	// Wrong selector is rejected before a session or RPC sees the call.
	wrong_spec, wrong_make_err := contract_function_make(
		CF_Balance_Params,
		types.U256,
		cf_balance_function(),
		cf_wrong_selector_encode,
		cf_balance_decode,
		context.allocator,
	)
	testing.expect(t, wrong_make_err == nil)
	before_len := rpc.async_session_len(&s)
	_, wrong_body, wrong_begin := contract_function_begin(&s, to, wrong_spec, &params)
	testing.expect(t, wrong_begin != nil && len(wrong_body) == 0)
	testing.expect(t, is_client_error(wrong_begin, .Invalid_Params) || is_abi_error(wrong_begin, .Selector_Mismatch))
	error_destroy(&wrong_begin, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), before_len)
	var_query: Async_Call_Query
	wrong_req := contract_function_request(wrong_spec, to, &params, rpc.Block_Tag_Name.Latest, &var_query, context.allocator)
	testing.expect(t, wrong_req != nil)
	if wrong_req != nil {
		is_sel := is_abi_error(wrong_req, .Selector_Mismatch)
		testing.expect(t, is_sel)
		error_destroy(&wrong_req, context.allocator)
	}

	// Invalid descriptor / missing params fail safely and allocate nothing.
	zero_spec: CF_Balance_Spec
	zero_query: Async_Call_Query
	zerr := contract_function_request(zero_spec, to, &params, rpc.Block_Tag_Name.Latest, &zero_query, context.allocator)
	testing.expect(t, zerr != nil)
	error_destroy(&zerr, context.allocator)
	nil_params_err := contract_function_request(spec, to, nil, rpc.Block_Tag_Name.Latest, &zero_query, context.allocator)
	testing.expect(t, nil_params_err != nil)
	error_destroy(&nil_params_err, context.allocator)
}

@(private)
is_abi_error :: proc(err: Error, want: abi.Error) -> bool {
	if err == nil {
		return false
	}
	if e, ok := err.(abi.Error); ok {
		return e == want
	}
	return false
}

@(test)
test_contract_function_allocation_comparison_and_cleanup :: proc(t: ^testing.T) {
	owner := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	spec := cf_balance_spec(t)
	params := CF_Balance_Params{owner = owner}
	args := [1]abi.Abi_Value{abi.Val_Address{value = owner}}
	block := rpc.Block_Tag_Name.Latest
	response := strings.builder_make()
	defer strings.builder_destroy(&response)
	strings.write_string(&response, `{"jsonrpc":"2.0","id":1,"result":`)
	strings.write_string(&response, CF_RESULT_JSON)
	strings.write_byte(&response, '}')
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method = "eth_call",
		params = "",
		response = strings.to_string(response),
	}}}
	client := client_init(rpc.client_init(mock))
	defer client_destroy(&client)

	track_a: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_a, context.allocator)
	defer mem.tracking_allocator_destroy(&track_a)
	alloc_a := mem.tracking_allocator(&track_a)
	typed, typed_err := contract_function_call(&client, to, spec, &params, block, alloc_a)
	typed_count := track_a.total_allocation_count
	typed_bytes := track_a.total_memory_allocated
	testing.expect(t, typed_err == nil && types.u256_eq(typed, types.u256_from_u64(42)))
	cf_track_clean(t, &track_a)

	// Equivalent existing path uses call_contract_selector with Abi_Value args.
	client2 := client_init(rpc.client_init(mock))
	defer client_destroy(&client2)
	track_b: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_b, context.allocator)
	defer mem.tracking_allocator_destroy(&track_b)
	alloc_b := mem.tracking_allocator(&track_b)
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	return_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	existing, existing_err := call_contract_selector(
		&client2, to, spec.selector, param_types[:], args[:], return_types[:], block, alloc_b,
	)
	existing_count := track_b.total_allocation_count
	existing_bytes := track_b.total_memory_allocated
	testing.expect(t, existing_err == nil && len(existing) == 1)
	if existing_err == nil {
		value, ok := existing[0].(abi.Val_Uint)
		testing.expect(t, ok && types.u256_eq(value.value, types.u256_from_u64(42)))
		abi.values_destroy(existing, alloc_b)
	} else {
		error_destroy(&existing_err, alloc_b)
	}
	cf_track_clean(t, &track_b)
	testing.expect(t, typed_count <= existing_count)
	testing.expect(t, typed_bytes <= existing_bytes)
}

@(test)
test_contract_function_make_rejects_invalid_output_type :: proc(t: ^testing.T) {
	bad_outputs := [1]abi.Abi_Param{{type = abi.Type_Uint{bits = 7}}}
	bad_fn := abi.Abi_Function{name = "bad", inputs = CF_BAL_INPUTS[:], outputs = bad_outputs[:]}
	_, err := contract_function_make(
		CF_Balance_Params,
		types.U256,
		bad_fn,
		cf_balance_encode,
		cf_balance_decode,
		context.allocator,
	)
	testing.expect(t, err != nil)
	error_destroy(&err, context.allocator)
}

@(test)
test_contract_function_encode_oom_and_zero_arg_cleanup :: proc(t: ^testing.T) {
	selector := abi.function_selector("balanceOf(address)")
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	values := [1]abi.Abi_Value{abi.Val_Address{value = must_addr(ANVIL0_HEX)}}
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	out, oom_err := contract_function_encode_call(
		selector, param_types[:], values[:], make_counting_allocator(&state),
	)
	testing.expect(t, oom_err != nil && len(out) == 0)
	if oom_err != nil {
		testing.expect(t, is_abi_error(oom_err, .Alloc_Failed))
		error_destroy(&oom_err, context.allocator)
	}

	spec := cf_balance_spec(t)
	params := CF_Balance_Params{owner = must_addr(ANVIL0_HEX)}
	query: Async_Call_Query
	fail_state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	req_err := contract_function_request(
		spec, must_addr(ANVIL1_HEX), &params, rpc.Block_Tag_Name.Latest, &query,
		make_counting_allocator(&fail_state),
	)
	testing.expect(t, req_err != nil && len(query.calldata) == 0)
	error_destroy(&req_err, context.allocator)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	zero, zerr := contract_function_encode_call(selector, nil, nil, ta)
	testing.expect(t, zerr == nil && len(zero) == 4)
	testing.expect(t, zero[0] == selector[0] && zero[1] == selector[1] && zero[2] == selector[2] && zero[3] == selector[3])
	if len(zero) > 0 {
		delete(zero, ta)
	}
	cf_track_clean(t, &track)
}
