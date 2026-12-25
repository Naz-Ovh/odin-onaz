#+build js
package main

import "base:runtime"
import "core:mem"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

foreign import bundler_test_lib "evm_bundler_test"
foreign bundler_test_lib {
	bt_config_url :: proc "contextless" (ptr: rawptr, cap: i32) -> i32 ---
	bt_event :: proc "contextless" (
		kind: i32,
		tag: i32,
		status: i32,
		a: i32,
		b: i32,
	) ---
}

ADAPTER_COUNT :: 6
SEL_FETCH :: i32(0)
SEL_PROVIDER :: i32(1)
SEL_TRACKER_FETCH :: i32(2)
SEL_TRACKER_PROVIDER :: i32(3)
SEL_SMALL_FETCH :: i32(4)
SEL_POLICY_FETCH :: i32(5)

EVENT_DISCOVERY :: i32(1)
EVENT_ESTIMATE :: i32(2)
EVENT_SEND :: i32(3)
EVENT_TRACKER :: i32(4)
EVENT_POLICY :: i32(5)

Test_State :: struct {
	track_backing:     runtime.Allocator,
	track:             mem.Tracking_Allocator,
	alloc:             runtime.Allocator,
	adapter_ctx:       [ADAPTER_COUNT]Adapter_Context,
	fetch:             browser.Fetch_Adapter,
	provider:          browser.Provider_Adapter,
	tracker_fetch:     browser.Fetch_Adapter,
	tracker_provider:  browser.Provider_Adapter,
	small_fetch:       browser.Fetch_Adapter,
	policy_fetch:      browser.Fetch_Adapter,
	has_fetch:         bool,
	has_provider:      bool,
	has_tracker_fetch: bool,
	has_tracker_prov:  bool,
	has_small_fetch:   bool,
	has_policy_fetch:  bool,
	pending:           [16]Pending_Entry,
	stray_events:      i32,

	v07_call_data:   [4]u8,
	v08_pm_data:     [2]u8,
	sig:             [5]u8,
	w7702_init_code: [23]u8,
	w7702_call_data: [4]u8,
	auth_7702:       client.Bundler_7702_Authorization,
	target_v07:      client.Bundler_Entry_Point,
	target_v08:      client.Bundler_Entry_Point,
	target_7702:     client.Bundler_Entry_Point,
	op_v07:          client.User_Operation,
	op_v08:          client.User_Operation,
	op_7702:         client.User_Operation,
	q_discovery:     client.Async_Bundler_Discovery_Query,
	q_est_v07:       client.Bundler_Estimate_Query,
	q_est_v08:       client.Bundler_Estimate_Query,
	q_est_7702:      client.Bundler_Estimate_Query,
	q_send_v07:      client.Bundler_Send_Query,
	q_send_v08:      client.Bundler_Send_Query,
	q_send_7702:     client.Bundler_Send_Query,

	discovery:       client.Bundler_Discovery_Result,
	discovery_has:   bool,
	estimate_result: client.Bundler_Estimate_Result,
	estimate_has:    bool,
	send_result:     client.Bundler_Send_Result,
	send_has:        bool,

	error_source:   u8,
	bundler_error:  client.Bundler_Error,
	client_error:   client.Error,
	last_error:     Error_Record,

	tracker:                client.Bundler_Tracker,
	tracker_sel:            i32,
	tracker_tag:            i32,
	tracker_clock:          u64,
	tracker_action:         client.Bundler_Tracker_Action,
	tracker_local_fetch:    rpc.Async_Session,
	tracker_local_provider: rpc.Async_Session,
	tracker_ready:          bool,

	policy:             browser.Fetch_Policy,
	policy_ready:       bool,
	policy_clock:       u64,
	policy_endpoints:   [1]browser.Fetch_Policy_Endpoint,
	policy_meta:        [1]rpc.Async_Policy_Endpoint,
	policy_slots:       [4]rpc.Async_Policy_Slot,
	policy_bindings:    [4]browser.Fetch_Policy_Binding,
	policy_params:      [2048]u8,
	policy_event_count: i32,
	policy_last_reason: i32,
	policy_last_log:    u64,
	policy_last_attempt: u64,
	policy_last_retry:  u32,
}

test_state: Test_State
shutdown_leaks: i32
shutdown_bad_frees: i32

bt_adapter_options :: proc(sel: i32, max_response_bytes: u64 = 0) -> browser.Adapter_Options {
	return browser.Adapter_Options{
		capacity           = 8,
		max_response_bytes = max_response_bytes,
		user               = &test_state.adapter_ctx[sel],
		on_event           = bt_adapter_event,
	}
}

