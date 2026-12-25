#+build js
package main

import "base:runtime"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import ens "onaz:chain/evm/ens"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

foreign import ens_test_lib "evm_ens_test"
foreign ens_test_lib {
	ens_config_url :: proc "contextless" (ptr: rawptr, cap: i32) -> i32 ---
	ens_case_done :: proc "contextless" (
		case_id: i32,
		status: i32,
		error_code: i32,
	) ---
}

@(private)
STATUS_OK :: i32(0)
@(private)
STATUS_REQUEST_ERR :: i32(10)
@(private)
STATUS_BEGIN_ERR :: i32(11)
@(private)
STATUS_EVENT_ERR :: i32(12)
@(private)
STATUS_DECODE_ERR :: i32(13)
@(private)
STATUS_EXPECTED_ERR :: i32(14)

@(private)
CASE_RESOLVE :: i32(1)
@(private)
CASE_TEXT :: i32(2)
@(private)
CASE_LOOKUP :: i32(3)
@(private)
CASE_MISMATCH :: i32(4)
@(private)
CASE_MALFORMED :: i32(5)
@(private)
CASE_REVERT :: i32(6)

@(private)
RESOLVER_HEX :: "0x8888888888888888888888888888888888888888"
@(private)
VITALIK_HEX :: "0xd8da6bf26964af9d7eed9e03e53415d37aa96045"

@(private)
Test_State :: struct {
	allocator:    runtime.Allocator,
	fetch:        browser.Fetch_Adapter,
	has_fetch:    bool,
	current_case: i32,
	pending_id:   u64,
	resolver:     types.Address,
	addr:         types.Address,
	block:        rpc.Block_Tag,
	q_addr:       ens.Async_Resolve_Address_Query,
	q_text:       ens.Async_Get_Text_Query,
	q_lookup:     ens.Async_Lookup_Address_Query,
	lookup:       ens.Async_Lookup_Address_State,
	result_kind:  i32,
	result_addr:  types.Address,
	result_text:  string,
	has_text:     bool,
}

@(private)
test_state: Test_State

@(private, require_results)
test_addr :: proc(hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	if err != types.Error.None {
		return {}
	}
	return addr
}

@(private)
test_client_error_code :: proc(err: client.Error) -> i32 {
	return i32(client.error_code(err))
}

@(private)
test_rpc_error_code :: proc(err: rpc.Error) -> i32 {
	cloned := client.async_read_error_clone(err, test_state.allocator)
	code := test_client_error_code(cloned)
	client.error_destroy(&cloned, test_state.allocator)
	return code
}

@(private)
test_clear_result :: proc() {
	if test_state.has_text {
		if len(test_state.result_text) > 0 {
			delete(test_state.result_text, test_state.allocator)
		}
		test_state.result_text = ""
		test_state.has_text = false
	}
	ens.async_lookup_address_abort(&test_state.lookup)
	test_state.result_kind = 0
	test_state.result_addr = {}
	test_state.pending_id = 0
}

@(private)
test_finish :: proc(status: i32, error_code: i32) {
	ens_case_done(test_state.current_case, status, error_code)
}

@(private)
test_start_request :: proc(req: ^ens.Async_Request) -> i32 {
	id, berr := browser.fetch_adapter_begin_builder(
		&test_state.fetch, req.method, req.user, req.build,
	)
	ens.async_request_destroy(req)
	if berr != nil {
		code := test_rpc_error_code(berr)
		test_finish(STATUS_BEGIN_ERR, code)
		return STATUS_BEGIN_ERR
	}
	test_state.pending_id = id
	return 0
}

@(private)
test_start_lookup_next :: proc(req: ^ens.Async_Request) -> bool {
	id, berr := browser.fetch_adapter_begin_builder(
		&test_state.fetch, req.method, req.user, req.build,
	)
	ens.async_request_destroy(req)
	if berr != nil {
		ens.async_lookup_address_abort(&test_state.lookup)
		test_finish(STATUS_BEGIN_ERR, test_rpc_error_code(berr))
		return false
	}
	if serr := ens.async_lookup_address_on_sent(&test_state.lookup, id); serr != .None {
		_ = browser.fetch_adapter_cancel(&test_state.fetch, id)
		ens.async_lookup_address_abort(&test_state.lookup)
		test_finish(STATUS_BEGIN_ERR, i32(serr))
		return false
	}
	test_state.pending_id = id
	return true
}

@(private)
test_adapter_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	state := (^Test_State)(user)
	if state.pending_id == 0 || event.id != state.pending_id {
		test_finish(STATUS_EVENT_ERR, -32000)
		return
	}
	state.pending_id = 0
	if event.err != nil {
		ens.async_lookup_address_abort(&state.lookup)
		test_finish(STATUS_EVENT_ERR, test_rpc_error_code(event.err))
		return
	}
	switch state.current_case {
	case CASE_RESOLVE:
		addr, err := ens.async_resolve_address_result(event.result, state.allocator)
		if err != .None {
			test_finish(STATUS_DECODE_ERR, i32(err))
			return
		}
		state.result_kind = 1
		state.result_addr = addr
		test_finish(STATUS_OK, 0)
	case CASE_TEXT:
		text, err := ens.async_get_text_result(event.result, state.allocator)
		if err != .None {
			test_finish(STATUS_DECODE_ERR, i32(err))
			return
		}
		state.result_kind = 2
		state.result_text = text
		state.has_text = true
		test_finish(STATUS_OK, 0)
	case CASE_LOOKUP, CASE_MISMATCH:
		update, err := ens.async_lookup_address_step(&state.lookup, event.id, event.result)
		if err != .None {
			ens.async_lookup_address_abort(&state.lookup)
			if state.current_case == CASE_MISMATCH && err == .Forward_Mismatch {
				test_finish(STATUS_EXPECTED_ERR, i32(err))
			} else {
				test_finish(STATUS_DECODE_ERR, i32(err))
			}
			return
		}
		if update.done {
			state.result_kind = 2
			state.result_text = update.name
			state.has_text = true
			ens.async_lookup_address_abort(&state.lookup)
			test_finish(STATUS_OK, 0)
			return
		}
		_ = test_start_lookup_next(&update.request)
	case CASE_MALFORMED:
		_, err := ens.async_resolve_address_result(event.result, state.allocator)
		if err == .Invalid_Response {
			test_finish(STATUS_EXPECTED_ERR, i32(err))
		} else {
			test_finish(STATUS_DECODE_ERR, i32(err))
		}
	case CASE_REVERT:
		test_finish(STATUS_DECODE_ERR, 0)
	case:
		test_finish(STATUS_EVENT_ERR, -32000)
	}
}

