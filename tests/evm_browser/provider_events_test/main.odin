#+build js
package main

import browser "onaz:chain/evm/rpc/browser"
import rpc "onaz:chain/evm/rpc"

foreign import events_test_lib "evm_events_test"
foreign events_test_lib {
	report_event :: proc "contextless" (
		kind: i32,
		chain_present: i32,
		chain_id: u64,
		error_code: i64,
		accounts_ptr: rawptr,
		accounts_count: i32,
		message_type_ptr: rawptr,
		message_type_len: i32,
		message_data_ptr: rawptr,
		message_data_len: i32,
		failure_present: i32,
		failure_code: i32,
	) ---
	report_note :: proc "contextless" (note: i32) ---
	report_fail :: proc "contextless" (ptr: rawptr, len: i32) ---
	trigger_nested_emit :: proc "contextless" (kind: i32) ---
}

Test_State :: struct {
	provider:                  browser.Provider_Adapter,
	session:                   browser.Provider_Event_Session,
	callback_mode:             i32,
	callback_depth:            i32,
	max_callback_depth:        i32,
	nested_failure_triggered:  bool,
	nested_emit_triggered:     bool,
}

test_state: Test_State

test_fail :: proc(label: string) {
	report_fail(rawptr(raw_data(label)), i32(len(label)))
}

test_error_code :: proc(err: rpc.Error) -> i32 {
	switch e in err {
	case nil:
		return 0
	case rpc.Transport_Error:
		switch e {
		case .Not_Configured:
			return 10
		case .Unsupported_Transport:
			return 11
		case .Custom_Failed:
			return 12
		case .None, .Not_Found, .Http_Failed, .Http_Status, .Response_Too_Large,
			.Mock_Response_Invalid, .Ws_Failed, .Subscription_Queue_Full,
			.Subscription_Not_Found:
			return 19
		}
	case rpc.Decode_Error:
		switch e {
		case .Wrong_Type:
			return 20
		case .Overflow:
			return 21
		case .Allocation_Failed:
			return 22
		case .None, .Invalid_Json, .Invalid_Envelope, .Missing_Result, .Missing_Error,
			.Invalid_Id, .Invalid_Quantity, .Invalid_Hex, .Invalid_Address,
			.Invalid_Hash, .Missing_Field:
			return 29
		}
	case rpc.Rpc_Error:
		return 30
	}
	return 40
}

test_mask :: proc(bits: i32) -> browser.Provider_Event_Mask {
	mask: browser.Provider_Event_Mask
	if bits & 1 != 0 {
		mask |= {.Connect}
	}
	if bits & 2 != 0 {
		mask |= {.Disconnect}
	}
	if bits & 4 != 0 {
		mask |= {.Accounts_Changed}
	}
	if bits & 8 != 0 {
		mask |= {.Chain_Changed}
	}
	if bits & 16 != 0 {
		mask |= {.Message}
	}
	return mask
}

