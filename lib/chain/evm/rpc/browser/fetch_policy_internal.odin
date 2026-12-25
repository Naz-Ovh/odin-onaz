#+build js
package evm_rpc_browser

import "base:runtime"
import rpc "onaz:chain/evm/rpc"

@(private)
fetch_policy_enter :: proc(policy: ^Fetch_Policy) {
	if policy != nil {
		policy.depth += 1
	}
}

@(private)
fetch_policy_leave :: proc(policy: ^Fetch_Policy) {
	if policy == nil {
		return
	}
	if policy.depth > 0 {
		policy.depth -= 1
	}
	if policy.depth == 0 && policy.destroying {
		policy^ = {}
	}
}

@(private, require_results)
fetch_policy_read_clock :: proc(policy: ^Fetch_Policy) -> u64 {
	clock := policy.clock
	user := policy.clock_user
	return clock(user)
}

@(private, require_results)
fetch_policy_binding_matches :: proc(
	binding: ^Fetch_Policy_Binding,
	action: rpc.Async_Policy_Action,
	transport_id: u64,
) -> bool {
	return binding != nil &&
		binding.logical_id == action.logical_id &&
		binding.attempt == action.attempt &&
		binding.endpoint_index == action.endpoint_index &&
		binding.transport_id == transport_id
}

// fetch_policy_state_alive checks both the state address and the state's
// per-open channel handle so destroy plus re-init at the same address is
// never mistaken for the old adapter lifetime.
@(private, require_results)
fetch_policy_state_alive :: proc(
	ep: ^Fetch_Policy_Endpoint,
	state: ^Fetch_State,
	handle: u32,
) -> bool {
	if ep == nil || ep.adapter == nil || state == nil || handle == 0 {
		return false
	}
	current := ep.adapter.state
	return current == state && current != nil && current.handle == handle
}

@(private)
fetch_policy_finish_terminal :: proc(
	policy: ^Fetch_Policy,
	action: rpc.Async_Policy_Action,
	result: string,
	err: rpc.Error,
) {
	if binding := fetch_policy_find_logical_binding(policy, action.logical_id); binding != nil {
		binding^ = {}
	}
	_ = fetch_policy_cancel_transport(policy, action.endpoint_index, action.transport_id)
	fetch_policy_sync_deadline(policy)
	if policy.active {
		forwarded := fetch_policy_event_from_action(action, action.reason, result, err)
		fetch_policy_deliver(policy, forwarded)
	}
}

// fetch_policy_endpoint_event is the adapter trampoline. The adapter consumes
// the session id before this callback, so bindings key endpoint_index plus
// transport_id: ids are monotonic and never recycled within one adapter
// lifetime, equal ids on different adapters stay distinct by endpoint, and old
// ids cannot match a newer attempt after binding release (proof in FETCH_POLICY.md).
@(private)
fetch_policy_endpoint_event :: proc(user: rawptr, event: Adapter_Event) {
	ep := (^Fetch_Policy_Endpoint)(user)
	if ep == nil {
		return
	}
	policy := ep.policy
	if policy == nil || !policy.active || !ep.attached {
		return
	}
	fetch_policy_enter(policy)
	defer fetch_policy_leave(policy)
	endpoint_index := ep.index
	binding := fetch_policy_find_transport_binding(policy, endpoint_index, event.id)
	if binding == nil {
		return
	}
	logical_id := binding.logical_id
	attempt := binding.attempt
	now := fetch_policy_read_clock(policy)
	if !policy.active || !ep.attached {
		return
	}
	if binding.logical_id != logical_id || binding.attempt != attempt ||
		binding.endpoint_index != endpoint_index || binding.transport_id != event.id {
		return
	}
	action, status := rpc.async_policy_on_event(
		&policy.core,
		rpc.Async_Policy_Event{
			logical_id   = logical_id,
			attempt      = attempt,
			transport_id = event.id,
			err          = event.err,
		},
		now,
	)
	if status != .Ok {
		return
	}
	switch action.kind {
	case .Retry_Scheduled:
		binding.transport_id = 0
		_ = fetch_policy_cancel_transport(policy, action.endpoint_index, action.transport_id)
		fetch_policy_sync_deadline(policy)
	case .Terminal:
		result := ""
		err: rpc.Error
		switch action.reason {
		case .Completed:
			result = event.result
		case .Failed, .Retries_Exhausted, .Endpoint_Unavailable:
			err = event.err
		case .Cancelled, .Attempt_Timeout, .Operation_Timeout, .Transient_Failure, .None:
		}
		binding^ = {}
		fetch_policy_sync_deadline(policy)
		if policy.active {
			forwarded := fetch_policy_event_from_action(action, action.reason, result, err)
			fetch_policy_deliver(policy, forwarded)
		}
	case .Start_Attempt, .None:
	}
}

