#+build js
package evm_rpc_browser

import rpc "onaz:chain/evm/rpc"

// Fetch_Policy_Clock_Proc returns the host monotonic tick for the current
// event. The policy never reads a clock or arms a timer on its own.
Fetch_Policy_Clock_Proc :: proc(user: rawptr) -> u64

// Fetch_Policy_Deadline_Proc is optional and tells the host to arm or clear
// its single timer when the earliest policy deadline changes. has_deadline
// false means clear the timer; the callback never polls.
Fetch_Policy_Deadline_Proc :: proc(user: rawptr, deadline: u64, has_deadline: bool)

// Fetch_Policy_Event_Proc receives one terminal outcome per logical operation.
// result and err are borrowed for the callback only; never store them or call
// error_destroy on a shallow err copy (deep-copy message/data to retain either).
Fetch_Policy_Event_Proc :: proc(user: rawptr, event: Fetch_Policy_Event)

// Fetch_Policy_Event is a borrowed terminal event. reason Completed carries
// result with nil err; failed-derived reasons may carry the borrowed adapter
// or dispatch err. Cancellation and timeout reasons carry no result or err and
// never imply that a request or broadcast was not transmitted.
Fetch_Policy_Event :: struct {
	logical_id:     u64,
	group_id:       u64,
	attempt:        u64,
	retry_index:    u32,
	endpoint_index: int,
	transport_id:   u64,
	reason:         rpc.Async_Policy_Reason,
	result:         string,
	err:            rpc.Error,
}

// Fetch_Policy_Request describes one logical fetch operation. method and
// params_json_raw are borrowed and must stay immutable until the logical
// operation reaches its terminal callback; the wrapper never calls a builder
// or replays caller code on retry.
Fetch_Policy_Request :: struct {
	method:            string,
	params_json_raw:   string,
	group_id:          u64,
	attempt_timeout:   u64,
	operation_timeout: u64,
	max_retries:       u32,
}

// Fetch_Policy_Endpoint pairs one caller-owned Fetch_Adapter with policy
// endpoint metadata at the same index. adapter is caller configuration; the
// remaining fields are runtime state managed by fetch_policy_init/destroy and
// must be zero before init. The original adapter user/on_event are preserved
// and restored on destroy when the adapter instance is still the attached one.
Fetch_Policy_Endpoint :: struct {
	adapter:        ^Fetch_Adapter,
	policy:         ^Fetch_Policy,
	index:          int,
	attached_state: ^Fetch_State,
	saved_user:     rawptr,
	saved_on_event: Adapter_Event_Proc,
	attached:       bool,
}

// Fetch_Policy_Binding is fixed caller-owned storage for one active logical
// operation. The wrapper holds the borrowed method/params and the current
// endpoint/transport pairing here; zero the slice before init. Runtime fields
// are managed by Fetch_Policy.
Fetch_Policy_Binding :: struct {
	logical_id:      u64,
	attempt:         u64,
	endpoint_index:  int,
	transport_id:    u64,
	method:          string,
	params_json_raw: string,
}

// Fetch_Policy_Options configures an explicit opt-in policy wrapper over
// caller-owned fixed storage. slots and bindings must be zeroed caller storage
// with len(bindings) >= len(slots); endpoints must be parallel to
// policy.endpoints. clock and on_event are required; on_deadline is optional.
Fetch_Policy_Options :: struct {
	policy:        rpc.Async_Policy_Options,
	slots:         []rpc.Async_Policy_Slot,
	bindings:      []Fetch_Policy_Binding,
	endpoints:     []Fetch_Policy_Endpoint,
	clock:         Fetch_Policy_Clock_Proc,
	clock_user:    rawptr,
	user:          rawptr,
	on_event:      Fetch_Policy_Event_Proc,
	on_deadline:   Fetch_Policy_Deadline_Proc,
	deadline_user: rawptr,
}

