#+build js
package main

import "base:runtime"
import "core:mem"
import browser "onaz:chain/evm/rpc/browser"
import rpc "onaz:chain/evm/rpc"

foreign import policy_test_lib "fetch_policy_test"

foreign policy_test_lib {
	report_event :: proc "contextless" (
		logical_id: u64,
		group_id: u64,
		attempt: u64,
		retry_index: u32,
		endpoint_index: i32,
		transport_id: u64,
		reason: i32,
		result_ptr: rawptr,
		result_len: i32,
		err_code: i32,
	) ---
	report_original :: proc "contextless" (index: i32, id: u64, err_code: i32) ---
	report_deadline :: proc "contextless" (deadline: u64, has_deadline: i32) ---
	report_measure :: proc "contextless" (
		allocs: i64,
		bytes: i64,
		peak: i64,
		current: i64,
		bad_frees: i32,
		live_allocations: i32,
	) ---
	report_sizes :: proc "contextless" (
		policy: i32,
		endpoint: i32,
		binding: i32,
		options: i32,
		event: i32,
		request: i32,
	) ---
	report_fail :: proc "contextless" (ptr: rawptr, len: i32) ---
	report_sink :: proc "contextless" (tag: i32) ---
}

MAX_ADAPTERS :: 4
MAX_SLOTS :: 4

METHOD_CHAIN :: i32(0)
METHOD_BALANCE :: i32(1)
METHOD_SEND_RAW :: i32(2)
METHOD_CUSTOM :: i32(3)

PARAMS_EMPTY :: i32(0)
PARAMS_BALANCE :: i32(1)
PARAMS_RAW_TX :: i32(2)
PARAMS_OBJECT :: i32(3)
PARAMS_BAD_JSON :: i32(4)

Original_State :: struct {
	index: i32,
}

Test_State :: struct {
	adapters:          [MAX_ADAPTERS]browser.Fetch_Adapter,
	endpoint_meta:     [MAX_ADAPTERS]rpc.Async_Policy_Endpoint,
	endpoints:         [MAX_ADAPTERS]browser.Fetch_Policy_Endpoint,
	original_states:   [MAX_ADAPTERS]Original_State,
	slots:             [MAX_SLOTS]rpc.Async_Policy_Slot,
	bindings:          [MAX_SLOTS]browser.Fetch_Policy_Binding,
	policy:            browser.Fetch_Policy,
	clock_now:         u64,
	adapter_count:     int,
	slot_count:        int,
	binding_count:     int,
	last_error_code:   i32,
	last_action:       rpc.Async_Policy_Action,
	event_count:       i32,
	destroy_on_event:  bool,
	destroy_on_deadline: bool,
	deadline_calls:    i32,
	use_deadline_callback: bool,
	clock_action:      i32,
	reuse_same:        i32,
	adapter_capacity:  int,
	sink_mode:         bool,
	tracking_backing:  runtime.Allocator,
	tracking:          mem.Tracking_Allocator,
	tracking_active:   bool,
}

Second_State :: struct {
	policy:         browser.Fetch_Policy,
	meta:           [MAX_ADAPTERS]rpc.Async_Policy_Endpoint,
	endpoints:      [MAX_ADAPTERS]browser.Fetch_Policy_Endpoint,
	slots:          [MAX_SLOTS]rpc.Async_Policy_Slot,
	bindings:       [MAX_SLOTS]browser.Fetch_Policy_Binding,
	copied_adapter: browser.Fetch_Adapter,
}

test_state: Test_State
second_state: Second_State

test_fail :: proc(message: string) {
	report_fail(rawptr(raw_data(message)), i32(len(message)))
}