@(private)
fetch_policy_start_action :: proc(
	policy: ^Fetch_Policy,
	action: rpc.Async_Policy_Action,
	binding: ^Fetch_Policy_Binding,
	initial: bool,
) -> (applied: rpc.Async_Policy_Action, err_out: rpc.Error, rejected: bool) {
	binding.attempt = action.attempt
	binding.endpoint_index = action.endpoint_index
	binding.transport_id = 0
	if action.endpoint_index < 0 || action.endpoint_index >= len(policy.endpoints) {
		return fetch_policy_fail_start(policy, action, binding, rpc.Decode_Error.Wrong_Type, initial)
	}
	ep := &policy.endpoints[action.endpoint_index]
	if ep.adapter == nil || ep.adapter.state == nil || ep.adapter.state.handle == 0 {
		return fetch_policy_fail_start(policy, action, binding, rpc.Transport_Error.Not_Configured, initial)
	}
	state := ep.adapter.state
	state_handle := state.handle
	allocator := state.core.allocator
	id, request, begin_err := rpc.async_begin(
		&state.core.session,
		binding.method,
		binding.params_json_raw,
		allocator,
	)
	if begin_err != nil {
		return fetch_policy_fail_start(policy, action, binding, begin_err, initial)
	}
	binding.logical_id = action.logical_id
	binding.attempt = action.attempt
	binding.endpoint_index = action.endpoint_index
	binding.transport_id = id
	handoff_now := fetch_policy_read_clock(policy)
	adapter_alive := fetch_policy_state_alive(ep, state, state_handle)
	if !policy.active {
		if adapter_alive {
			_ = rpc.async_cancel(&state.core.session, id)
		}
		delete(request, allocator)
		return action, nil, false
	}
	if !fetch_policy_binding_matches(binding, action, id) {
		if adapter_alive {
			_ = rpc.async_cancel(&state.core.session, id)
		}
		delete(request, allocator)
		return action, nil, false
	}
	if !adapter_alive {
		delete(request, allocator)
		return fetch_policy_fail_start(policy, action, binding, rpc.Transport_Error.Not_Configured, initial)
	}
	mark_action, mark_status := rpc.async_policy_mark_started(
		&policy.core,
		action.logical_id,
		action.attempt,
		id,
		handoff_now,
	)
	if mark_status != .Ok {
		_ = rpc.async_cancel(&state.core.session, id)
		delete(request, allocator)
		return fetch_policy_fail_start(policy, action, binding, fetch_policy_status_error(mark_status), initial)
	}
	if mark_action.kind == .Terminal {
		_ = rpc.async_cancel(&state.core.session, id)
		delete(request, allocator)
		if fetch_policy_binding_matches(binding, action, id) {
			binding^ = {}
		}
		fetch_policy_sync_deadline(policy)
		if policy.active {
			forwarded := fetch_policy_event_from_action(mark_action, mark_action.reason, "", nil)
			fetch_policy_deliver(policy, forwarded)
		}
		return mark_action, nil, false
	}
	return fetch_policy_dispatch_started(policy, action, binding, ep, state, state_handle, id, request, allocator)
}

