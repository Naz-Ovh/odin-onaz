#+build js
package main

import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"

@(private)
bt_policy_clock :: proc(user: rawptr) -> u64 {
	_ = user
	return test_state.policy_clock
}

@(private)
bt_policy_setup :: proc(s: ^Test_State) -> i32 {
	s.policy_meta[0] = rpc.Async_Policy_Endpoint{chain_id = 1, verified = true}
	s.policy_endpoints[0] = browser.Fetch_Policy_Endpoint{adapter = &s.policy_fetch}
	options := browser.Fetch_Policy_Options{
		policy = rpc.Async_Policy_Options{
			chain_id         = 1,
			endpoints        = s.policy_meta[:],
			primary_endpoint = 0,
			backoff_base     = 10,
			backoff_cap      = 100,
			jitter           = 0,
		},
		slots      = s.policy_slots[:],
		bindings   = s.policy_bindings[:],
		endpoints  = s.policy_endpoints[:],
		clock      = bt_policy_clock,
		clock_user = nil,
		user       = nil,
		on_event   = bt_policy_event,
	}
	status := browser.fetch_policy_init(&s.policy, options)
	if status != .Ok {
		return -20 - i32(status)
	}
	s.policy_ready = true
	return 0
}

@(private)
bt_policy_event :: proc(user: rawptr, event: browser.Fetch_Policy_Event) {
	_ = user
	s := &test_state
	s.policy_event_count += 1
	s.policy_last_reason = i32(event.reason)
	s.policy_last_log = event.logical_id
	s.policy_last_attempt = event.attempt
	s.policy_last_retry = event.retry_index
	bt_clear_error(s)
	expected, herr := client.user_operation_hash(&s.op_v07)
	switch event.reason {
	case .Completed:
		res, err := client.bundler_send_user_operation_result(
			event.result, &s.q_send_v07, s.alloc,
		)
		s.send_result = res
		s.send_has = true
		if err != nil {
			bt_record_bundler_error(s, err)
		}
	case .Failed, .Retries_Exhausted, .Endpoint_Unavailable:
		if event.err != nil {
			outcome := client.bundler_send_user_operation_outcome_for_error(event.err)
			err := client.bundler_send_user_operation_error_clone(event.err, s.alloc)
			s.send_result = client.Bundler_Send_Result{outcome = outcome}
			if herr == .None {
				s.send_result.user_op_hash = expected
			}
			s.send_has = true
			bt_record_bundler_error(s, err)
		} else {
			s.send_result = client.Bundler_Send_Result{}
			if herr == .None {
				s.send_result.user_op_hash = expected
			}
			s.send_has = true
		}
	case .Cancelled, .Attempt_Timeout, .Operation_Timeout, .Transient_Failure, .None:
		s.send_result = client.Bundler_Send_Result{}
		if herr == .None {
			s.send_result.user_op_hash = expected
		}
		s.send_has = true
	}
	err_present := i32(0)
	if s.last_error.kind != 0 {
		err_present = 1
	}
	bt_event(
		EVENT_POLICY,
		i32(event.logical_id),
		i32(s.send_result.outcome),
		i32(event.reason),
		err_present,
	)
}

// bt_policy_submit_send submits one eth_sendUserOperation through Fetch_Policy.
@(export, link_name="bt_policy_submit_send")
bt_policy_submit_send :: proc(
	max_retries: u32,
	attempt_timeout: u64,
	operation_timeout: u64,
	now: u64,
) -> u64 {
	s := &test_state
	bt_clear_error(s)
	if !s.policy_ready {
		return 0
	}
	size, sz_err := client.bundler_request_send_params_size(&s.op_v07, s.sig[:])
	if sz_err != nil || size <= 0 || size > len(s.policy_params) {
		bt_record_client_error(s, client.Client_Error.Internal)
		return 0
	}
	out, out_err := client.bundler_request_send_params_buf(
		&s.op_v07, s.sig[:], s.policy_params[:size],
	)
	if out_err != nil {
		bt_record_client_error(s, client.Client_Error.Internal)
		return 0
	}
	s.policy_clock = now
	request := browser.Fetch_Policy_Request{
		method            = client.BUNDLER_SEND_USER_OPERATION_METHOD,
		params_json_raw   = string(out),
		group_id          = 1,
		attempt_timeout   = attempt_timeout,
		operation_timeout = operation_timeout,
		max_retries       = max_retries,
	}
	id, err := browser.fetch_policy_submit(&s.policy, request, now)
	if err != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(err))
		return 0
	}
	return id
}

@(export, link_name="bt_policy_advance")
bt_policy_advance :: proc(now: u64) -> i32 {
	s := &test_state
	if !s.policy_ready {
		return -1
	}
	s.policy_clock = now
	action, status := browser.fetch_policy_advance(&s.policy, now)
	if status != .Ok {
		return -i32(status)
	}
	return i32(action.kind)
}

@(export, link_name="bt_policy_cancel")
bt_policy_cancel :: proc(logical_id: u64) -> i32 {
	s := &test_state
	if !s.policy_ready {
		return 0
	}
	_, status := browser.fetch_policy_cancel(&s.policy, logical_id)
	return i32(status)
}

@(export, link_name="bt_policy_next_deadline")
bt_policy_next_deadline :: proc() -> u64 {
	s := &test_state
	if !s.policy_ready {
		return 0
	}
	deadline, _ := browser.fetch_policy_next_deadline(&s.policy)
	return deadline
}

@(export, link_name="bt_policy_has_deadline")
bt_policy_has_deadline :: proc() -> i32 {
	s := &test_state
	if !s.policy_ready {
		return 0
	}
	_, has := browser.fetch_policy_next_deadline(&s.policy)
	return 1 if has else 0
}

@(export, link_name="bt_policy_event_count")
bt_policy_event_count :: proc() -> i32 {
	return test_state.policy_event_count
}

@(export, link_name="bt_policy_last_reason")
bt_policy_last_reason :: proc() -> i32 {
	return test_state.policy_last_reason
}

@(export, link_name="bt_policy_last_logical")
bt_policy_last_logical :: proc() -> u64 {
	return test_state.policy_last_log
}

@(export, link_name="bt_policy_last_attempt")
bt_policy_last_attempt :: proc() -> u64 {
	return test_state.policy_last_attempt
}

@(export, link_name="bt_policy_last_retry_index")
bt_policy_last_retry_index :: proc() -> u32 {
	return test_state.policy_last_retry
}