test_error_code :: proc(err: rpc.Error) -> i32 {
	switch e in err {
	case nil:
		return 0
	case rpc.Transport_Error:
		switch e {
		case .None:
			return 0
		case .Http_Failed:
			return 1
		case .Ws_Failed:
			return 2
		case .Http_Status:
			return 3
		case .Response_Too_Large:
			return 4
		case .Custom_Failed:
			return 5
		case .Not_Configured:
			return 6
		case .Subscription_Queue_Full:
			return 7
		case .Not_Found:
			return 8
		case .Unsupported_Transport:
			return 9
		case .Mock_Response_Invalid:
			return 10
		case .Subscription_Not_Found:
			return 11
		}
	case rpc.Decode_Error:
		switch e {
		case .None:
			return 0
		case .Invalid_Json:
			return 20
		case .Wrong_Type:
			return 21
		case .Overflow:
			return 22
		case .Allocation_Failed:
			return 23
		case .Invalid_Envelope:
			return 24
		case .Missing_Result:
			return 25
		case .Missing_Error:
			return 26
		case .Invalid_Id:
			return 27
		case .Invalid_Quantity:
			return 28
		case .Invalid_Hex:
			return 29
		case .Invalid_Address:
			return 30
		case .Invalid_Hash:
			return 31
		case .Missing_Field:
			return 32
		}
	case rpc.Rpc_Error:
		return 40
	}
	return 99
}

test_error_from_code :: proc(code: i32) -> rpc.Error {
	switch code {
	case 1:
		return rpc.Transport_Error.Http_Failed
	case 2:
		return rpc.Transport_Error.Ws_Failed
	case 3:
		return rpc.Transport_Error.Http_Status
	case 4:
		return rpc.Transport_Error.Response_Too_Large
	case 5:
		return rpc.Transport_Error.Custom_Failed
	case 6:
		return rpc.Transport_Error.Not_Configured
	case 7:
		return rpc.Transport_Error.Subscription_Queue_Full
	case 8:
		return rpc.Transport_Error.Not_Found
	case 20:
		return rpc.Decode_Error.Invalid_Json
	case 21:
		return rpc.Decode_Error.Wrong_Type
	case 22:
		return rpc.Decode_Error.Overflow
	case:
		return nil
	}
}

test_method :: proc(kind: i32) -> string {
	switch kind {
	case METHOD_CHAIN:
		return "eth_chainId"
	case METHOD_BALANCE:
		return "eth_getBalance"
	case METHOD_SEND_RAW:
		return "eth_sendRawTransaction"
	case:
		return "eth_custom_unknown"
	}
}

test_params :: proc(kind: i32) -> string {
	switch kind {
	case PARAMS_EMPTY:
		return ""
	case PARAMS_BALANCE:
		return `["0x0000000000000000000000000000000000000000","latest"]`
	case PARAMS_RAW_TX:
		return `["0xdeadbeef"]`
	case PARAMS_OBJECT:
		return `{}`
	case PARAMS_BAD_JSON:
		return `[`
	case:
		return ""
	}
}

test_allocator :: proc() -> runtime.Allocator {
	if test_state.tracking_active {
		return mem.tracking_allocator(&test_state.tracking)
	}
	return context.allocator
}

test_clock :: proc(user: rawptr) -> u64 {
	s := (^Test_State)(user)
	if s.clock_action != 0 {
		action := s.clock_action
		s.clock_action = 0
		if action == 1 && s.adapter_count > 0 {
			browser.fetch_adapter_destroy(&s.adapters[0])
		} else if action == 2 && s.adapter_count > 0 {
			old_state := s.adapters[0].state
			browser.fetch_adapter_destroy(&s.adapters[0])
			opts := browser.Adapter_Options{
				capacity = s.adapter_capacity,
				user     = rawptr(&s.original_states[0]),
				on_event = test_original_event,
			}
			adapter, err := browser.fetch_adapter_init("http://fake/0", opts, test_allocator())
			if err != nil {
				test_fail("clock action adapter reinit failed")
			} else {
				s.adapters[0] = adapter
				s.reuse_same = 1 if adapter.state == old_state else 0
			}
		}
	}
	return s.clock_now
}

test_deadline_changed :: proc(user: rawptr, deadline: u64, has_deadline: bool) {
	s := (^Test_State)(user)
	s.deadline_calls += 1
	report_deadline(deadline, 1 if has_deadline else 0)
	if s.destroy_on_deadline {
		browser.fetch_policy_destroy(&s.policy)
	}
}

