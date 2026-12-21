package evm_rpc

// Optional, caller-driven reliability policy for Async_Session reads. The
// core owns no clocks, timers, callbacks, queues or allocations: callers
// supply monotonic ticks, fixed slot storage and explicit endpoint metadata.
// Only retry/failover read-only methods on explicitly verified same-chain
// endpoints are eligible; all other methods are single-attempt.

Async_Policy_Status :: enum u8 {
	None,
	Ok,
	Disabled,
	Invalid,
	Full,
	Overflow,
	Stale,
	NotFound,
	Endpoint_Unavailable,
}

Async_Policy_Action_Kind :: enum u8 {
	None,
	Start_Attempt,
	Retry_Scheduled,
	Terminal,
}

Async_Policy_Reason :: enum u8 {
	None,
	Completed,
	Cancelled,
	Attempt_Timeout,
	Operation_Timeout,
	Transient_Failure,
	Failed,
	Retries_Exhausted,
	Endpoint_Unavailable,
}

// Async_Policy_Endpoint is caller-supplied endpoint metadata. verified is
// set only after the host confirmed eth_chainId; only verified endpoints
// with options.chain_id may be selected for attempts or failover.
Async_Policy_Endpoint :: struct {
	chain_id: u64,
	verified: bool,
}

// Async_Policy_Options borrows endpoints for the policy lifetime; primary_endpoint
// must be a valid verified same-chain index. Ticks are caller monotonic units;
// zero timeouts are disabled and jitter == 0 disables deterministic jitter.
Async_Policy_Options :: struct {
	chain_id:         u64,
	endpoints:        []Async_Policy_Endpoint,
	primary_endpoint: int,
	backoff_base:     u64,
	backoff_cap:      u64,
	jitter:           u64,
}

// Async_Policy_Request describes one logical operation. method is consulted
// only during submit; the stored retry flag comes from the strict read allowlist.
// attempt_timeout and operation_timeout are durations in caller ticks; 0 disables.
// max_retries is the number of retries after the initial attempt.
Async_Policy_Request :: struct {
	method:            string,
	group_id:          u64,
	attempt_timeout:   u64,
	operation_timeout: u64,
	max_retries:       u32,
}

// Async_Policy_Event reports one transport attempt outcome. err is borrowed for
// this call only and is never modified or destroyed; nil means success. The host
// must pass the logical id, attempt generation and transport id from the active
// attempt so late or wrong-endpoint events are rejected before session mutation.
Async_Policy_Event :: struct {
	logical_id:   u64,
	attempt:      u64,
	transport_id: u64,
	err:          Error,
}

// Async_Policy_Action is the explicit next step. Start_Attempt carries the new
// attempt generation and verified endpoint to send; Retry_Scheduled reports the
// old failed endpoint/transport pair and backoff tick; Terminal is emitted once
// per logical operation with its last attempt generation.
// Cancellation/timeout Terminal actions do not imply no request was sent.
Async_Policy_Action :: struct {
	kind:           Async_Policy_Action_Kind,
	reason:         Async_Policy_Reason,
	logical_id:     u64,
	group_id:       u64,
	attempt:        u64,
	retry_index:    u32,
	endpoint_index: int,
	transport_id:   u64,
	retry_at:       u64,
}

Async_Policy_Slot_State :: enum u8 {
	Free,
	Starting,
	Active,
	Backoff,
}

// Async_Policy_Slot is opaque caller-owned storage. Zero-initialize the slice
// before async_policy_init; only the policy procedures may inspect or mutate it.
Async_Policy_Slot :: struct {
	state:                Async_Policy_Slot_State,
	logical_id:           u64,
	group_id:             u64,
	attempt:              u64,
	retries_done:         u32,
	retry_limit:          u32,
	retryable:            bool,
	has_op_deadline:      bool,
	has_attempt_deadline: bool,
	op_deadline:          u64,
	attempt_timeout:      u64,
	attempt_deadline:     u64,
	endpoint_index:       int,
	next_endpoint_index:  int,
	transport_id:         u64,
	retry_at:             u64,
}

// Async_Policy is a caller-driven state machine over the supplied slot storage.
// The zero value is disabled and performs no work; active state lives only in
// storage and this value, so existing Async_Session/Adapter defaults are unchanged.
// Reinit starts a new epoch; hosts must discard old events/transports first.
Async_Policy :: struct {
	slots:           []Async_Policy_Slot,
	options:         Async_Policy_Options,
	next_logical_id: u64,
}

// async_policy_enabled reports whether the policy has caller storage, endpoints
// and initialized state; the zero value is disabled.
@(require_results)
async_policy_enabled :: proc(policy: ^Async_Policy) -> bool {
	return policy != nil && len(policy.slots) > 0 && len(policy.options.endpoints) > 0
}