// Fetch_Policy is a caller-owned, move-free wrapper that drives rpc.Async_Policy
// over Fetch_Adapter endpoints. Its zero value is inert; init attaches
// trampolines and destroy restores callbacks and cancels active fetches. It
// allocates no storage, starts no clocks/timers, and must keep a stable address
// while active because endpoints reference it.
Fetch_Policy :: struct {
	core:              rpc.Async_Policy,
	endpoints:         []Fetch_Policy_Endpoint,
	bindings:          []Fetch_Policy_Binding,
	clock:             Fetch_Policy_Clock_Proc,
	clock_user:        rawptr,
	user:              rawptr,
	on_event:          Fetch_Policy_Event_Proc,
	on_deadline:       Fetch_Policy_Deadline_Proc,
	deadline_user:     rawptr,
	notified_deadline: u64,
	notified_has:      bool,
	active:            bool,
	depth:             int,
	destroying:        bool,
}

// fetch_policy_init validates caller storage and adapters, initializes the
// policy state machine, and installs the adapter callback trampoline while
// preserving prior user/on_event. Empty storage/endpoints return Disabled;
// missing clock/callback, bad length or bad adapter return Invalid; policy
// option failures pass through. Init performs no allocation, dispatch or clock read.
@(require_results)
fetch_policy_init :: proc(
	policy: ^Fetch_Policy,
	options: Fetch_Policy_Options,
) -> rpc.Async_Policy_Status {
	if policy == nil {
		return .Disabled
	}
	if policy.active || policy.destroying || policy.depth > 0 {
		return .Invalid
	}
	if len(options.slots) == 0 || len(options.policy.endpoints) == 0 || len(options.endpoints) == 0 {
		return .Disabled
	}
	if options.clock == nil || options.on_event == nil {
		return .Invalid
	}
	if len(options.endpoints) != len(options.policy.endpoints) ||
		len(options.bindings) < len(options.slots) {
		return .Invalid
	}
	for i in 0 ..< len(options.endpoints) {
		ep := &options.endpoints[i]
		if ep.attached || ep.adapter == nil || ep.adapter.state == nil || ep.adapter.state.handle == 0 {
			return .Invalid
		}
		state := ep.adapter.state
		if state.core.on_event == fetch_policy_endpoint_event ||
			rpc.async_session_len(&state.core.session) != 0 {
			return .Invalid
		}
		for j in 0 ..< i {
			prev := options.endpoints[j].adapter
			if prev == ep.adapter || prev.state == state {
				return .Invalid
			}
		}
	}
	core, status := rpc.async_policy_init(options.slots, options.policy)
	if status != .Ok {
		return status
	}
	for &binding in options.bindings {
		binding = {}
	}
	for i in 0 ..< len(options.endpoints) {
		ep := &options.endpoints[i]
		state := ep.adapter.state
		ep.policy = policy
		ep.index = i
		ep.attached_state = state
		ep.saved_user = state.core.user
		ep.saved_on_event = state.core.on_event
		ep.attached = true
		state.core.user = rawptr(ep)
		state.core.on_event = fetch_policy_endpoint_event
	}
	policy^ = Fetch_Policy{
		core      = core,
		endpoints = options.endpoints,
		bindings  = options.bindings,
		clock     = options.clock,
		clock_user = options.clock_user,
		user      = options.user,
		on_event  = options.on_event,
		on_deadline = options.on_deadline,
		deadline_user = options.deadline_user,
		active    = true,
	}
	return .Ok
}