test_policy_event :: proc(user: rawptr, event: browser.Fetch_Policy_Event) {
	s := (^Test_State)(user)
	if s.sink_mode {
		report_sink(0)
		return
	}
	s.event_count += 1
	result_ptr: rawptr
	if len(event.result) > 0 {
		result_ptr = rawptr(raw_data(event.result))
	}
	report_event(
		event.logical_id,
		event.group_id,
		event.attempt,
		event.retry_index,
		i32(event.endpoint_index),
		event.transport_id,
		i32(event.reason),
		result_ptr,
		i32(len(event.result)),
		test_error_code(event.err),
	)
	if s.destroy_on_event {
		browser.fetch_policy_destroy(&s.policy)
	}
}

test_original_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	if test_state.sink_mode {
		report_sink(0)
		return
	}
	orig := (^Original_State)(user)
	report_original(orig.index, event.id, test_error_code(event.err))
}

test_clear_storage :: proc() {
	for &slot in test_state.slots {
		slot = {}
	}
	for &binding in test_state.bindings {
		binding = {}
	}
	for &ep in test_state.endpoints {
		ep = {}
	}
	for &meta in test_state.endpoint_meta {
		meta = {}
	}
}

@(export, link_name="fp_test_cleanup")
fp_test_cleanup :: proc() {
	browser.fetch_policy_destroy(&test_state.policy)
	browser.fetch_policy_destroy(&second_state.policy)
	second_state = {}
	for i in 0 ..< test_state.adapter_count {
		browser.fetch_adapter_destroy(&test_state.adapters[i])
	}
	test_state.adapter_count = 0
	test_state.slot_count = 0
	test_state.binding_count = 0
	test_state.destroy_on_event = false
	test_state.destroy_on_deadline = false
	test_state.clock_action = 0
	test_state.reuse_same = 0
	test_state.adapter_capacity = 0
	test_state.sink_mode = false
	test_state.event_count = 0
	test_state.last_error_code = 0
	test_state.last_action = {}
	test_clear_storage()
}

@(export, link_name="fp_test_set_clock")
fp_test_set_clock :: proc(now: u64) {
	test_state.clock_now = now
}

@(export, link_name="fp_test_set_clock_action")
fp_test_set_clock_action :: proc(action: i32) {
	test_state.clock_action = action
}

@(export, link_name="fp_test_set_sink_mode")
fp_test_set_sink_mode :: proc(mode: i32) {
	test_state.sink_mode = mode != 0
}

@(export, link_name="fp_test_set_controls")
fp_test_set_controls :: proc(destroy_on_event: i32, destroy_on_deadline: i32) {
	test_state.destroy_on_event = destroy_on_event != 0
	test_state.destroy_on_deadline = destroy_on_deadline != 0
}

@(export, link_name="fp_test_init")
fp_test_init :: proc(
	count: i32,
	primary: i32,
	chain_id: u64,
	backoff_base: u64,
	backoff_cap: u64,
	jitter: u64,
	slot_count: i32,
	binding_count: i32,
	use_deadline_callback: i32,
	capacity: i32,
) -> i32 {
	if count <= 0 || count > MAX_ADAPTERS || slot_count <= 0 || slot_count > MAX_SLOTS ||
		binding_count < slot_count || binding_count > MAX_SLOTS {
		test_fail("bad fetch_policy test storage sizes")
		return -1
	}
	test_clear_storage()
	test_state.adapter_count = 0
	test_state.event_count = 0
	for i in 0 ..< int(count) {
		test_state.original_states[i] = Original_State{index = i32(i)}
		test_state.endpoint_meta[i] = rpc.Async_Policy_Endpoint{chain_id = chain_id, verified = true}
		test_state.endpoints[i] = browser.Fetch_Policy_Endpoint{
			adapter = &test_state.adapters[i],
		}
		url := "http://fake/0"
		if i == 1 {
			url = "http://fake/1"
		} else if i == 2 {
			url = "http://fake/2"
		} else if i == 3 {
			url = "http://fake/3"
		}
		opts := browser.Adapter_Options{
			capacity = int(capacity),
			user     = rawptr(&test_state.original_states[i]),
			on_event = test_original_event,
		}
		adapter, err := browser.fetch_adapter_init(url, opts, test_allocator())
		if err != nil {
			test_fail("adapter init failed")
			return -test_error_code(err) - 1
		}
		test_state.adapters[i] = adapter
		test_state.adapter_count += 1
	}
	test_state.slot_count = int(slot_count)
	test_state.binding_count = int(binding_count)
	test_state.adapter_capacity = int(capacity)
	test_state.use_deadline_callback = use_deadline_callback != 0
	options := browser.Fetch_Policy_Options{
		policy = rpc.Async_Policy_Options{
			chain_id         = chain_id,
			endpoints        = test_state.endpoint_meta[:int(count)],
			primary_endpoint = int(primary),
			backoff_base     = backoff_base,
			backoff_cap      = backoff_cap,
			jitter           = jitter,
		},
		slots     = test_state.slots[:int(slot_count)],
		bindings  = test_state.bindings[:int(binding_count)],
		endpoints = test_state.endpoints[:int(count)],
		clock     = test_clock,
		clock_user = &test_state,
		user      = &test_state,
		on_event  = test_policy_event,
	}
	if use_deadline_callback != 0 {
		options.on_deadline = test_deadline_changed
		options.deadline_user = &test_state
	}
	return i32(browser.fetch_policy_init(&test_state.policy, options))
}

