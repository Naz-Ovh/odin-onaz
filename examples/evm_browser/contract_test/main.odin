#+build js
package main

import "base:runtime"
import abi "onaz:chain/evm/abi"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

foreign import ct_test_lib "evm_contract_test"
foreign ct_test_lib {
	ct_config_url :: proc "contextless" (ptr: rawptr, cap: i32) -> i32 ---
	ct_case_done :: proc "contextless" (
		case_id: i32,
		status: i32,
		error_code: i32,
		result_count: i32,
	) ---
}

STATUS_OK :: i32(0)
STATUS_REQUEST_ERR :: i32(10)
STATUS_BEGIN_ERR :: i32(11)
STATUS_EVENT_ERR :: i32(12)
STATUS_DECODE_ERR :: i32(13)
STATUS_REVERT_OK :: i32(16)

Balance_Params :: struct {
	owner: types.Address,
}

Balance_Spec :: client.Contract_Function(Balance_Params, types.U256)

BALANCE_INPUTS := [1]abi.Abi_Param{{name = "owner", type = abi.Type_Address{}}}
BALANCE_OUTPUTS := [1]abi.Abi_Param{{name = "", type = abi.Type_Uint{bits = 256}}}

balance_function :: proc() -> abi.Abi_Function {
	return abi.Abi_Function{
		name = "balanceOf",
		inputs = BALANCE_INPUTS[:],
		outputs = BALANCE_OUTPUTS[:],
	}
}

balance_encode :: proc(
	params: ^Balance_Params,
	selector: [4]u8,
	allocator: runtime.Allocator,
) -> ([]u8, client.Error) {
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	values := [1]abi.Abi_Value{abi.Val_Address{value = params.owner}}
	return client.contract_function_encode_call(selector, param_types[:], values[:], allocator)
}

balance_decode :: proc(
	raw: []u8,
	allocator: runtime.Allocator,
) -> (types.U256, client.Error) {
	return_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	values, err := abi.decode_params(return_types[:], raw, allocator)
	if err != .None {
		return {}, client.Error(err)
	}
	defer abi.values_destroy(values, allocator)
	if len(values) != 1 {
		return {}, client.Error(abi.Error.Type_Mismatch)
	}
	value, ok := values[0].(abi.Val_Uint)
	if !ok {
		return {}, client.Error(abi.Error.Type_Mismatch)
	}
	return value.value, nil
}

Test_State :: struct {
	allocator:    runtime.Allocator,
	fetch:        browser.Fetch_Adapter,
	provider:     browser.Provider_Adapter,
	has_fetch:    bool,
	has_provider: bool,
	spec:         Balance_Spec,
	has_spec:     bool,
	query:        client.Async_Call_Query,
	has_query:    bool,
	pending_id:   u64,
	current_case: i32,
	has_value:    bool,
	value:        types.U256,
}

test_state: Test_State
test_owner: types.Address
test_targets: [3]types.Address

test_fill_addr :: proc(addr: ^types.Address, value: u8) {
	for i in 0 ..< len(addr) {
		addr[i] = value
	}
}

test_build_fixtures :: proc() {
	test_fill_addr(&test_owner, 0x33)
	test_fill_addr(&test_targets[0], 0x00)
	test_targets[0][19] = 0xe2
	test_fill_addr(&test_targets[1], 0x00)
	test_targets[1][19] = 0xe3
	test_fill_addr(&test_targets[2], 0x00)
	test_targets[2][19] = 0xe4
}

test_client_error_code :: proc(err: client.Error) -> i32 {
	return i32(client.error_code(err))
}

test_rpc_error_code :: proc(err: rpc.Error) -> i32 {
	cloned := client.async_read_error_clone(err, test_state.allocator)
	code := test_client_error_code(cloned)
	client.error_destroy(&cloned, test_state.allocator)
	return code
}

test_adapter_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	state := (^Test_State)(user)
	if state.pending_id == 0 || event.id != state.pending_id {
		ct_case_done(state.current_case, STATUS_EVENT_ERR, -32000, 0)
		return
	}
	state.pending_id = 0
	if event.err != nil {
		cloned := client.async_read_error_clone(event.err, state.allocator)
		status := STATUS_EVENT_ERR
		if revert, ok := cloned.(client.Revert); ok && revert.reason == "fixture revert" {
			status = STATUS_REVERT_OK
		}
		code := test_client_error_code(cloned)
		client.error_destroy(&cloned, state.allocator)
		ct_case_done(state.current_case, status, code, 0)
		return
	}
	value, err := client.contract_function_decode(state.spec, event.result, state.allocator)
	if err != nil {
		code := test_client_error_code(err)
		client.error_destroy(&err, state.allocator)
		state.has_value = false
		ct_case_done(state.current_case, STATUS_DECODE_ERR, code, 0)
		return
	}
	state.value = value
	state.has_value = true
	ct_case_done(state.current_case, STATUS_OK, 0, 1)
}

