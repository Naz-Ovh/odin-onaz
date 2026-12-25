package client

import "base:runtime"
import "core:strings"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Caller-driven sans-I/O UserOperation receipt tracker over ERC-7769
// eth_getUserOperationReceipt. No socket, thread, clock or temporary
// allocator is used: the host supplies monotonic timestamps, drives an
// rpc.Async_Session or browser adapter, and calls tracker_step to learn the
// next action. Identity fields pin the tracked operation and are passed to
// the receipt decoder; null results keep polling until deadline or max_polls.
// Timed_Out means the outcome is UNKNOWN and never implies a dropped or
// reverted operation. The tracker never re-signs or rebroadcasts.

DEFAULT_BUNDLER_TRACKER_POLL_INTERVAL_MS :: u64(1_000)

Bundler_Tracker_State :: enum u8 {
	Idle,
	Pending,
	Included_Success,
	Included_Reverted,
	Timed_Out,
	Cancelled,
	Failed,
}

Bundler_Tracker_Action_Kind :: enum u8 {
	None,
	Wait_Until,
	Send_Poll,
}

// Bundler_Tracker_Action is the host's next step. next_ms applies only to
// Wait_Until; Send_Poll means one poll may be prepared with
// tracker_prepare_poll or begun with tracker_begin_poll.
Bundler_Tracker_Action :: struct {
	kind:    Bundler_Tracker_Action_Kind,
	next_ms: u64,
}

// Bundler_Tracker_Config pins the tracked operation identity and bounds the
// poll schedule. deadline_ms is an absolute monotonic timestamp. A zero
// poll_interval_ms uses DEFAULT_BUNDLER_TRACKER_POLL_INTERVAL_MS; max_polls
// zero allows no poll and immediately ends at Timed_Out when stepped.
Bundler_Tracker_Config :: struct {
	user_op_hash:    types.Hash,
	entry_point:     types.Address,
	expected_sender: Maybe(types.Address),
	expected_nonce:  Maybe(types.U256),
	poll_interval_ms: u64,
	deadline_ms:     u64,
	max_polls:       u64,
}

// Bundler_Tracker is caller-owned bounded state. err is owned only while
// state is Failed and is released by tracker_destroy with the same allocator
// used for the failing completion.
Bundler_Tracker :: struct {
	state:           Bundler_Tracker_State,
	configured:      bool,
	user_op_hash:    types.Hash,
	entry_point:     types.Address,
	expected_sender: Maybe(types.Address),
	expected_nonce:  Maybe(types.U256),
	poll_interval_ms: u64,
	deadline_ms:     u64,
	max_polls:       u64,
	polls_started:   u64,
	next_poll_ms:    u64,
	now_ms:          u64,
	outstanding_id:  u64,
	poll_prepared:   bool,
	err:             rpc.Error,
}

@(private, require_results)
bundler_tracker_now :: proc(t: ^Bundler_Tracker, now_ms: u64) -> u64 {
	if now_ms > t.now_ms {
		t.now_ms = now_ms
	}
	return t.now_ms
}

@(private, require_results)
bundler_tracker_add_clamped :: proc(a, b: u64) -> u64 {
	if b > max(u64) - a {
		return max(u64)
	}
	return a + b
}

@(private, require_results)
bundler_tracker_timeout :: proc(t: ^Bundler_Tracker) -> Bundler_Tracker_Action {
	t.state = .Timed_Out
	t.next_poll_ms = 0
	t.poll_prepared = false
	return Bundler_Tracker_Action{kind = .None}
}

@(private)
bundler_tracker_fail :: proc(t: ^Bundler_Tracker, err: rpc.Error) {
	t.state = .Failed
	t.outstanding_id = 0
	t.next_poll_ms = 0
	t.poll_prepared = false
	t.err = err
}

@(private, require_results)
bundler_tracker_clone_error :: proc(
	err: rpc.Error,
	allocator: runtime.Allocator,
) -> (rpc.Error, bool) {
	if err == nil {
		return nil, true
	}
	switch value in err {
	case rpc.Rpc_Error:
		cloned, ok := async_read_rpc_error_clone(value, allocator)
		if !ok {
			return rpc.Decode_Error.Allocation_Failed, false
		}
		return cloned, true
	case rpc.Transport_Error:
		return value, true
	case rpc.Decode_Error:
		return value, true
	}
	return nil, false
}