@(export, link_name="fp_test_init_direct")
fp_test_init_direct :: proc(count: i32, capacity: i32) -> i32 {
	if count <= 0 || count > MAX_ADAPTERS {
		return -1
	}
	test_clear_storage()
	test_state.adapter_count = 0
	for i in 0 ..< int(count) {
		test_state.original_states[i] = Original_State{index = i32(i)}
		url := "http://fake/0"
		if i == 1 {
			url = "http://fake/1"
		} else if i == 2 {
			url = "http://fake/2"
		} else if i == 3 {
			url = "http://fake/3"
		}
		opts := browser.Adapter_Options{
			capacity = int(capacity),
			user     = rawptr(&test_state.original_states[i]),
			on_event = test_original_event,
		}
		adapter, err := browser.fetch_adapter_init(url, opts, test_allocator())
		if err != nil {
			test_fail("direct adapter init failed")
			return -test_error_code(err) - 1
		}
		test_state.adapters[i] = adapter
		test_state.adapter_count += 1
	}
	test_state.adapter_capacity = max(int(capacity), 0)
	return 0
}

@(export, link_name="fp_test_destroy_policy")
fp_test_destroy_policy :: proc() {
	browser.fetch_policy_destroy(&test_state.policy)
}

@(export, link_name="fp_test_destroy_adapters")
fp_test_destroy_adapters :: proc() {
	for i in 0 ..< test_state.adapter_count {
		browser.fetch_adapter_destroy(&test_state.adapters[i])
	}
	test_state.adapter_count = 0
}

@(export, link_name="fp_test_submit")
fp_test_submit :: proc(
	method_kind: i32,
	params_kind: i32,
	group_id: u64,
	attempt_timeout: u64,
	operation_timeout: u64,
	max_retries: u32,
	now: u64,
) -> u64 {
	request := browser.Fetch_Policy_Request{
		method            = test_method(method_kind),
		params_json_raw   = test_params(params_kind),
		group_id          = group_id,
		attempt_timeout   = attempt_timeout,
		operation_timeout = operation_timeout,
		max_retries       = max_retries,
	}
	id, err := browser.fetch_policy_submit(&test_state.policy, request, now)
	test_state.last_error_code = test_error_code(err)
	return id
}

@(export, link_name="fp_test_last_error_code")
fp_test_last_error_code :: proc() -> i32 {
	return test_state.last_error_code
}

@(export, link_name="fp_test_advance")
fp_test_advance :: proc(now: u64) -> i32 {
	action, status := browser.fetch_policy_advance(&test_state.policy, now)
	test_state.last_action = action
	return i32(status)
}