@(export, link_name="ct_test_init")
ct_test_init :: proc() -> i32 {
	test_state.allocator = context.allocator
	test_build_fixtures()
	spec, serr := client.contract_function_make(
		Balance_Params,
		types.U256,
		balance_function(),
		balance_encode,
		balance_decode,
		test_state.allocator,
	)
	if serr != nil {
		code := test_client_error_code(serr)
		client.error_destroy(&serr, test_state.allocator)
		return code
	}
	if spec.selector != abi.function_selector("balanceOf(address)") {
		return -4
	}
	test_state.spec = spec
	test_state.has_spec = true
	url_buf: [256]u8
	url_len := ct_config_url(rawptr(&url_buf[0]), i32(len(url_buf)))
	if url_len <= 0 || int(url_len) > len(url_buf) {
		return -1
	}
	url := string(url_buf[:int(url_len)])
	options := browser.Adapter_Options{
		user = &test_state,
		on_event = test_adapter_event,
	}
	fetch, ferr := browser.fetch_adapter_init(url, options, test_state.allocator)
	if ferr != nil {
		return test_rpc_error_code(ferr)
	}
	test_state.fetch = fetch
	test_state.has_fetch = true
	provider, perr := browser.provider_adapter_init(options, test_state.allocator)
	if perr != nil {
		browser.fetch_adapter_destroy(&test_state.fetch)
		test_state.has_fetch = false
		return test_rpc_error_code(perr)
	}
	test_state.provider = provider
	test_state.has_provider = true
	return 0
}

@(export, link_name="ct_test_start")
ct_test_start :: proc(case_id: i32) -> i32 {
	if test_state.pending_id != 0 || !test_state.has_spec ||
		!test_state.has_fetch || !test_state.has_provider {
		return -2
	}
	test_state.current_case = case_id
	test_state.has_value = false
	use_fetch := false
	target_index := 0
	switch case_id {
	case 1:
		use_fetch = true
		target_index = 0
	case 2:
		use_fetch = false
		target_index = 0
	case 3:
		use_fetch = true
		target_index = 1
	case 4:
		use_fetch = false
		target_index = 2
	case:
		return -3
	}
	params := Balance_Params{owner = test_owner}
	if err := client.contract_function_request(
		test_state.spec,
		test_targets[target_index],
		&params,
		rpc.Block_Tag(u64(0x10)),
		&test_state.query,
		test_state.allocator,
	); err != nil {
		code := test_client_error_code(err)
		client.error_destroy(&err, test_state.allocator)
		ct_case_done(case_id, STATUS_REQUEST_ERR, code, 0)
		return code
	}
	test_state.has_query = true
	read_req := client.async_call_request(&test_state.query)
	if use_fetch {
		id, berr := browser.fetch_adapter_begin_builder(
			&test_state.fetch, read_req.method, read_req.user, read_req.build,
		)
		client.contract_function_request_destroy(&test_state.query, test_state.allocator)
		test_state.has_query = false
		if berr != nil {
			code := test_rpc_error_code(berr)
			ct_case_done(case_id, STATUS_BEGIN_ERR, code, 0)
			return code
		}
		test_state.pending_id = id
		return 0
	}
	id, berr := browser.provider_adapter_begin_builder(
		&test_state.provider, read_req.method, read_req.user, read_req.build,
	)
	client.contract_function_request_destroy(&test_state.query, test_state.allocator)
	test_state.has_query = false
	if berr != nil {
		code := test_rpc_error_code(berr)
		ct_case_done(case_id, STATUS_BEGIN_ERR, code, 0)
		return code
	}
	test_state.pending_id = id
	return 0
}

@(export, link_name="ct_test_value_matches")
ct_test_value_matches :: proc() -> i32 {
	if !test_state.has_value {
		return -1
	}
	want := types.u256_from_u64(1_000_000_000_000_000_000)
	return 1 if types.u256_eq(test_state.value, want) else 0
}

@(export, link_name="ct_test_destroy")
ct_test_destroy :: proc() -> i32 {
	if test_state.has_query {
		client.contract_function_request_destroy(&test_state.query, test_state.allocator)
		test_state.has_query = false
	}
	if test_state.has_fetch {
		browser.fetch_adapter_destroy(&test_state.fetch)
		test_state.has_fetch = false
	}
	if test_state.has_provider {
		browser.provider_adapter_destroy(&test_state.provider)
		test_state.has_provider = false
	}
	test_state.pending_id = 0
	return 0
}

main :: proc() {
}