test_provider_event_cb :: proc(user: rawptr, event: browser.Provider_Event) {
	_ = user
	test_state.callback_depth += 1
	if test_state.callback_depth > test_state.max_callback_depth {
		test_state.max_callback_depth = test_state.callback_depth
	}
	defer test_state.callback_depth -= 1

	chain_present := i32(0)
	chain_id: u64
	if value, ok := event.chain_id.?; ok {
		chain_present = 1
		chain_id = value
	}
	accounts_ptr: rawptr
	if len(event.accounts) > 0 {
		accounts_ptr = rawptr(raw_data(event.accounts))
	}
	message_type_ptr: rawptr
	if len(event.message_type) > 0 {
		message_type_ptr = rawptr(raw_data(event.message_type))
	}
	message_data_ptr: rawptr
	if len(event.message_data) > 0 {
		message_data_ptr = rawptr(raw_data(event.message_data))
	}
	failure_present := i32(0)
	failure_code := i32(0)
	if failure, ok := event.failure.?; ok {
		failure_present = 1
		failure_code = i32(failure)
	}
	report_event(
		i32(event.kind),
		chain_present,
		chain_id,
		event.error_code,
		accounts_ptr,
		i32(len(event.accounts)),
		message_type_ptr,
		i32(len(event.message_type)),
		message_data_ptr,
		i32(len(event.message_data)),
		failure_present,
		failure_code,
	)
	if failure_present != 0 {
		if test_state.callback_mode == 4 && !test_state.nested_failure_triggered {
			test_state.nested_failure_triggered = true
			trigger_nested_emit(0)
			report_note(4)
		}
		return
	}
	switch test_state.callback_mode {
	case 1:
		browser.provider_event_close(&test_state.session)
		report_note(1)
	case 2:
		browser.provider_adapter_destroy(&test_state.provider)
		browser.provider_event_close(&test_state.session)
		report_note(2)
	case 3:
		if !test_state.nested_emit_triggered {
			test_state.nested_emit_triggered = true
			trigger_nested_emit(0)
			report_note(3)
		}
	case 5:
		browser.provider_event_close(&test_state.session)
		test_state.callback_mode = 0
		next, err := browser.provider_event_open(
			&test_state.provider,
			browser.Provider_Event_Options{
				user            = &test_state,
				on_event        = test_provider_event_cb,
				mask            = {.Connect},
				max_event_bytes = 0,
			},
			context.allocator,
		)
		if err != nil {
			test_fail("reentrant close/open failed")
		} else {
			test_state.session = next
			report_note(5)
		}
	}
}

@(export, link_name="evm_events_test_init_provider")
test_init_provider :: proc() -> i32 {
	provider, err := browser.provider_adapter_init(browser.Adapter_Options{}, context.allocator)
	if err != nil {
		return test_error_code(err)
	}
	test_state.provider = provider
	return 0
}

@(export, link_name="evm_events_test_open")
test_open :: proc(mask_bits: i32, max_bytes: i32, callback_mode: i32) -> i32 {
	test_state.callback_mode = callback_mode
	test_state.nested_failure_triggered = false
	test_state.nested_emit_triggered = false
	session, err := browser.provider_event_open(
		&test_state.provider,
		browser.Provider_Event_Options{
			user            = &test_state,
			on_event        = test_provider_event_cb,
			mask            = test_mask(mask_bits),
			max_event_bytes = int(max_bytes),
		},
		context.allocator,
	)
	if err != nil {
		return test_error_code(err)
	}
	test_state.session = session
	return 0
}

@(export, link_name="evm_events_test_close")
test_close :: proc() -> i32 {
	browser.provider_event_close(&test_state.session)
	return 0
}

@(export, link_name="evm_events_test_close_zero")
test_close_zero :: proc() -> i32 {
	zero: browser.Provider_Event_Session
	browser.provider_event_close(&zero)
	browser.provider_event_close(nil)
	return 0
}

@(export, link_name="evm_events_test_destroy_provider")
test_destroy_provider :: proc() -> i32 {
	browser.provider_adapter_destroy(&test_state.provider)
	return 0
}

@(export, link_name="evm_events_test_open_nil_provider")
test_open_nil_provider :: proc() -> i32 {
	_, err := browser.provider_event_open(
		nil,
		browser.Provider_Event_Options{mask = {.Connect}, max_event_bytes = 0},
		context.allocator,
	)
	return test_error_code(err)
}

@(export, link_name="evm_events_test_open_invalid")
test_open_invalid :: proc(kind: i32) -> i32 {
	switch kind {
	case 0:
		_, err := browser.provider_event_open(
			&test_state.provider,
			browser.Provider_Event_Options{mask = {.Connect}, max_event_bytes = 0},
			context.allocator,
		)
		return test_error_code(err)
	case 1:
		_, err := browser.provider_event_open(
			&test_state.provider,
			browser.Provider_Event_Options{
				on_event        = test_provider_event_cb,
				mask            = {.Connect},
				max_event_bytes = -1,
			},
			context.allocator,
		)
		return test_error_code(err)
	}
	test_fail("unsupported invalid options kind")
	return 99
}

@(export, link_name="evm_events_test_max_depth")
test_max_depth :: proc() -> i32 {
	return test_state.max_callback_depth
}

main :: proc() {}