@(export, link_name="fp_test_cancel")
fp_test_cancel :: proc(logical_id: u64) -> i32 {
	action, status := browser.fetch_policy_cancel(&test_state.policy, logical_id)
	test_state.last_action = action
	return i32(status)
}

@(export, link_name="fp_test_cancel_group")
fp_test_cancel_group :: proc(group_id: u64) -> i32 {
	action, status := browser.fetch_policy_cancel_group(&test_state.policy, group_id)
	test_state.last_action = action
	return i32(status)
}

@(export, link_name="fp_test_next_deadline")
fp_test_next_deadline :: proc() -> u64 {
	deadline, _ := browser.fetch_policy_next_deadline(&test_state.policy)
	return deadline
}

@(export, link_name="fp_test_has_deadline")
fp_test_has_deadline :: proc() -> i32 {
	_, has := browser.fetch_policy_next_deadline(&test_state.policy)
	return 1 if has else 0
}

@(export, link_name="fp_test_busy_slots")
fp_test_busy_slots :: proc() -> i32 {
	count: i32
	for i in 0 ..< test_state.slot_count {
		if test_state.slots[i].state != .Free {
			count += 1
		}
	}
	return count
}

@(export, link_name="fp_test_active_bindings")
fp_test_active_bindings :: proc() -> i32 {
	count: i32
	for i in 0 ..< len(test_state.bindings) {
		if test_state.bindings[i].logical_id != 0 {
			count += 1
		}
	}
	return count
}

@(export, link_name="fp_test_adapter_pending")
fp_test_adapter_pending :: proc(index: i32) -> i32 {
	if index < 0 || int(index) >= test_state.adapter_count {
		return -1
	}
	return i32(browser.fetch_adapter_pending(&test_state.adapters[index]))
}

@(export, link_name="fp_test_last_action_kind")
fp_test_last_action_kind :: proc() -> i32 {
	return i32(test_state.last_action.kind)
}

@(export, link_name="fp_test_last_action_reason")
fp_test_last_action_reason :: proc() -> i32 {
	return i32(test_state.last_action.reason)
}

@(export, link_name="fp_test_last_action_endpoint")
fp_test_last_action_endpoint :: proc() -> i32 {
	return i32(test_state.last_action.endpoint_index)
}

@(export, link_name="fp_test_last_action_transport")
fp_test_last_action_transport :: proc() -> u64 {
	return test_state.last_action.transport_id
}

@(export, link_name="fp_test_last_action_attempt")
fp_test_last_action_attempt :: proc() -> u64 {
	return test_state.last_action.attempt
}

@(export, link_name="fp_test_direct_begin")
fp_test_direct_begin :: proc(adapter_index: i32, method_kind: i32, params_kind: i32) -> u64 {
	if adapter_index < 0 || int(adapter_index) >= test_state.adapter_count {
		return 0
	}
	id, err := browser.fetch_adapter_begin(
		&test_state.adapters[adapter_index],
		test_method(method_kind),
		test_params(params_kind),
	)
	test_state.last_error_code = test_error_code(err)
	return id
}

@(export, link_name="fp_test_inject_adapter_event")
fp_test_inject_adapter_event :: proc(adapter_index: i32, transport_id: u64, err_code: i32) -> i32 {
	if adapter_index < 0 || int(adapter_index) >= test_state.adapter_count {
		return 0
	}
	adapter := &test_state.adapters[adapter_index]
	if adapter.state == nil {
		return 0
	}
	callback := adapter.state.core.on_event
	if callback == nil {
		return 0
	}
	callback(adapter.state.core.user, browser.Adapter_Event{
		id  = transport_id,
		err = test_error_from_code(err_code),
	})
	return 1
}

@(export, link_name="fp_test_event_count")
fp_test_event_count :: proc() -> i32 {
	return test_state.event_count
}

@(export, link_name="fp_test_deadline_calls")
fp_test_deadline_calls :: proc() -> i32 {
	return test_state.deadline_calls
}

@(export, link_name="fp_test_reset_logs")
fp_test_reset_logs :: proc() {
	test_state.event_count = 0
	test_state.deadline_calls = 0
}