@(private, require_results)
bt_init_adapters :: proc(s: ^Test_State, url: string) -> i32 {
	for i in 0 ..< len(s.adapter_ctx) {
		s.adapter_ctx[i] = Adapter_Context{sel = i32(i)}
	}
	fetch, ferr := browser.fetch_adapter_init(
		url, bt_adapter_options(SEL_FETCH), s.alloc,
	)
	if ferr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(ferr))
		return -2
	}
	s.fetch = fetch
	s.has_fetch = true

	provider, perr := browser.provider_adapter_init(
		bt_adapter_options(SEL_PROVIDER), s.alloc,
	)
	if perr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(perr))
		return -3
	}
	s.provider = provider
	s.has_provider = true

	tracker_fetch, tferr := browser.fetch_adapter_init(
		url, bt_adapter_options(SEL_TRACKER_FETCH), s.alloc,
	)
	if tferr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(tferr))
		return -4
	}
	s.tracker_fetch = tracker_fetch
	s.has_tracker_fetch = true

	tracker_provider, tperr := browser.provider_adapter_init(
		bt_adapter_options(SEL_TRACKER_PROVIDER), s.alloc,
	)
	if tperr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(tperr))
		return -5
	}
	s.tracker_provider = tracker_provider
	s.has_tracker_prov = true

	small_fetch, sferr := browser.fetch_adapter_init(
		url, bt_adapter_options(SEL_SMALL_FETCH, 128), s.alloc,
	)
	if sferr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(sferr))
		return -6
	}
	s.small_fetch = small_fetch
	s.has_small_fetch = true

	policy_fetch, pferr := browser.fetch_adapter_init(
		url, bt_adapter_options(SEL_POLICY_FETCH), s.alloc,
	)
	if pferr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(pferr))
		return -7
	}
	s.policy_fetch = policy_fetch
	s.has_policy_fetch = true
	return 0
}

@(export, link_name="bt_init")
bt_init :: proc() -> i32 {
	test_state = {}
	shutdown_leaks = 0
	shutdown_bad_frees = 0
	s := &test_state
	s.track_backing = context.allocator
	mem.tracking_allocator_init(&s.track, s.track_backing)
	s.alloc = mem.tracking_allocator(&s.track)
	bt_init_data(s)

	url_buf: [512]u8
	url_len := bt_config_url(rawptr(&url_buf[0]), i32(len(url_buf)))
	if url_len <= 0 || int(url_len) > len(url_buf) {
		return -1
	}
	url := string(url_buf[:int(url_len)])
	if rc := bt_init_adapters(s, url); rc != 0 {
		return rc
	}

	local_fetch, lf_err := rpc.async_session_init(4, s.alloc)
	if lf_err != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(lf_err))
		return -8
	}
	s.tracker_local_fetch = local_fetch
	local_provider, lp_err := rpc.async_session_init(4, s.alloc)
	if lp_err != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(lp_err))
		return -9
	}
	s.tracker_local_provider = local_provider
	s.tracker_ready = true
	if rc := bt_policy_setup(s); rc != 0 {
		return rc
	}
	return 0
}

@(export, link_name="bt_shutdown")
bt_shutdown :: proc() -> i32 {
	s := &test_state
	if s.track_backing.procedure == nil {
		return 0
	}
	bt_clear_error(s)
	if s.discovery_has {
		client.bundler_discovery_result_destroy(&s.discovery, s.alloc)
		s.discovery_has = false
	}
	bt_tracker_cleanup(s)
	if s.policy_ready {
		browser.fetch_policy_destroy(&s.policy)
		s.policy_ready = false
	}
	if s.has_fetch {
		browser.fetch_adapter_destroy(&s.fetch)
		s.has_fetch = false
	}
	if s.has_provider {
		browser.provider_adapter_destroy(&s.provider)
		s.has_provider = false
	}
	if s.has_tracker_fetch {
		browser.fetch_adapter_destroy(&s.tracker_fetch)
		s.has_tracker_fetch = false
	}
	if s.has_tracker_prov {
		browser.provider_adapter_destroy(&s.tracker_provider)
		s.has_tracker_prov = false
	}
	if s.has_small_fetch {
		browser.fetch_adapter_destroy(&s.small_fetch)
		s.has_small_fetch = false
	}
	if s.has_policy_fetch {
		browser.fetch_adapter_destroy(&s.policy_fetch)
		s.has_policy_fetch = false
	}
	rpc.async_session_destroy(&s.tracker_local_fetch)
	rpc.async_session_destroy(&s.tracker_local_provider)

	leaks := len(s.track.allocation_map)
	bad := len(s.track.bad_free_array)
	shutdown_leaks = i32(leaks)
	shutdown_bad_frees = i32(bad)
	mem.tracking_allocator_destroy(&s.track)
	test_state = {}
	return i32(leaks + bad)
}