// async_policy_init initializes caller-owned slots and an explicit verified
// same-chain primary endpoint; invalid options return Invalid/Endpoint_Unavailable
// and empty storage/endpoints return Disabled. Reinitialization clears slots and
// deadlines and restarts logical ids at 1: hosts must discard old attempts,
// timers and events before reinit (stale guards cover one instance, no epoch).
@(require_results)
async_policy_init :: proc(
	slots: []Async_Policy_Slot,
	options: Async_Policy_Options,
) -> (Async_Policy, Async_Policy_Status) {
	if len(slots) == 0 || len(options.endpoints) == 0 {
		return {}, .Disabled
	}
	if options.primary_endpoint < 0 || options.primary_endpoint >= len(options.endpoints) {
		return {}, .Invalid
	}
	if options.backoff_base > 0 && options.backoff_cap < options.backoff_base {
		return {}, .Invalid
	}
	if !async_policy_endpoint_usable(options.endpoints[options.primary_endpoint], options.chain_id) {
		return {}, .Endpoint_Unavailable
	}
	for i in 0 ..< len(slots) {
		slots[i] = {}
	}
	return Async_Policy{slots = slots, options = options, next_logical_id = 1}, .Ok
}

// async_policy_submit reserves the first free slot for one logical operation
// and returns its initial Start_Attempt action. Stale generations, retry
// eligibility, group id and deadlines are recorded; no timer is armed until
// the caller asks for next_deadline. Status is no-op on Disabled/Invalid/Full/
// Overflow/Endpoint_Unavailable.
@(require_results)
async_policy_submit :: proc(
	policy: ^Async_Policy,
	request: Async_Policy_Request,
	now: u64,
) -> (Async_Policy_Action, Async_Policy_Status) {
	if !async_policy_enabled(policy) {
		return {}, .Disabled
	}
	if len(request.method) == 0 {
		return {}, .Invalid
	}
	free_index := -1
	for i in 0 ..< len(policy.slots) {
		if policy.slots[i].state == .Free {
			free_index = i
			break
		}
	}
	if free_index < 0 {
		return {}, .Full
	}
	if policy.next_logical_id == 0 {
		return {}, .Overflow
	}
	primary := policy.options.primary_endpoint
	if !async_policy_endpoint_usable(policy.options.endpoints[primary], policy.options.chain_id) {
		return {}, .Endpoint_Unavailable
	}
	logical_id := policy.next_logical_id
	if logical_id == max(u64) {
		policy.next_logical_id = 0
	} else {
		policy.next_logical_id = logical_id + 1
	}
	slot := &policy.slots[free_index]
	slot^ = Async_Policy_Slot{
		state                = .Starting,
		logical_id           = logical_id,
		group_id             = request.group_id,
		attempt              = 1,
		retries_done         = 0,
		retry_limit          = request.max_retries,
		retryable            = async_policy_method_retryable(request.method),
		has_op_deadline      = request.operation_timeout > 0,
		has_attempt_deadline = false,
		op_deadline          = async_policy_add_saturating(now, request.operation_timeout),
		attempt_timeout      = request.attempt_timeout,
		attempt_deadline     = 0,
		endpoint_index       = primary,
		next_endpoint_index  = primary,
		transport_id         = 0,
		retry_at             = 0,
	}
	return Async_Policy_Action{
		kind           = .Start_Attempt,
		reason         = .None,
		logical_id     = logical_id,
		group_id       = request.group_id,
		attempt        = 1,
		retry_index    = 0,
		endpoint_index = primary,
		transport_id   = 0,
		retry_at       = 0,
	}, .Ok
}

// async_policy_mark_started attaches transport_id to a Starting attempt and
// starts its per-attempt timeout. Expired operation deadlines return Terminal
// Operation_Timeout and free the slot (no handoff); mismatch returns Stale;
// zero transport id returns Invalid. Normal success returns None/Ok and no
// allocation.
@(require_results)
async_policy_mark_started :: proc(
	policy: ^Async_Policy,
	logical_id, attempt, transport_id, now: u64,
) -> (Async_Policy_Action, Async_Policy_Status) {
	if !async_policy_enabled(policy) {
		return {}, .Disabled
	}
	for i in 0 ..< len(policy.slots) {
		slot := &policy.slots[i]
		if slot.state == .Free || slot.logical_id != logical_id {
			continue
		}
		if slot.state != .Starting || slot.attempt != attempt {
			return {}, .Stale
		}
		if transport_id == 0 {
			return {}, .Invalid
		}
		if slot.has_op_deadline && now >= slot.op_deadline {
			return async_policy_terminal_action(slot, .Operation_Timeout), .Ok
		}
		slot.state = .Active
		slot.transport_id = transport_id
		if slot.attempt_timeout > 0 {
			slot.has_attempt_deadline = true
			slot.attempt_deadline = async_policy_add_saturating(now, slot.attempt_timeout)
		} else {
			slot.has_attempt_deadline = false
			slot.attempt_deadline = 0
		}
		return {}, .Ok
	}
	return {}, .Stale
}