@(private, require_results)
bundler_tracker_schedule_after_missing :: proc(
	t: ^Bundler_Tracker,
) -> Bundler_Tracker_Action {
	if t.now_ms >= t.deadline_ms || t.polls_started >= t.max_polls {
		return bundler_tracker_timeout(t)
	}
	next := bundler_tracker_add_clamped(t.now_ms, t.poll_interval_ms)
	if next > t.deadline_ms {
		next = t.deadline_ms
	}
	t.next_poll_ms = next
	return Bundler_Tracker_Action{kind = .Wait_Until, next_ms = next}
}

@(private, require_results)
bundler_tracker_handle_decoded :: proc(
	t: ^Bundler_Tracker,
	maybe: Maybe(rpc.User_Operation_Receipt),
	err: rpc.Error,
	allocator: runtime.Allocator,
) -> Bundler_Tracker_Action {
	if err != nil {
		bundler_tracker_fail(t, err)
		return Bundler_Tracker_Action{kind = .None}
	}
	receipt, has_receipt := maybe.?
	if !has_receipt {
		t.outstanding_id = 0
		return bundler_tracker_schedule_after_missing(t)
	}
	// success is the UserOperation outcome, never the outer tx status.
	reverted := !receipt.success
	rpc.user_operation_receipt_destroy(&receipt, allocator)
	t.outstanding_id = 0
	t.next_poll_ms = 0
	if reverted {
		t.state = .Included_Reverted
	} else {
		t.state = .Included_Success
	}
	return Bundler_Tracker_Action{kind = .None}
}

// tracker_init resets tracker to Idle with a pinned identity and bounded
// schedule. Destroy any owned error from a previous Failed tracker first.
tracker_init :: proc(t: ^Bundler_Tracker, config: Bundler_Tracker_Config) {
	if t == nil {
		return
	}
	interval := config.poll_interval_ms
	if interval == 0 {
		interval = DEFAULT_BUNDLER_TRACKER_POLL_INTERVAL_MS
	}
	t^ = Bundler_Tracker{
		state            = .Idle,
		configured       = true,
		user_op_hash     = config.user_op_hash,
		entry_point      = config.entry_point,
		expected_sender  = config.expected_sender,
		expected_nonce   = config.expected_nonce,
		poll_interval_ms = interval,
		deadline_ms      = config.deadline_ms,
		max_polls        = config.max_polls,
	}
}

// tracker_step consumes a monotonic timestamp and reports the next action.
// Idle becomes Pending and polls immediately; in-flight or early timers wait.
// Reaching deadline or max_polls transitions to Timed_Out (outcome unknown).
@(require_results)
tracker_step :: proc(t: ^Bundler_Tracker, now_ms: u64) -> Bundler_Tracker_Action {
	if t == nil || !t.configured {
		return Bundler_Tracker_Action{kind = .None}
	}
	if t.state != .Idle && t.state != .Pending {
		return Bundler_Tracker_Action{kind = .None}
	}
	now := bundler_tracker_now(t, now_ms)
	if now >= t.deadline_ms {
		return bundler_tracker_timeout(t)
	}
	if t.state == .Idle {
		t.state = .Pending
		t.next_poll_ms = 0
	}
	if t.outstanding_id != 0 || t.poll_prepared {
		return Bundler_Tracker_Action{kind = .Wait_Until, next_ms = t.deadline_ms}
	}
	if t.max_polls == 0 || t.polls_started >= t.max_polls {
		return bundler_tracker_timeout(t)
	}
	if now < t.next_poll_ms {
		return Bundler_Tracker_Action{kind = .Wait_Until, next_ms = t.next_poll_ms}
	}
	return Bundler_Tracker_Action{kind = .Send_Poll}
}

@(private, require_results)
bundler_tracker_poll_ready :: proc(t: ^Bundler_Tracker) -> bool {
	return t != nil && t.configured && t.state == .Pending &&
		t.outstanding_id == 0 && !t.poll_prepared &&
		t.polls_started < t.max_polls &&
		t.now_ms < t.deadline_ms && t.now_ms >= t.next_poll_ms
}