@(export, link_name="ens_test_init")
ens_test_init :: proc() -> i32 {
	test_state = Test_State{}
	test_state.allocator = context.allocator
	test_state.resolver = test_addr(RESOLVER_HEX)
	test_state.addr = test_addr(VITALIK_HEX)
	test_state.block = rpc.Block_Tag(u64(42))
	url_buf: [256]u8
	url_len := ens_config_url(rawptr(&url_buf[0]), i32(len(url_buf)))
	if url_len <= 0 || int(url_len) > len(url_buf) {
		return -1
	}
	url := string(url_buf[:int(url_len)])
	options := browser.Adapter_Options{
		user     = &test_state,
		on_event = test_adapter_event,
	}
	fetch, ferr := browser.fetch_adapter_init(url, options, test_state.allocator)
	if ferr != nil {
		return test_rpc_error_code(ferr)
	}
	test_state.fetch = fetch
	test_state.has_fetch = true
	return 0
}

@(export, link_name="ens_test_start")
ens_test_start :: proc(case_id: i32) -> i32 {
	if !test_state.has_fetch || test_state.pending_id != 0 {
		return -2
	}
	test_clear_result()
	test_state.current_case = case_id
	switch case_id {
	case CASE_RESOLVE, CASE_MALFORMED, CASE_REVERT:
		test_state.q_addr = ens.Async_Resolve_Address_Query{
			name               = "vitalik.eth",
			universal_resolver = test_state.resolver,
			block              = test_state.block,
		}
		req, rerr := ens.async_resolve_address_request(
			&test_state.q_addr, test_state.allocator,
		)
		if rerr != .None {
			test_finish(STATUS_REQUEST_ERR, i32(rerr))
			return STATUS_REQUEST_ERR
		}
		return test_start_request(&req)
	case CASE_TEXT:
		test_state.q_text = ens.Async_Get_Text_Query{
			name               = "vitalik.eth",
			key                = "com.twitter",
			universal_resolver = test_state.resolver,
			block              = test_state.block,
		}
		req, rerr := ens.async_get_text_request(&test_state.q_text, test_state.allocator)
		if rerr != .None {
			test_finish(STATUS_REQUEST_ERR, i32(rerr))
			return STATUS_REQUEST_ERR
		}
		return test_start_request(&req)
	case CASE_LOOKUP, CASE_MISMATCH:
		test_state.q_lookup = ens.Async_Lookup_Address_Query{
			addr               = test_state.addr,
			universal_resolver = test_state.resolver,
			block              = test_state.block,
		}
		req, rerr := ens.async_lookup_address_start(
			&test_state.lookup, &test_state.q_lookup, test_state.allocator,
		)
		if rerr != .None {
			test_finish(STATUS_REQUEST_ERR, i32(rerr))
			return STATUS_REQUEST_ERR
		}
		id, berr := browser.fetch_adapter_begin_builder(
			&test_state.fetch, req.method, req.user, req.build,
		)
		ens.async_request_destroy(&req)
		if berr != nil {
			ens.async_lookup_address_abort(&test_state.lookup)
			test_finish(STATUS_BEGIN_ERR, test_rpc_error_code(berr))
			return STATUS_BEGIN_ERR
		}
		if serr := ens.async_lookup_address_on_sent(&test_state.lookup, id); serr != .None {
			_ = browser.fetch_adapter_cancel(&test_state.fetch, id)
			ens.async_lookup_address_abort(&test_state.lookup)
			test_finish(STATUS_BEGIN_ERR, i32(serr))
			return STATUS_BEGIN_ERR
		}
		test_state.pending_id = id
		return 0
	case:
		return -3
	}
}

@(export, link_name="ens_test_result_kind")
ens_test_result_kind :: proc() -> i32 {
	return test_state.result_kind
}

@(export, link_name="ens_test_result_addr_ptr")
ens_test_result_addr_ptr :: proc() -> u32 {
	return u32(uintptr(rawptr(&test_state.result_addr)))
}

@(export, link_name="ens_test_result_text_ptr")
ens_test_result_text_ptr :: proc() -> u32 {
	if !test_state.has_text || len(test_state.result_text) == 0 {
		return 0
	}
	return u32(uintptr(raw_data(test_state.result_text)))
}

@(export, link_name="ens_test_result_text_len")
ens_test_result_text_len :: proc() -> i32 {
	if !test_state.has_text {
		return 0
	}
	return i32(len(test_state.result_text))
}

@(export, link_name="ens_test_destroy")
ens_test_destroy :: proc() -> i32 {
	test_clear_result()
	if test_state.has_fetch {
		browser.fetch_adapter_destroy(&test_state.fetch)
		test_state.has_fetch = false
	}
	test_state.current_case = 0
	return 0
}

main :: proc() {
}