@(private, require_results)
async_policy_terminal_action :: proc(slot: ^Async_Policy_Slot, reason: Async_Policy_Reason) -> Async_Policy_Action {
	action := Async_Policy_Action{
		kind           = .Terminal,
		reason         = reason,
		logical_id     = slot.logical_id,
		group_id       = slot.group_id,
		attempt        = slot.attempt,
		retry_index    = slot.retries_done,
		endpoint_index = slot.endpoint_index,
		transport_id   = slot.transport_id,
		retry_at       = 0,
	}
	slot^ = {}
	return action
}

@(private, require_results)
async_policy_find_active :: proc(
	policy: ^Async_Policy,
	logical_id, attempt, transport_id: u64,
) -> ^Async_Policy_Slot {
	for i in 0 ..< len(policy.slots) {
		slot := &policy.slots[i]
		if slot.state == .Active &&
			slot.logical_id == logical_id &&
			slot.attempt == attempt &&
			slot.transport_id == transport_id {
			return slot
		}
	}
	return nil
}

@(private, require_results)
async_policy_plan_retry :: proc(
	slot: ^Async_Policy_Slot,
	options: ^Async_Policy_Options,
	cause: Async_Policy_Reason,
	now: u64,
) -> (action: Async_Policy_Action, terminal_reason: Async_Policy_Reason, scheduled: bool) {
	if !slot.retryable {
		if cause == .Attempt_Timeout {
			return {}, .Attempt_Timeout, false
		}
		return {}, .Failed, false
	}
	if slot.retries_done >= slot.retry_limit || slot.attempt == max(u64) {
		if cause == .Attempt_Timeout {
			return {}, .Attempt_Timeout, false
		}
		return {}, .Retries_Exhausted, false
	}
	next_index, found := async_policy_next_endpoint(options, slot.endpoint_index)
	if !found {
		return {}, .Endpoint_Unavailable, false
	}
	delay := async_policy_backoff_delay(
		options.backoff_base,
		options.backoff_cap,
		slot.retries_done,
		options.jitter,
		slot.logical_id,
	)
	retry_at := async_policy_add_saturating(now, delay)
	old_attempt := slot.attempt
	old_transport := slot.transport_id
	slot.retries_done += 1
	slot.next_endpoint_index = next_index
	slot.state = .Backoff
	slot.transport_id = 0
	slot.has_attempt_deadline = false
	slot.attempt_deadline = 0
	slot.retry_at = retry_at
	return Async_Policy_Action{
		kind           = .Retry_Scheduled,
		reason         = cause,
		logical_id     = slot.logical_id,
		group_id       = slot.group_id,
		attempt        = old_attempt,
		retry_index    = slot.retries_done,
		endpoint_index = slot.endpoint_index,
		transport_id   = old_transport,
		retry_at       = retry_at,
	}, .None, true
}

// async_policy_on_event consumes one response or failure for an Active attempt.
// Only exact logical id, attempt generation and transport id match; operation
// deadline wins at now >= op deadline, then attempt deadline wins over the event
// result (even if the timer is late). Otherwise success/terminal failure emits
// Terminal, transient failure may Retry_Scheduled, stale/wrong events are Stale.
@(require_results)
async_policy_on_event :: proc(
	policy: ^Async_Policy,
	event: Async_Policy_Event,
	now: u64,
) -> (Async_Policy_Action, Async_Policy_Status) {
	if !async_policy_enabled(policy) {
		return {}, .Disabled
	}
	slot := async_policy_find_active(policy, event.logical_id, event.attempt, event.transport_id)
	if slot == nil {
		return {}, .Stale
	}
	if slot.has_op_deadline && now >= slot.op_deadline {
		return async_policy_terminal_action(slot, .Operation_Timeout), .Ok
	}
	if slot.has_attempt_deadline && now >= slot.attempt_deadline {
		action, terminal_reason, scheduled := async_policy_plan_retry(
			slot,
			&policy.options,
			.Attempt_Timeout,
			now,
		)
		if !scheduled {
			return async_policy_terminal_action(slot, terminal_reason), .Ok
		}
		return action, .Ok
	}
	if event.err == nil {
		return async_policy_terminal_action(slot, .Completed), .Ok
	}
	if !async_policy_error_is_transient(event.err) {
		return async_policy_terminal_action(slot, .Failed), .Ok
	}
	action, terminal_reason, scheduled := async_policy_plan_retry(
		slot,
		&policy.options,
		.Transient_Failure,
		now,
	)
	if !scheduled {
		return async_policy_terminal_action(slot, terminal_reason), .Ok
	}
	return action, .Ok
}