@(private)
bundler_tracker_poll_params :: proc(user: rawptr, b: ^strings.Builder) {
	t := (^Bundler_Tracker)(user)
	_ = rpc.param_hash(b, t.user_op_hash)
}

// tracker_prepare_poll marks one due poll prepared and returns the borrowed
// eth_getUserOperationReceipt adapter request (method/user/build). Keep the
// tracker unchanged until the adapter begin returns. Wrong state, early poll
// or an existing prepared/outstanding poll returns Decode_Error.Wrong_Type
// without mutation. Release a failed send with tracker_on_send_failed.
@(require_results)
tracker_prepare_poll :: proc(t: ^Bundler_Tracker) -> (Async_Read_Request, rpc.Error) {
	if !bundler_tracker_poll_ready(t) {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	t.poll_prepared = true
	return Async_Read_Request{
		method = rpc.USER_OPERATION_RECEIPT_METHOD,
		user   = t,
		build  = bundler_tracker_poll_params,
	}, nil
}

// tracker_on_sent records the adapter's nonzero id for the prepared poll. It
// consumes the prepared poll, marks it outstanding and counts one poll. Stale,
// zero or duplicate ids and unprepared calls return false with no mutation.
@(require_results)
tracker_on_sent :: proc(t: ^Bundler_Tracker, id: u64) -> bool {
	if t == nil || id == 0 || !t.poll_prepared {
		return false
	}
	if t.state != .Pending || t.outstanding_id != 0 ||
	   t.now_ms >= t.deadline_ms || t.polls_started >= t.max_polls {
		return false
	}
	t.poll_prepared = false
	t.outstanding_id = id
	t.polls_started += 1
	t.next_poll_ms = 0
	return true
}

// tracker_on_send_failed releases a prepared poll whose adapter begin failed.
// The tracker stays Pending without consuming a poll, so a later step can
// prepare again. It returns false when no poll was prepared.
@(require_results)
tracker_on_send_failed :: proc(t: ^Bundler_Tracker) -> bool {
	if t == nil || !t.poll_prepared {
		return false
	}
	t.poll_prepared = false
	return true
}

// tracker_begin_poll starts one eth_getUserOperationReceipt request on s for
// the pinned hash through the same prepare/on_sent steps. The caller owns and
// deletes body with allocator. Wrong state, early calls, exhausted polls and
// in-flight requests are rejected without consuming a session id or changing
// tracker state.
@(require_results)
tracker_begin_poll :: proc(
	t: ^Bundler_Tracker,
	s: ^rpc.Async_Session,
	allocator := context.allocator,
) -> (u64, []u8, rpc.Error) {
	req, perr := tracker_prepare_poll(t)
	if perr != nil {
		return 0, nil, perr
	}
	id, body, berr := rpc.async_begin_builder(
		s, req.method, req.user, req.build, allocator,
	)
	if berr != nil {
		_ = tracker_on_send_failed(t)
		return 0, nil, berr
	}
	if !tracker_on_sent(t, id) {
		_ = rpc.async_cancel(s, id)
		delete(body, allocator)
		_ = tracker_on_send_failed(t)
		return 0, nil, rpc.Decode_Error.Wrong_Type
	}
	return id, body, nil
}

// tracker_complete_poll consumes the matching outstanding session id and raw
// JSON-RPC response, decoding with the pinned identity. Stale ids return
// false without touching the session or state. A low-level response error is
// stored owned in the tracker and transitions to Failed; null schedules the
// next poll. The returned action is the updated next step.
@(require_results)
tracker_complete_poll :: proc(
	t: ^Bundler_Tracker,
	s: ^rpc.Async_Session,
	id: u64,
	response: string,
	now_ms: u64,
	allocator := context.allocator,
) -> (Bundler_Tracker_Action, bool) {
	if t == nil || id == 0 || t.outstanding_id == 0 || id != t.outstanding_id {
		return Bundler_Tracker_Action{kind = .None}, false
	}
	now := bundler_tracker_now(t, now_ms)
	if t.state != .Pending {
		if s != nil {
			_ = rpc.async_cancel(s, id)
		}
		t.outstanding_id = 0
		return Bundler_Tracker_Action{kind = .None}, false
	}
	if now >= t.deadline_ms {
		if s != nil {
			_ = rpc.async_cancel(s, id)
		}
		t.outstanding_id = 0
		return bundler_tracker_timeout(t), true
	}
	maybe, err := rpc.async_get_user_operation_receipt_complete(
		s,
		id,
		response,
		t.user_op_hash,
		t.entry_point,
		t.expected_sender,
		t.expected_nonce,
		allocator,
	)
	action := bundler_tracker_handle_decoded(t, maybe, err, allocator)
	return action, true
}

// tracker_decode_poll is the browser-adapter variant: it decodes a borrowed
// raw result for the matching outstanding id without touching a session.
// Null keeps Pending and schedules the next poll, an identity/decode error
// transitions to Failed, and stale ids return false with no state change.
@(require_results)
tracker_decode_poll :: proc(
	t: ^Bundler_Tracker,
	id: u64,
	raw_result: string,
	now_ms: u64,
	allocator := context.allocator,
) -> (Bundler_Tracker_Action, bool) {
	if t == nil || id == 0 || t.outstanding_id == 0 || id != t.outstanding_id {
		return Bundler_Tracker_Action{kind = .None}, false
	}
	now := bundler_tracker_now(t, now_ms)
	if t.state != .Pending {
		t.outstanding_id = 0
		return Bundler_Tracker_Action{kind = .None}, false
	}
	if now >= t.deadline_ms {
		t.outstanding_id = 0
		return bundler_tracker_timeout(t), true
	}
	maybe, err := rpc.decode_result_user_operation_receipt(
		raw_result,
		t.user_op_hash,
		t.entry_point,
		t.expected_sender,
		t.expected_nonce,
		allocator,
	)
	action := bundler_tracker_handle_decoded(t, maybe, err, allocator)
	return action, true
}

// tracker_fail_poll records a borrowed browser Adapter_Event.err for the
// matching outstanding id as an owned Failed error. Stale ids return false.
@(require_results)
tracker_fail_poll :: proc(
	t: ^Bundler_Tracker,
	id: u64,
	err: rpc.Error,
	now_ms: u64,
	allocator := context.allocator,
) -> bool {
	if t == nil || id == 0 || t.outstanding_id == 0 || id != t.outstanding_id {
		return false
	}
	now := bundler_tracker_now(t, now_ms)
	if t.state != .Pending {
		t.outstanding_id = 0
		return false
	}
	if now >= t.deadline_ms {
		t.outstanding_id = 0
		_ = bundler_tracker_timeout(t)
		return true
	}
	owned, ok := bundler_tracker_clone_error(err, allocator)
	if !ok || owned == nil {
		owned = rpc.Decode_Error.Allocation_Failed
	}
	bundler_tracker_fail(t, owned)
	return true
}

// tracker_cancel abandons active tracking, cancels the outstanding session id
// when present, and transitions Idle or Pending to Cancelled. Late replies are
// rejected. A Timed_Out tracker only cleans up its outstanding session id.
@(require_results)
tracker_cancel :: proc(t: ^Bundler_Tracker, s: ^rpc.Async_Session) -> bool {
	if t == nil {
		return false
	}
	if t.state == .Timed_Out {
		t.poll_prepared = false
		if t.outstanding_id != 0 {
			if s != nil {
				_ = rpc.async_cancel(s, t.outstanding_id)
			}
			t.outstanding_id = 0
		}
		return false
	}
	if t.state != .Idle && t.state != .Pending {
		return false
	}
	if t.state == .Idle && !t.configured {
		return false
	}
	if t.outstanding_id != 0 {
		if s != nil {
			_ = rpc.async_cancel(s, t.outstanding_id)
		}
		t.outstanding_id = 0
	}
	t.poll_prepared = false
	t.state = .Cancelled
	t.next_poll_ms = 0
	return true
}

// tracker_destroy releases any owned Failed rpc.Error and zeroes the tracker.
// Safe on nil, zero and repeated calls. Does not touch an Async_Session.
tracker_destroy :: proc(t: ^Bundler_Tracker, allocator := context.allocator) {
	if t == nil {
		return
	}
	if t.err != nil {
		rpc.error_destroy(&t.err, allocator)
	}
	t^ = {}
}