// fetch_policy_destroy cancels active fetches, clears policy/binding/slot
// state, disarms any notified deadline once and restores preserved adapter
// callbacks. It is idempotent, safe on zero/reentrant calls; reinit is rejected
// until synchronous callbacks unwind. Destroy the policy before its adapters.
fetch_policy_destroy :: proc(policy: ^Fetch_Policy) {
	if policy == nil || !policy.active {
		return
	}
	fetch_policy_enter(policy)
	defer fetch_policy_leave(policy)
	policy.active = false
	policy.destroying = true
	if policy.notified_has {
		policy.notified_has = false
		policy.notified_deadline = 0
		if callback := policy.on_deadline; callback != nil {
			callback(policy.deadline_user, 0, false)
		}
	}
	endpoints := policy.endpoints
	bindings := policy.bindings
	slots := policy.core.slots
	for i in 0 ..< len(bindings) {
		binding := &bindings[i]
		if binding.logical_id != 0 && binding.transport_id != 0 &&
			binding.endpoint_index >= 0 && binding.endpoint_index < len(endpoints) {
			ep := &endpoints[binding.endpoint_index]
			if ep.adapter != nil && ep.adapter.state != nil {
				_ = fetch_adapter_cancel(ep.adapter, binding.transport_id)
			}
		}
		binding^ = {}
	}
	for i in 0 ..< len(endpoints) {
		ep := &endpoints[i]
		if ep.attached && ep.adapter != nil && ep.attached_state != nil &&
			ep.adapter.state == ep.attached_state {
			ep.attached_state.core.user = ep.saved_user
			ep.attached_state.core.on_event = ep.saved_on_event
		}
		ep.policy = nil
		ep.index = 0
		ep.attached_state = nil
		ep.saved_user = nil
		ep.saved_on_event = nil
		ep.attached = false
	}
	for i in 0 ..< len(slots) {
		slots[i] = {}
	}
	depth := policy.depth
	policy^ = Fetch_Policy{depth = depth, destroying = true}
}

// fetch_policy_next_deadline returns the earliest tick at which advance may
// have work, or has_deadline=false when idle/disabled. The caller arms at most
// one host timer for this tick and clears it when false; the wrapper never
// wakes or polls by itself.
@(require_results)
fetch_policy_next_deadline :: proc(policy: ^Fetch_Policy) -> (u64, bool) {
	if policy == nil || !policy.active {
		return 0, false
	}
	return rpc.async_policy_next_deadline(&policy.core)
}

// fetch_policy_submit reserves policy/binding storage, builds and marks the
// first attempt before any JS dispatch, then starts fetch. method and
// params_json_raw are borrowed until terminal. Local build or policy rejection
// returns (0, err) with no callback or leaked slot; after acceptance, expired
// handoff or dispatch failure is one terminal callback. Writes never retry.
@(require_results)
fetch_policy_submit :: proc(
	policy: ^Fetch_Policy,
	request: Fetch_Policy_Request,
	now: u64,
) -> (u64, rpc.Error) {
	if policy == nil || !policy.active {
		return 0, rpc.Transport_Error.Not_Configured
	}
	fetch_policy_enter(policy)
	defer fetch_policy_leave(policy)
	if len(request.method) == 0 {
		return 0, rpc.Decode_Error.Wrong_Type
	}
	binding := fetch_policy_find_free_binding(policy)
	if binding == nil {
		return 0, rpc.Transport_Error.Subscription_Queue_Full
	}
	action, status := rpc.async_policy_submit(
		&policy.core,
		rpc.Async_Policy_Request{
			method            = request.method,
			group_id          = request.group_id,
			attempt_timeout   = request.attempt_timeout,
			operation_timeout = request.operation_timeout,
			max_retries       = request.max_retries,
		},
		now,
	)
	if status != .Ok {
		return 0, fetch_policy_status_error(status)
	}
	if action.kind != .Start_Attempt {
		_, _ = rpc.async_policy_cancel(&policy.core, action.logical_id)
		fetch_policy_sync_deadline(policy)
		return 0, rpc.Transport_Error.Custom_Failed
	}
	binding.logical_id = action.logical_id
	binding.attempt = action.attempt
	binding.endpoint_index = action.endpoint_index
	binding.transport_id = 0
	binding.method = request.method
	binding.params_json_raw = request.params_json_raw
	_, err, rejected := fetch_policy_start_action(policy, action, binding, true)
	if rejected {
		return 0, err
	}
	return action.logical_id, nil
}