@(private, require_results)
fetch_policy_dispatch_started :: proc(
	policy: ^Fetch_Policy,
	action: rpc.Async_Policy_Action,
	binding: ^Fetch_Policy_Binding,
	ep: ^Fetch_Policy_Endpoint,
	state: ^Fetch_State,
	state_handle: u32,
	id: u64,
	request: []u8,
	allocator: runtime.Allocator,
) -> (applied: rpc.Async_Policy_Action, err_out: rpc.Error, rejected: bool) {
	handle := state_handle
	body_len, body_len_ok := adapter_len_i32(len(request))
	dispatch_err: rpc.Error
	if !body_len_ok {
		dispatch_err = rpc.Decode_Error.Overflow
	} else {
		status := bridge_fetch_start(handle, id, raw_data(request), body_len)
		if status != BRIDGE_OK {
			dispatch_err = rpc.Error(bridge_status_to_error(status))
		}
	}
	delete(request, allocator)
	// The fetch hook or clock may reentrantly cancel, destroy or reuse storage.
	if !policy.active || !fetch_policy_binding_matches(binding, action, id) {
		return action, nil, false
	}
	adapter_gone := !fetch_policy_state_alive(ep, state, state_handle)
	if dispatch_err == nil && adapter_gone {
		dispatch_err = rpc.Transport_Error.Not_Configured
	}
	if dispatch_err == nil {
		fetch_policy_sync_deadline(policy)
		return action, nil, false
	}
	failure_now := fetch_policy_read_clock(policy)
	if !policy.active || !fetch_policy_binding_matches(binding, action, id) {
		return action, nil, false
	}
	if !fetch_policy_state_alive(ep, state, state_handle) {
		adapter_gone = true
	}
	if !adapter_gone {
		_ = rpc.async_cancel(&state.core.session, id)
	}
	next_action, out_err := fetch_policy_on_dispatch_error(
		policy,
		action,
		binding,
		id,
		dispatch_err,
		failure_now,
	)
	return next_action, out_err, false
}

@(private, require_results)
fetch_policy_on_dispatch_error :: proc(
	policy: ^Fetch_Policy,
	action: rpc.Async_Policy_Action,
	binding: ^Fetch_Policy_Binding,
	transport_id: u64,
	err: rpc.Error,
	now: u64,
) -> (rpc.Async_Policy_Action, rpc.Error) {
	if !fetch_policy_binding_matches(binding, action, transport_id) {
		return action, err
	}
	ev_action, ev_status := rpc.async_policy_on_event(
		&policy.core,
		rpc.Async_Policy_Event{
			logical_id   = action.logical_id,
			attempt      = action.attempt,
			transport_id = transport_id,
			err          = err,
		},
		now,
	)
	if ev_status != .Ok {
		cancelled, _ := rpc.async_policy_cancel(&policy.core, action.logical_id)
		if fetch_policy_binding_matches(binding, action, transport_id) {
			binding^ = {}
		}
		fetch_policy_sync_deadline(policy)
		if policy.active {
			forwarded := fetch_policy_event_from_action(cancelled, .Failed, "", err)
			fetch_policy_deliver(policy, forwarded)
		}
		return cancelled, err
	}
	switch ev_action.kind {
	case .Retry_Scheduled:
		if fetch_policy_binding_matches(binding, action, transport_id) {
			binding.transport_id = 0
		}
		fetch_policy_sync_deadline(policy)
	case .Terminal:
		event_err: rpc.Error
		switch ev_action.reason {
		case .Failed, .Retries_Exhausted, .Endpoint_Unavailable:
			event_err = err
		case .Completed, .Cancelled, .Attempt_Timeout, .Operation_Timeout, .Transient_Failure, .None:
		}
		if fetch_policy_binding_matches(binding, action, transport_id) {
			binding^ = {}
		}
		fetch_policy_sync_deadline(policy)
		if policy.active {
			forwarded := fetch_policy_event_from_action(ev_action, ev_action.reason, "", event_err)
			fetch_policy_deliver(policy, forwarded)
		}
	case .Start_Attempt, .None:
		fetch_policy_sync_deadline(policy)
	}
	return ev_action, err
}

@(private, require_results)
fetch_policy_fail_start :: proc(
	policy: ^Fetch_Policy,
	action: rpc.Async_Policy_Action,
	binding: ^Fetch_Policy_Binding,
	err: rpc.Error,
	initial: bool,
) -> (rpc.Async_Policy_Action, rpc.Error, bool) {
	cancelled, _ := rpc.async_policy_cancel(&policy.core, action.logical_id)
	if binding != nil && binding.logical_id == action.logical_id {
		binding^ = {}
	}
	fetch_policy_sync_deadline(policy)
	if initial {
		return {}, err, true
	}
	if policy.active {
		forwarded := fetch_policy_event_from_action(cancelled, .Failed, "", err)
		fetch_policy_deliver(policy, forwarded)
	}
	return cancelled, err, false
}