// async_policy_advance emits one due action for operation deadline, retry
// readiness or attempt timeout; call repeatedly at the same tick until Status
// None. Whole-operation deadline wins over simultaneous attempt expiry/retry.
// Backoff with a zero delay emits Retry_Scheduled then Start_Attempt in two
// calls, so callers always observe explicit transitions. No polling occurs.
@(require_results)
async_policy_advance :: proc(
	policy: ^Async_Policy,
	now: u64,
) -> (Async_Policy_Action, Async_Policy_Status) {
	if !async_policy_enabled(policy) {
		return {}, .Disabled
	}
	for i in 0 ..< len(policy.slots) {
		slot := &policy.slots[i]
		if slot.state == .Free {
			continue
		}
		if slot.has_op_deadline && now >= slot.op_deadline {
			return async_policy_terminal_action(slot, .Operation_Timeout), .Ok
		}
		if slot.state == .Backoff && now >= slot.retry_at {
			slot.attempt += 1
			slot.endpoint_index = slot.next_endpoint_index
			slot.state = .Starting
			slot.transport_id = 0
			slot.has_attempt_deadline = false
			slot.attempt_deadline = 0
			slot.retry_at = 0
			return Async_Policy_Action{
				kind           = .Start_Attempt,
				reason         = .None,
				logical_id     = slot.logical_id,
				group_id       = slot.group_id,
				attempt        = slot.attempt,
				retry_index    = slot.retries_done,
				endpoint_index = slot.endpoint_index,
				transport_id   = 0,
				retry_at       = 0,
			}, .Ok
		}
		if slot.state == .Active && slot.has_attempt_deadline && now >= slot.attempt_deadline {
			action, terminal_reason, scheduled := async_policy_plan_retry(
				slot,
				&policy.options,
				.Attempt_Timeout,
				now,
			)
			if !scheduled {
				return async_policy_terminal_action(slot, terminal_reason), .Ok
			}
			return action, .Ok
		}
	}
	return {}, .None
}

// async_policy_next_deadline returns the earliest tick at which advance may
// have work, or has_deadline=false when idle/disabled. Callers arm at most one
// host timer from this value and must not poll while false.
@(require_results)
async_policy_next_deadline :: proc(policy: ^Async_Policy) -> (deadline: u64, has_deadline: bool) {
	if !async_policy_enabled(policy) {
		return 0, false
	}
	best: u64
	found := false
	for i in 0 ..< len(policy.slots) {
		slot := &policy.slots[i]
		if slot.state == .Free {
			continue
		}
		if slot.has_op_deadline {
			if !found || slot.op_deadline < best {
				best = slot.op_deadline
				found = true
			}
		}
		if slot.state == .Active && slot.has_attempt_deadline {
			if !found || slot.attempt_deadline < best {
				best = slot.attempt_deadline
				found = true
			}
		}
		if slot.state == .Backoff {
			if !found || slot.retry_at < best {
				best = slot.retry_at
				found = true
			}
		}
	}
	return best, found
}

// async_policy_cancel cancels one logical operation idempotently and emits its
// single Terminal Cancelled action; a repeat returns NotFound and never emits
// again. Cancellation does not prove a request/notification was unsent: hosts
// must abort/ignore any attached transport id and keep write safety explicit.
@(require_results)
async_policy_cancel :: proc(
	policy: ^Async_Policy,
	logical_id: u64,
) -> (Async_Policy_Action, Async_Policy_Status) {
	if !async_policy_enabled(policy) {
		return {}, .Disabled
	}
	for i in 0 ..< len(policy.slots) {
		slot := &policy.slots[i]
		if slot.state != .Free && slot.logical_id == logical_id {
			return async_policy_terminal_action(slot, .Cancelled), .Ok
		}
	}
	return {}, .NotFound
}

// async_policy_cancel_group cancels one matching operation per call and emits
// its Terminal Cancelled action; call until Status None to cancel the whole
// group. Repeats emit no duplicate terminal events.
@(require_results)
async_policy_cancel_group :: proc(
	policy: ^Async_Policy,
	group_id: u64,
) -> (Async_Policy_Action, Async_Policy_Status) {
	if !async_policy_enabled(policy) {
		return {}, .Disabled
	}
	for i in 0 ..< len(policy.slots) {
		slot := &policy.slots[i]
		if slot.state != .Free && slot.group_id == group_id {
			return async_policy_terminal_action(slot, .Cancelled), .Ok
		}
	}
	return {}, .None
}