@(export, link_name="bt_leaks")
bt_leaks :: proc() -> i32 {
	return shutdown_leaks
}

@(export, link_name="bt_bad_frees")
bt_bad_frees :: proc() -> i32 {
	return shutdown_bad_frees
}

@(export, link_name="bt_discovery_count")
bt_discovery_count :: proc() -> i32 {
	if !test_state.discovery_has {
		return 0
	}
	return i32(len(test_state.discovery.entry_points))
}

@(export, link_name="bt_discovery_addresses_ptr")
bt_discovery_addresses_ptr :: proc() -> u32 {
	if !test_state.discovery_has || len(test_state.discovery.entry_points) == 0 {
		return 0
	}
	return u32(uintptr(raw_data(test_state.discovery.entry_points)))
}

@(export, link_name="bt_estimate_has_result")
bt_estimate_has_result :: proc() -> i32 {
	return 1 if test_state.estimate_has else 0
}

@(private, require_results)
bt_u256_u64 :: proc(v: types.U256) -> u64 {
	out, err := types.u256_to_u64(v)
	if err != types.Error.None {
		return max(u64)
	}
	return out
}

@(export, link_name="bt_estimate_pre_verification_gas")
bt_estimate_pre_verification_gas :: proc() -> u64 {
	if !test_state.estimate_has {
		return 0
	}
	return bt_u256_u64(test_state.estimate_result.estimate.pre_verification_gas)
}

@(export, link_name="bt_estimate_verification_gas_limit")
bt_estimate_verification_gas_limit :: proc() -> u64 {
	if !test_state.estimate_has {
		return 0
	}
	return bt_u256_u64(test_state.estimate_result.estimate.verification_gas_limit)
}

@(export, link_name="bt_estimate_call_gas_limit")
bt_estimate_call_gas_limit :: proc() -> u64 {
	if !test_state.estimate_has {
		return 0
	}
	return bt_u256_u64(test_state.estimate_result.estimate.call_gas_limit)
}

@(export, link_name="bt_estimate_has_paymaster_gas")
bt_estimate_has_paymaster_gas :: proc() -> i32 {
	if !test_state.estimate_has {
		return 0
	}
	_, has := test_state.estimate_result.estimate.paymaster_verification_gas_limit.?
	return 1 if has else 0
}

@(export, link_name="bt_estimate_paymaster_verification_gas")
bt_estimate_paymaster_verification_gas :: proc() -> u64 {
	if !test_state.estimate_has {
		return 0
	}
	pm, has := test_state.estimate_result.estimate.paymaster_verification_gas_limit.?
	if !has {
		return 0
	}
	return bt_u256_u64(pm)
}

@(export, link_name="bt_estimate_op_call_gas_limit")
bt_estimate_op_call_gas_limit :: proc() -> u64 {
	if !test_state.estimate_has {
		return 0
	}
	return bt_u256_u64(test_state.estimate_result.operation.call_gas_limit)
}

@(export, link_name="bt_estimate_op_post_op_gas_limit")
bt_estimate_op_post_op_gas_limit :: proc() -> u64 {
	if !test_state.estimate_has {
		return 0
	}
	return bt_u256_u64(test_state.estimate_result.operation.paymaster_post_op_gas_limit)
}

@(export, link_name="bt_send_has_result")
bt_send_has_result :: proc() -> i32 {
	return 1 if test_state.send_has else 0
}

@(export, link_name="bt_send_outcome")
bt_send_outcome :: proc() -> i32 {
	if !test_state.send_has {
		return 0
	}
	return i32(test_state.send_result.outcome)
}

@(export, link_name="bt_send_user_hash_ptr")
bt_send_user_hash_ptr :: proc() -> u32 {
	if !test_state.send_has {
		return 0
	}
	return u32(uintptr(rawptr(&test_state.send_result.user_op_hash)))
}

@(export, link_name="bt_send_returned_hash_ptr")
bt_send_returned_hash_ptr :: proc() -> u32 {
	if !test_state.send_has {
		return 0
	}
	return u32(uintptr(rawptr(&test_state.send_result.returned_hash)))
}

@(export, link_name="bt_stray_events")
bt_stray_events :: proc() -> i32 {
	return test_state.stray_events
}

main :: proc() {
}