@(export, link_name="fp_test_reinit_same")
fp_test_reinit_same :: proc() -> i32 {
	return test_state.reuse_same
}

@(export, link_name="fp_test_init_reuse_current")
fp_test_init_reuse_current :: proc() -> i32 {
	if test_state.adapter_count <= 0 || test_state.slot_count <= 0 {
		return -1
	}
	if test_state.binding_count < test_state.slot_count {
		return -1
	}
	options := browser.Fetch_Policy_Options{
		policy = rpc.Async_Policy_Options{
			chain_id         = 1,
			endpoints        = test_state.endpoint_meta[:test_state.adapter_count],
			primary_endpoint = 0,
			backoff_base     = 10,
			backoff_cap      = 100,
		},
		slots      = test_state.slots[:test_state.slot_count],
		bindings   = test_state.bindings[:test_state.binding_count],
		endpoints  = test_state.endpoints[:test_state.adapter_count],
		clock      = test_clock,
		clock_user = &test_state,
		user       = &test_state,
		on_event   = test_policy_event,
	}
	if test_state.use_deadline_callback {
		options.on_deadline = test_deadline_changed
		options.deadline_user = &test_state
	}
	return i32(browser.fetch_policy_init(&test_state.policy, options))
}

@(export, link_name="fp_test_try_second_policy")
fp_test_try_second_policy :: proc(use_copied: i32) -> i32 {
	if test_state.adapter_count <= 0 || test_state.adapters[0].state == nil {
		return -1
	}
	second_state = {}
	count := 1
	if use_copied != 0 {
		count = 2
		second_state.copied_adapter = browser.Fetch_Adapter{state = test_state.adapters[0].state}
	}
	for i in 0 ..< count {
		second_state.meta[i] = rpc.Async_Policy_Endpoint{chain_id = 1, verified = true}
		second_state.endpoints[i] = browser.Fetch_Policy_Endpoint{
			adapter = &test_state.adapters[0],
		}
	}
	if use_copied != 0 {
		second_state.endpoints[1].adapter = &second_state.copied_adapter
	}
	options := browser.Fetch_Policy_Options{
		policy = rpc.Async_Policy_Options{
			chain_id         = 1,
			endpoints        = second_state.meta[:count],
			primary_endpoint = 0,
			backoff_base     = 10,
			backoff_cap      = 100,
		},
		slots      = second_state.slots[:1],
		bindings   = second_state.bindings[:1],
		endpoints  = second_state.endpoints[:count],
		clock      = test_clock,
		clock_user = &test_state,
		user       = &test_state,
		on_event   = test_policy_event,
	}
	return i32(browser.fetch_policy_init(&second_state.policy, options))
}

@(export, link_name="fp_test_report_sizes")
fp_test_report_sizes :: proc() {
	report_sizes(
		i32(size_of(browser.Fetch_Policy)),
		i32(size_of(browser.Fetch_Policy_Endpoint)),
		i32(size_of(browser.Fetch_Policy_Binding)),
		i32(size_of(browser.Fetch_Policy_Options)),
		i32(size_of(browser.Fetch_Policy_Event)),
		i32(size_of(browser.Fetch_Policy_Request)),
	)
}

@(export, link_name="fp_test_measure_begin")
fp_test_measure_begin :: proc() -> i32 {
	if test_state.tracking_active {
		return 0
	}
	test_state.tracking_backing = context.allocator
	mem.tracking_allocator_init(&test_state.tracking, test_state.tracking_backing)
	mem.tracking_allocator_reset(&test_state.tracking)
	test_state.tracking_active = true
	return 1
}

@(export, link_name="fp_test_measure_end")
fp_test_measure_end :: proc() -> i32 {
	if !test_state.tracking_active {
		return 0
	}
	track := &test_state.tracking
	report_measure(
		track.total_allocation_count,
		track.total_memory_allocated,
		track.peak_memory_allocated,
		track.current_memory_allocated,
		i32(len(track.bad_free_array)),
		i32(len(track.allocation_map)),
	)
	mem.tracking_allocator_destroy(track)
	test_state.tracking = {}
	test_state.tracking_active = false
	return 1
}

main :: proc() {}