// fetch_policy_advance processes one due policy action at now: it starts a
// ready retry attempt with mark-before-dispatch, cancels a timed-out attempt,
// or delivers one terminal timeout event. Call it repeatedly at the same tick
// until status None. It never runs on its own and performs no polling.
@(require_results)
fetch_policy_advance :: proc(
	policy: ^Fetch_Policy,
	now: u64,
) -> (rpc.Async_Policy_Action, rpc.Async_Policy_Status) {
	if policy == nil || !policy.active {
		return {}, .Disabled
	}
	fetch_policy_enter(policy)
	defer fetch_policy_leave(policy)
	action, status := rpc.async_policy_advance(&policy.core, now)
	if status != .Ok {
		return action, status
	}
	switch action.kind {
	case .None:
		return action, status
	case .Retry_Scheduled:
		if binding := fetch_policy_find_logical_binding(policy, action.logical_id); binding != nil {
			binding.transport_id = 0
		}
		_ = fetch_policy_cancel_transport(policy, action.endpoint_index, action.transport_id)
		fetch_policy_sync_deadline(policy)
		return action, .Ok
	case .Terminal:
		if binding := fetch_policy_find_logical_binding(policy, action.logical_id); binding != nil {
			binding^ = {}
		}
		_ = fetch_policy_cancel_transport(policy, action.endpoint_index, action.transport_id)
		fetch_policy_sync_deadline(policy)
		if policy.active {
			forwarded := fetch_policy_event_from_action(action, action.reason, "", nil)
			fetch_policy_deliver(policy, forwarded)
		}
		return action, .Ok
	case .Start_Attempt:
		binding := fetch_policy_find_logical_binding(policy, action.logical_id)
		if binding == nil {
			cancelled, _ := rpc.async_policy_cancel(&policy.core, action.logical_id)
			fetch_policy_sync_deadline(policy)
			if policy.active {
				forwarded := fetch_policy_event_from_action(cancelled, .Failed, "", nil)
				fetch_policy_deliver(policy, forwarded)
			}
			return cancelled, .Ok
		}
		applied, _, rejected := fetch_policy_start_action(policy, action, binding, false)
		if rejected {
			return applied, .Invalid
		}
		return applied, .Ok
	}
	return action, status
}

// fetch_policy_cancel cancels one logical operation idempotently, aborts its
// active fetch if still pending, and delivers its one Terminal Cancelled event.
// A repeat returns NotFound without another callback. Cancellation does not
// recall a request or broadcast that already left the browser.
@(require_results)
fetch_policy_cancel :: proc(
	policy: ^Fetch_Policy,
	logical_id: u64,
) -> (rpc.Async_Policy_Action, rpc.Async_Policy_Status) {
	if policy == nil || !policy.active {
		return {}, .Disabled
	}
	fetch_policy_enter(policy)
	defer fetch_policy_leave(policy)
	action, status := rpc.async_policy_cancel(&policy.core, logical_id)
	if status != .Ok {
		return action, status
	}
	fetch_policy_finish_terminal(policy, action, "", nil)
	return action, .Ok
}

// fetch_policy_cancel_group cancels one matching operation per call and
// delivers its Terminal Cancelled event; call until status None to cancel the
// whole group. Repeats never emit a duplicate terminal callback.
@(require_results)
fetch_policy_cancel_group :: proc(
	policy: ^Fetch_Policy,
	group_id: u64,
) -> (rpc.Async_Policy_Action, rpc.Async_Policy_Status) {
	if policy == nil || !policy.active {
		return {}, .Disabled
	}
	fetch_policy_enter(policy)
	defer fetch_policy_leave(policy)
	action, status := rpc.async_policy_cancel_group(&policy.core, group_id)
	if status != .Ok {
		return action, status
	}
	fetch_policy_finish_terminal(policy, action, "", nil)
	return action, .Ok
}
