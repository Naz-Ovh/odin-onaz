#+build js
package main

import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private, require_results)
bt_tracker_local_session :: proc(s: ^Test_State) -> ^rpc.Async_Session {
	switch s.tracker_sel {
	case SEL_TRACKER_FETCH:
		return &s.tracker_local_fetch
	case SEL_TRACKER_PROVIDER:
		return &s.tracker_local_provider
	}
	return nil
}

@(private)
bt_tracker_cleanup :: proc(s: ^Test_State) {
	if s.tracker.outstanding_id != 0 {
		out := s.tracker.outstanding_id
		if local := bt_tracker_local_session(s); local != nil {
			_ = rpc.async_cancel(local, out)
		}
		_ = bt_adapter_cancel_raw(s, s.tracker_sel, out)
		bt_pending_remove(s, s.tracker_sel, out)
	}
	client.tracker_destroy(&s.tracker, s.alloc)
	s.tracker_sel = 0
	s.tracker_tag = 0
	s.tracker_action = {}
}

// bt_tracker_config pins one fixture operation and resets tracker state.
@(export, link_name="bt_tracker_config")
bt_tracker_config :: proc(
	hash_sel: i32,
	sel: i32,
	tag: i32,
	interval_ms: u64,
	deadline_ms: u64,
	max_polls: u64,
	expect_sender: i32,
	expect_nonce: i32,
) -> i32 {
	s := &test_state
	if !s.tracker_ready || (sel != SEL_TRACKER_FETCH && sel != SEL_TRACKER_PROVIDER) {
		return -1
	}
	bt_clear_error(s)
	bt_tracker_cleanup(s)
	hash, entry, sender, ok := bt_tracker_identity(hash_sel)
	if !ok {
		return -2
	}
	cfg := client.Bundler_Tracker_Config{
		user_op_hash     = hash,
		entry_point      = entry,
		poll_interval_ms = interval_ms,
		deadline_ms      = deadline_ms,
		max_polls        = max_polls,
	}
	if expect_sender != 0 {
		cfg.expected_sender = sender
	}
	if expect_nonce != 0 {
		cfg.expected_nonce = types.u256_from_u64(42)
	}
	client.tracker_init(&s.tracker, cfg)
	s.tracker_sel = sel
	s.tracker_tag = tag
	s.tracker_clock = 0
	s.tracker_action = {}
	return 0
}

@(export, link_name="bt_tracker_step")
bt_tracker_step :: proc(now_ms: u64) -> i32 {
	s := &test_state
	if now_ms > s.tracker_clock {
		s.tracker_clock = now_ms
	}
	action := client.tracker_step(&s.tracker, s.tracker_clock)
	s.tracker_action = action
	return i32(action.kind)
}

// bt_tracker_poll starts one receipt poll through the selected browser adapter.
// tracker_begin_poll reserves the id on the local session; the dedicated
// tracker adapter session advances in lockstep and returns the same id.
@(export, link_name="bt_tracker_poll")
bt_tracker_poll :: proc() -> i32 {
	s := &test_state
	bt_clear_error(s)
	local := bt_tracker_local_session(s)
	if local == nil {
		return 0
	}
	id, body, berr := client.tracker_begin_poll(&s.tracker, local, s.alloc)
	if berr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(berr))
		return 0
	}
	delete(body, s.alloc)
	params, perr := rpc.get_user_operation_receipt_params_json(
		s.tracker.user_op_hash, s.alloc,
	)
	if perr != nil {
		_ = rpc.async_cancel(local, id)
		bt_record_client_error(s, bt_own_client_from_rpc(perr))
		_ = client.tracker_cancel(&s.tracker, local)
		return 0
	}
	defer delete(params, s.alloc)
	adapter_id: u64
	aerr: rpc.Error
	switch s.tracker_sel {
	case SEL_TRACKER_FETCH:
		adapter_id, aerr = browser.fetch_adapter_begin(
			&s.tracker_fetch, "eth_getUserOperationReceipt", params,
		)
	case SEL_TRACKER_PROVIDER:
		adapter_id, aerr = browser.provider_adapter_begin(
			&s.tracker_provider, "eth_getUserOperationReceipt", params,
		)
	case:
		return 0
	}
	if aerr != nil {
		_ = rpc.async_cancel(local, id)
		bt_record_client_error(s, bt_own_client_from_rpc(aerr))
		_ = client.tracker_cancel(&s.tracker, local)
		return 0
	}
	if adapter_id != id {
		_ = rpc.async_cancel(local, id)
		_ = bt_adapter_cancel_raw(s, s.tracker_sel, adapter_id)
		bt_record_client_error(s, client.Client_Error.Internal)
		return 0
	}
	if !bt_pending_add(s, s.tracker_sel, adapter_id, s.tracker_tag, .Tracker_Poll) {
		_ = rpc.async_cancel(local, id)
		_ = bt_adapter_cancel_raw(s, s.tracker_sel, adapter_id)
		return 0
	}
	return i32(id)
}

