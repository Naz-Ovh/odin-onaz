#+build js
package main

import "base:runtime"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

foreign import m3_test_lib "evm_m3_test"
foreign m3_test_lib {
	m3_config_url :: proc "contextless" (ptr: rawptr, cap: i32) -> i32 ---
	m3_case_done :: proc "contextless" (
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

Test_State :: struct {
	allocator:        runtime.Allocator,
	fetch:            browser.Fetch_Adapter,
	provider:         browser.Provider_Adapter,
	has_fetch:        bool,
	has_provider:     bool,
	active_query:     client.Async_Multicall3_Query,
	has_query:        bool,
	pending_id:       u64,
	current_case:     i32,
	decode_owned:     bool,
	owned:            client.Async_Multicall3_Owned_Result,
	has_owned:        bool,
	borrowed:         client.Async_Multicall3_Borrowed_Result,
	has_borrowed:     bool,
	bytes_scratch:    [8192]u8,
	views_scratch:    [8]client.Multicall3_Result_View,
}

test_state: Test_State

test_contract: types.Address
test_data_one: [4]u8 = {0xde, 0xad, 0xbe, 0xef}
test_data_two: [36]u8
test_main_calls: [3]client.Multicall3_Call
test_deny_calls: [1]client.Multicall3_Call
test_two_calls: [2]client.Multicall3_Call

test_fill_addr :: proc(addr: ^types.Address, value: u8) {
	for i in 0 ..< len(addr) {
		addr[i] = value
	}
}

test_build_fixtures :: proc() {
	test_fill_addr(&test_contract, 0x99)
	for i in 0 ..< len(test_data_two) {
		test_data_two[i] = 0x33
	}
	test_data_two[0] = 0x70
	test_data_two[1] = 0xa0
	test_data_two[2] = 0x82
	test_data_two[3] = 0x31
	target: types.Address
	test_fill_addr(&target, 0x11)
	test_main_calls[0] = client.Multicall3_Call{
		target = target,
		allow_failure = true,
		call_data = test_data_one[:],
	}
	test_fill_addr(&target, 0x22)
	test_main_calls[1] = client.Multicall3_Call{
		target = target,
		allow_failure = true,
		call_data = test_data_two[:],
	}
	test_fill_addr(&target, 0x33)
	test_main_calls[2] = client.Multicall3_Call{
		target = target,
		allow_failure = false,
		call_data = nil,
	}
	test_fill_addr(&target, 0x44)
	test_deny_calls[0] = client.Multicall3_Call{
		target = target,
		allow_failure = false,
		call_data = test_data_one[:],
	}
	test_fill_addr(&target, 0x55)
	test_two_calls[0] = client.Multicall3_Call{
		target = target,
		allow_failure = true,
		call_data = test_data_one[:],
	}
	test_fill_addr(&target, 0x66)
	test_two_calls[1] = client.Multicall3_Call{
		target = target,
		allow_failure = false,
		call_data = nil,
	}
}

test_make_query :: proc(calls: []client.Multicall3_Call) -> client.Async_Multicall3_Query {
	return client.Async_Multicall3_Query{
		contract = test_contract,
		calls    = calls,
		block    = rpc.Block_Tag(u64(42)),
	}
}

test_clear_results :: proc() {
	if test_state.has_owned {
		client.async_multicall3_result_destroy(&test_state.owned, test_state.allocator)
	}
	test_state.owned = {}
	test_state.has_owned = false
	test_state.borrowed = {}
	test_state.has_borrowed = false
}

test_client_error_code :: proc(err: client.Error) -> i32 {
	code := i32(client.error_code(err))
	return code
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
		m3_case_done(state.current_case, STATUS_EVENT_ERR, -32000, 0)
		return
	}
	state.pending_id = 0
	if event.err != nil {
		code := test_rpc_error_code(event.err)
		m3_case_done(state.current_case, STATUS_EVENT_ERR, code, 0)
		return
	}
	if state.decode_owned {
		res, err := client.async_multicall3_decode_owned(
			&state.active_query, event.result, state.allocator,
		)
		if err != nil {
			code := test_client_error_code(err)
			client.error_destroy(&err, state.allocator)
			m3_case_done(state.current_case, STATUS_DECODE_ERR, code, 0)
			return
		}
		test_clear_results()
		state.owned = res
		state.has_owned = true
		m3_case_done(state.current_case, STATUS_OK, 0, i32(len(res.results)))
		return
	}
	res, err := client.async_multicall3_decode_borrowed(
		&state.active_query,
		event.result,
		state.bytes_scratch[:],
		state.views_scratch[:],
		state.allocator,
	)
	if err != nil {
		code := test_client_error_code(err)
		client.error_destroy(&err, state.allocator)
		m3_case_done(state.current_case, STATUS_DECODE_ERR, code, 0)
		return
	}
	test_clear_results()
	state.borrowed = res
	state.has_borrowed = true
	m3_case_done(state.current_case, STATUS_OK, 0, i32(len(res.results)))
}

@(export, link_name="m3_test_init")
m3_test_init :: proc() -> i32 {
	test_state.allocator = context.allocator
	test_build_fixtures()
	url_buf: [256]u8
	url_len := m3_config_url(rawptr(&url_buf[0]), i32(len(url_buf)))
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

@(export, link_name="m3_test_start")
m3_test_start :: proc(case_id: i32) -> i32 {
	if test_state.pending_id != 0 || !test_state.has_fetch || !test_state.has_provider {
		return -2
	}
	test_clear_results()
	test_state.current_case = case_id
	use_fetch := false
	owned := false
	switch case_id {
	case 1:
		test_state.active_query = test_make_query(test_main_calls[:])
		use_fetch = true
		owned = true
	case 2:
		test_state.active_query = test_make_query(test_main_calls[:])
		use_fetch = false
		owned = false
	case 3:
		test_state.active_query = test_make_query(test_deny_calls[:])
		use_fetch = true
		owned = true
	case 4:
		test_state.active_query = test_make_query(test_two_calls[:])
		use_fetch = false
		owned = false
	case:
		return -3
	}
	test_state.decode_owned = owned
	test_state.has_query = true
	req, rerr := client.async_multicall3_request(&test_state.active_query, test_state.allocator)
	if rerr != nil {
		code := test_client_error_code(rerr)
		client.error_destroy(&rerr, test_state.allocator)
		m3_case_done(case_id, STATUS_REQUEST_ERR, code, 0)
		return code
	}
	defer client.async_multicall3_request_destroy(&req)
	if use_fetch {
		id, berr := browser.fetch_adapter_begin_builder(
			&test_state.fetch, req.method, req.user, req.build,
		)
		if berr != nil {
			code := test_rpc_error_code(berr)
			m3_case_done(case_id, STATUS_BEGIN_ERR, code, 0)
			return code
		}
		test_state.pending_id = id
		return 0
	}
	id, berr := browser.provider_adapter_begin_builder(
		&test_state.provider, req.method, req.user, req.build,
	)
	if berr != nil {
		code := test_rpc_error_code(berr)
		m3_case_done(case_id, STATUS_BEGIN_ERR, code, 0)
		return code
	}
	test_state.pending_id = id
	return 0
}

test_current_results :: proc() -> []client.Multicall3_Result_View {
	if test_state.has_owned {
		return test_state.owned.results
	}
	if test_state.has_borrowed {
		return test_state.borrowed.results
	}
	return nil
}

@(export, link_name="m3_test_result_count")
m3_test_result_count :: proc() -> i32 {
	return i32(len(test_current_results()))
}

@(export, link_name="m3_test_result_success")
m3_test_result_success :: proc(index: i32) -> i32 {
	results := test_current_results()
	if index < 0 || int(index) >= len(results) {
		return -1
	}
	return 1 if results[int(index)].success else 0
}

@(export, link_name="m3_test_result_data_ptr")
m3_test_result_data_ptr :: proc(index: i32) -> u32 {
	results := test_current_results()
	if index < 0 || int(index) >= len(results) {
		return 0
	}
	data := results[int(index)].return_data
	if len(data) == 0 {
		return 0
	}
	return u32(uintptr(raw_data(data)))
}

@(export, link_name="m3_test_result_data_len")
m3_test_result_data_len :: proc(index: i32) -> i32 {
	results := test_current_results()
	if index < 0 || int(index) >= len(results) {
		return -1
	}
	return i32(len(results[int(index)].return_data))
}

@(export, link_name="m3_test_destroy")
m3_test_destroy :: proc() -> i32 {
	test_clear_results()
	if test_state.has_fetch {
		browser.fetch_adapter_destroy(&test_state.fetch)
		test_state.has_fetch = false
	}
	if test_state.has_provider {
		browser.provider_adapter_destroy(&test_state.provider)
		test_state.has_provider = false
	}
	test_state.has_query = false
	test_state.pending_id = 0
	return 0
}

main :: proc() {
}