@(private)
fetch_policy_sync_deadline :: proc(policy: ^Fetch_Policy) {
	if policy == nil || !policy.active || policy.on_deadline == nil {
		return
	}
	deadline, has := rpc.async_policy_next_deadline(&policy.core)
	if policy.notified_has == has && (!has || policy.notified_deadline == deadline) {
		return
	}
	policy.notified_has = has
	policy.notified_deadline = deadline
	callback := policy.on_deadline
	callback(policy.deadline_user, deadline, has)
}

@(private)
fetch_policy_deliver :: proc(policy: ^Fetch_Policy, event: Fetch_Policy_Event) {
	if policy == nil || !policy.active || policy.on_event == nil {
		return
	}
	callback := policy.on_event
	callback(policy.user, event)
}

@(private, require_results)
fetch_policy_event_from_action :: proc(
	action: rpc.Async_Policy_Action,
	reason: rpc.Async_Policy_Reason,
	result: string,
	err: rpc.Error,
) -> Fetch_Policy_Event {
	return Fetch_Policy_Event{
		logical_id     = action.logical_id,
		group_id       = action.group_id,
		attempt        = action.attempt,
		retry_index    = action.retry_index,
		endpoint_index = action.endpoint_index,
		transport_id   = action.transport_id,
		reason         = reason,
		result         = result,
		err            = err,
	}
}

@(private, require_results)
fetch_policy_cancel_transport :: proc(
	policy: ^Fetch_Policy,
	endpoint_index: int,
	transport_id: u64,
) -> bool {
	if policy == nil || !policy.active || transport_id == 0 {
		return false
	}
	if endpoint_index < 0 || endpoint_index >= len(policy.endpoints) {
		return false
	}
	ep := &policy.endpoints[endpoint_index]
	if ep.adapter == nil || ep.adapter.state == nil {
		return false
	}
	return fetch_adapter_cancel(ep.adapter, transport_id)
}

@(private, require_results)
fetch_policy_find_free_binding :: proc(policy: ^Fetch_Policy) -> ^Fetch_Policy_Binding {
	for i in 0 ..< len(policy.bindings) {
		if policy.bindings[i].logical_id == 0 {
			return &policy.bindings[i]
		}
	}
	return nil
}

@(private, require_results)
fetch_policy_find_logical_binding :: proc(
	policy: ^Fetch_Policy,
	logical_id: u64,
) -> ^Fetch_Policy_Binding {
	if logical_id == 0 {
		return nil
	}
	for i in 0 ..< len(policy.bindings) {
		if policy.bindings[i].logical_id == logical_id {
			return &policy.bindings[i]
		}
	}
	return nil
}

@(private, require_results)
fetch_policy_find_transport_binding :: proc(
	policy: ^Fetch_Policy,
	endpoint_index: int,
	transport_id: u64,
) -> ^Fetch_Policy_Binding {
	if transport_id == 0 {
		return nil
	}
	for i in 0 ..< len(policy.bindings) {
		binding := &policy.bindings[i]
		if binding.logical_id != 0 &&
			binding.endpoint_index == endpoint_index &&
			binding.transport_id == transport_id {
			return binding
		}
	}
	return nil
}

@(private, require_results)
fetch_policy_status_error :: proc(status: rpc.Async_Policy_Status) -> rpc.Error {
	switch status {
	case .Disabled, .Endpoint_Unavailable:
		return rpc.Transport_Error.Not_Configured
	case .Invalid:
		return rpc.Decode_Error.Wrong_Type
	case .Full:
		return rpc.Transport_Error.Subscription_Queue_Full
	case .Overflow:
		return rpc.Decode_Error.Overflow
	case .None, .Ok, .Stale, .NotFound:
		return rpc.Transport_Error.Custom_Failed
	}
	return rpc.Transport_Error.Custom_Failed
}