@(private)
bt_tracker_on_event :: proc(
	s: ^Test_State,
	sel: i32,
	tag: i32,
	event: browser.Adapter_Event,
) {
	action: client.Bundler_Tracker_Action
	handled: bool
	if event.err != nil {
		handled = client.tracker_fail_poll(
			&s.tracker, event.id, event.err, s.tracker_clock, s.alloc,
		)
	} else {
		action, handled = client.tracker_decode_poll(
			&s.tracker, event.id, event.result, s.tracker_clock, s.alloc,
		)
	}
	if handled {
		s.tracker_action = action
	}
	if local := bt_tracker_local_session(s); local != nil {
		_ = rpc.async_cancel(local, event.id)
	}
	status := i32(0)
	if handled {
		status = 1
	}
	bt_event(EVENT_TRACKER, tag, status, i32(action.kind), i32(s.tracker.state))
}

@(export, link_name="bt_tracker_wrong_id_probe")
bt_tracker_wrong_id_probe :: proc() -> i32 {
	s := &test_state
	if s.tracker.outstanding_id == 0 {
		return 0
	}
	_, ok := client.tracker_decode_poll(
		&s.tracker,
		s.tracker.outstanding_id + 1,
		"null",
		s.tracker_clock,
		s.alloc,
	)
	return 1 if ok else 0
}

@(export, link_name="bt_tracker_cancel")
bt_tracker_cancel :: proc() -> i32 {
	s := &test_state
	out := s.tracker.outstanding_id
	local := bt_tracker_local_session(s)
	if local == nil {
		return 0
	}
	ok := client.tracker_cancel(&s.tracker, local)
	if out != 0 {
		_ = bt_adapter_cancel_raw(s, s.tracker_sel, out)
		bt_pending_remove(s, s.tracker_sel, out)
	}
	return 1 if ok else 0
}

@(export, link_name="bt_tracker_destroy")
bt_tracker_destroy :: proc() -> i32 {
	bt_tracker_cleanup(&test_state)
	return 0
}

@(export, link_name="bt_tracker_state")
bt_tracker_state :: proc() -> i32 {
	return i32(test_state.tracker.state)
}

@(export, link_name="bt_tracker_action_kind")
bt_tracker_action_kind :: proc() -> i32 {
	return i32(test_state.tracker_action.kind)
}

@(export, link_name="bt_tracker_next_ms")
bt_tracker_next_ms :: proc() -> u64 {
	return test_state.tracker_action.next_ms
}

@(export, link_name="bt_tracker_outstanding")
bt_tracker_outstanding :: proc() -> u64 {
	return test_state.tracker.outstanding_id
}

@(export, link_name="bt_tracker_polls_started")
bt_tracker_polls_started :: proc() -> u64 {
	return test_state.tracker.polls_started
}

@(export, link_name="bt_tracker_local_pending")
bt_tracker_local_pending :: proc() -> i32 {
	s := &test_state
	if local := bt_tracker_local_session(s); local != nil {
		return i32(rpc.async_session_len(local))
	}
	return 0
}

@(export, link_name="bt_tracker_error_class")
bt_tracker_error_class :: proc() -> i32 {
	err := test_state.tracker.err
	if err == nil {
		return 0
	}
	switch _ in err {
	case rpc.Rpc_Error:
		return 1
	case rpc.Transport_Error:
		return 2
	case rpc.Decode_Error:
		return 3
	}
	return 0
}

@(export, link_name="bt_tracker_error_variant")
bt_tracker_error_variant :: proc() -> i32 {
	err := test_state.tracker.err
	if err == nil {
		return 0
	}
	switch v in err {
	case rpc.Rpc_Error:
		return 0
	case rpc.Transport_Error:
		return i32(v)
	case rpc.Decode_Error:
		return i32(v)
	}
	return 0
}

@(export, link_name="bt_tracker_error_code")
bt_tracker_error_code :: proc() -> i64 {
	err := test_state.tracker.err
	if err == nil {
		return 0
	}
	switch v in err {
	case rpc.Rpc_Error:
		return v.code
	case rpc.Transport_Error, rpc.Decode_Error:
		return 0
	}
	return 0
}

@(export, link_name="bt_tracker_error_message_ptr")
bt_tracker_error_message_ptr :: proc() -> u32 {
	err := test_state.tracker.err
	if err == nil {
		return 0
	}
	if rerr, ok := err.(rpc.Rpc_Error); ok && len(rerr.message) > 0 {
		return u32(uintptr(raw_data(rerr.message)))
	}
	return 0
}

@(export, link_name="bt_tracker_error_message_len")
bt_tracker_error_message_len :: proc() -> i32 {
	err := test_state.tracker.err
	if err == nil {
		return 0
	}
	if rerr, ok := err.(rpc.Rpc_Error); ok {
		return i32(len(rerr.message))
	}
	return 0
}

@(export, link_name="bt_tracker_error_data_ptr")
bt_tracker_error_data_ptr :: proc() -> u32 {
	err := test_state.tracker.err
	if err == nil {
		return 0
	}
	if rerr, ok := err.(rpc.Rpc_Error); ok && len(rerr.data) > 0 {
		return u32(uintptr(raw_data(rerr.data)))
	}
	return 0
}

@(export, link_name="bt_tracker_error_data_len")
bt_tracker_error_data_len :: proc() -> i32 {
	err := test_state.tracker.err
	if err == nil {
		return 0
	}
	if rerr, ok := err.(rpc.Rpc_Error); ok {
		return i32(len(rerr.data))
	}
	return 0
}
