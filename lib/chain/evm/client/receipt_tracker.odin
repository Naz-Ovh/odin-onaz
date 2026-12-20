package client

import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Sans-I/O receipt confirmation state machine. Feed events with caller
// timestamps and perform the returned actions; no clock, sleep, I/O or
// allocation happens here. Zero value is idle; state is bounded and small.

DEFAULT_RECEIPT_POLL_INTERVAL_MS :: u64(1000)

Receipt_Head_Source :: enum u8 {
	Request,
	Push,
}

Receipt_Tracker_State :: enum u8 {
	Idle,
	Awaiting_Receipt,
	Waiting_Receipt_Retry,
	Awaiting_Head,
	Waiting_Head,
	Awaiting_Recheck,
	Confirmed,
	Timed_Out,
	Cancelled,
}

Receipt_Action_Kind :: enum u8 {
	None,
	Request_Receipt,
	Request_Head,
	Wait,
	Confirmed,
	Timed_Out,
	Cancelled,
}

// Receipt_Action is the single next step for the host. request_id and
// wait_until_ms apply to requests and waits; block fields to Confirmed.
Receipt_Action :: struct {
	kind:          Receipt_Action_Kind,
	request_id:    u64,
	wait_until_ms: u64,
	block_number:  u64,
	block_hash:    types.Hash,
}

Receipt_Tracker_Config :: struct {
	tx_hash:          types.Hash,
	confirmations:    u64,
	poll_interval_ms: u64,
	deadline_ms:      u64,
	head_source:      Receipt_Head_Source,
}

Receipt_Tracker :: struct {
	state:           Receipt_Tracker_State,
	head_source:     Receipt_Head_Source,
	tx_hash:         types.Hash,
	candidate_hash:  types.Hash,
	poll_interval_ms: u64,
	deadline_ms:     u64,
	now_ms:          u64,
	wait_until_ms:   u64,
	next_request_id: u64,
	outstanding_id:  u64,
	candidate_block: u64,
	head_number:     u64,
	confirmations:   u64,
	has_candidate:   bool,
	head_known:      bool,
}

// Receipt_Snapshot is the receipt identity the tracker needs; the caller
// keeps ownership of the full receipt and its logs.
Receipt_Snapshot :: struct {
	tx_hash:      types.Hash,
	block_number: u64,
	block_hash:   types.Hash,
}

// Receipt_Event reports the answer to a receipt request. request_id must
// be the id from Request_Receipt; receipt nil means RPC returned null.
Receipt_Event :: struct {
	request_id: u64,
	now_ms:     u64,
	receipt:    Maybe(Receipt_Snapshot),
}

// Head_Event reports a head response (request_id > 0) or a pushed head
// (request_id == 0). number is the canonical chain head height.
Head_Event :: struct {
	request_id: u64,
	now_ms:     u64,
	number:     u64,
}

// receipt_snapshot_from_rpc borrows an rpc.Receipt and returns the minimal
// snapshot; nil when receipt is null or lacks block identity fields.
receipt_snapshot_from_rpc :: proc(receipt: Maybe(rpc.Receipt)) -> Maybe(Receipt_Snapshot) {
	rec, ok := receipt.?
	if !ok {
		return nil
	}
	block_number, has_number := rec.block_number.?
	block_hash, has_hash := rec.block_hash.?
	if !has_number || !has_hash {
		return nil
	}
	return Receipt_Snapshot{
		tx_hash      = rec.transaction_hash,
		block_number = block_number,
		block_hash   = block_hash,
	}
}

// receipt_tracker_make_deadline adds timeout_ms to now_ms without wrapping;
// ok is false on overflow.
receipt_tracker_make_deadline :: proc(now_ms, timeout_ms: u64) -> (deadline_ms: u64, ok: bool) {
	if timeout_ms > max(u64) - now_ms {
		return max(u64), false
	}
	return now_ms + timeout_ms, true
}

@(private)
receipt_add_clamped :: proc(a, b: u64) -> u64 {
	if b > max(u64) - a {
		return max(u64)
	}
	return a + b
}

@(private)
receipt_depth_ok :: proc(head, block, confirmations: u64) -> bool {
	if head < block {
		return false
	}
	// confirmations is normalized to >= 1, so no underflow or overflow.
	return head - block >= confirmations - 1
}

@(private)
receipt_tracker_terminal :: proc(state: Receipt_Tracker_State) -> bool {
	switch state {
	case .Idle, .Confirmed, .Timed_Out, .Cancelled:
		return true
	case .Awaiting_Receipt, .Waiting_Receipt_Retry, .Awaiting_Head, .Waiting_Head, .Awaiting_Recheck:
		return false
	}
	return true
}

// receipt_tracker_now clamps caller timestamps to stay monotonic.
@(private)
receipt_tracker_now :: proc(t: ^Receipt_Tracker, now_ms: u64) -> u64 {
	if now_ms > t.now_ms {
		t.now_ms = now_ms
	}
	return t.now_ms
}

@(private)
receipt_wait_action :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	switch t.state {
	case .Idle, .Confirmed, .Timed_Out, .Cancelled:
		return {}
	case .Waiting_Receipt_Retry:
		if t.outstanding_id != 0 || t.head_source == .Push {
			return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
		}
		return Receipt_Action{kind = .Wait, wait_until_ms = t.wait_until_ms}
	case .Waiting_Head:
		if t.outstanding_id != 0 || t.head_source == .Push {
			return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
		}
		return Receipt_Action{kind = .Wait, wait_until_ms = t.wait_until_ms}
	case .Awaiting_Receipt, .Awaiting_Head, .Awaiting_Recheck:
		return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
	}
	return {}
}

@(private)
receipt_finish_timeout :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	t.state = .Timed_Out
	t.outstanding_id = 0
	t.has_candidate = false
	return Receipt_Action{kind = .Timed_Out, wait_until_ms = t.deadline_ms}
}

@(private)
receipt_finish_confirmed :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	action := Receipt_Action{
		kind         = .Confirmed,
		block_number = t.candidate_block,
		block_hash   = t.candidate_hash,
	}
	t.state = .Confirmed
	t.outstanding_id = 0
	t.has_candidate = false
	return action
}

@(private)
receipt_issue_request :: proc(
	t: ^Receipt_Tracker,
	kind: Receipt_Action_Kind,
	next_state: Receipt_Tracker_State,
) -> Receipt_Action {
	if t.next_request_id == 0 {
		// Request id space is exhausted: never wrap into stale id reuse.
		return receipt_finish_timeout(t)
	}
	id := t.next_request_id
	if id == max(u64) {
		t.next_request_id = 0
	} else {
		t.next_request_id = id + 1
	}
	t.outstanding_id = id
	t.state = next_state
	t.wait_until_ms = t.deadline_ms
	return Receipt_Action{
		kind          = kind,
		request_id    = id,
		wait_until_ms = t.deadline_ms,
	}
}

@(private)
receipt_schedule_poll :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	if t.now_ms >= t.deadline_ms {
		return receipt_finish_timeout(t)
	}
	next := receipt_add_clamped(t.now_ms, t.poll_interval_ms)
	if next > t.deadline_ms {
		next = t.deadline_ms
	}
	t.wait_until_ms = next
	return Receipt_Action{kind = .Wait, wait_until_ms = next}
}

@(private)
receipt_schedule_missing :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	if t.now_ms >= t.deadline_ms {
		return receipt_finish_timeout(t)
	}
	if t.head_source == .Push {
		// Push mode retries only on a new pushed head, never on a timer.
		t.wait_until_ms = t.deadline_ms
		return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
	}
	return receipt_schedule_poll(t)
}

@(private)
receipt_begin_head_phase :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	if t.now_ms >= t.deadline_ms {
		return receipt_finish_timeout(t)
	}
	switch t.head_source {
	case .Request:
		return receipt_issue_request(t, .Request_Head, .Awaiting_Head)
	case .Push:
		t.state = .Waiting_Head
		t.wait_until_ms = t.deadline_ms
		return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
	}
	return {}
}

@(private)
receipt_handle_candidate :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	if t.confirmations <= 1 {
		// Always re-verify the receipt before confirming.
		return receipt_issue_request(t, .Request_Receipt, .Awaiting_Recheck)
	}
	if t.head_known &&
	   receipt_depth_ok(t.head_number, t.candidate_block, t.confirmations) {
		return receipt_issue_request(t, .Request_Receipt, .Awaiting_Recheck)
	}
	return receipt_begin_head_phase(t)
}

@(private)
receipt_handle_head_update :: proc(t: ^Receipt_Tracker, number: u64) -> Receipt_Action {
	t.head_known = true
	t.head_number = number
	if t.has_candidate && t.candidate_block > number {
		// The chain head is below the receipt block: the receipt was reorged.
		t.has_candidate = false
		t.outstanding_id = 0
		t.state = .Waiting_Receipt_Retry
		switch t.head_source {
		case .Push:
			return receipt_issue_request(t, .Request_Receipt, .Awaiting_Receipt)
		case .Request:
			return receipt_schedule_poll(t)
		}
	}
	if !t.has_candidate && t.head_source == .Push && t.state == .Waiting_Receipt_Retry {
		// One receipt attempt per fresh pushed head while the receipt is
		// missing; outstanding requests are never repeated.
		return receipt_issue_request(t, .Request_Receipt, .Awaiting_Receipt)
	}
	if t.has_candidate && t.confirmations > 1 {
		depth_ok := receipt_depth_ok(number, t.candidate_block, t.confirmations)
		switch t.state {
		case .Waiting_Head:
			if depth_ok {
				return receipt_issue_request(t, .Request_Receipt, .Awaiting_Recheck)
			}
			if t.head_source == .Request {
				return receipt_schedule_poll(t)
			}
		case .Awaiting_Head:
			if depth_ok {
				// A pushed head supersedes the outstanding head request.
				t.outstanding_id = 0
				return receipt_issue_request(t, .Request_Receipt, .Awaiting_Recheck)
			}
		case .Idle, .Awaiting_Receipt, .Waiting_Receipt_Retry, .Awaiting_Recheck,
		     .Confirmed, .Timed_Out, .Cancelled:
		}
	}
	return receipt_wait_action(t)
}

@(private)
receipt_handle_missing :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	t.has_candidate = false
	// A missing receipt is evidence the previously observed head may be stale.
	t.head_known = false
	t.head_number = 0
	t.state = .Waiting_Receipt_Retry
	return receipt_schedule_missing(t)
}

// receipt_tracker_start begins tracking tx_hash. Requires now_ms <
// deadline_ms; an active tracker is left unchanged. Request ids stay
// monotonic across restarts, so late responses from an old run are stale.
@(require_results)
receipt_tracker_start :: proc(
	t: ^Receipt_Tracker,
	config: Receipt_Tracker_Config,
	now_ms: u64,
) -> Receipt_Action {
	if t == nil {
		return {}
	}
	switch t.state {
	case .Awaiting_Receipt, .Waiting_Receipt_Retry, .Awaiting_Head, .Waiting_Head, .Awaiting_Recheck:
		return receipt_wait_action(t)
	case .Idle, .Confirmed, .Timed_Out, .Cancelled:
	}
	next_id := t.next_request_id
	if t.state == .Idle && next_id == 0 {
		next_id = 1
	}
	poll := config.poll_interval_ms
	if poll == 0 {
		poll = DEFAULT_RECEIPT_POLL_INTERVAL_MS
	}
	confirmations := config.confirmations
	if confirmations == 0 {
		confirmations = 1
	}
	t^ = Receipt_Tracker{
		tx_hash           = config.tx_hash,
		poll_interval_ms  = poll,
		deadline_ms       = config.deadline_ms,
		now_ms            = now_ms,
		next_request_id   = next_id,
		confirmations     = confirmations,
		head_source       = config.head_source,
	}
	if now_ms >= config.deadline_ms {
		return receipt_finish_timeout(t)
	}
	return receipt_issue_request(t, .Request_Receipt, .Awaiting_Receipt)
}

// receipt_tracker_on_receipt consumes a receipt response. Responses whose
// request_id is not the current outstanding receipt request are stale and
// leave state untouched.
@(require_results)
receipt_tracker_on_receipt :: proc(t: ^Receipt_Tracker, event: Receipt_Event) -> Receipt_Action {
	if t == nil || receipt_tracker_terminal(t.state) {
		return {}
	}
	now := receipt_tracker_now(t, event.now_ms)
	if now >= t.deadline_ms {
		return receipt_finish_timeout(t)
	}
	if t.state != .Awaiting_Receipt && t.state != .Awaiting_Recheck {
		return receipt_wait_action(t)
	}
	if t.outstanding_id == 0 || event.request_id != t.outstanding_id {
		return receipt_wait_action(t)
	}
	state := t.state
	t.outstanding_id = 0

	observed, has_receipt := event.receipt.?
	if !has_receipt || observed.tx_hash != t.tx_hash {
		return receipt_handle_missing(t)
	}

	switch state {
	case .Awaiting_Receipt:
		t.has_candidate = true
		t.candidate_block = observed.block_number
		t.candidate_hash = observed.block_hash
		return receipt_handle_candidate(t)
	case .Awaiting_Recheck:
		same := t.has_candidate &&
		        observed.block_number == t.candidate_block &&
		        observed.block_hash == t.candidate_hash
		if !same {
			// A reorg changed the receipt: old head evidence is stale, so
			// re-verify the new candidate and require fresh head evidence.
			t.head_known = false
			t.head_number = 0
			t.has_candidate = true
			t.candidate_block = observed.block_number
			t.candidate_hash = observed.block_hash
			return receipt_handle_candidate(t)
		}
		depth_ok := t.confirmations <= 1 ||
		            (t.head_known &&
		             receipt_depth_ok(t.head_number, t.candidate_block, t.confirmations))
		if depth_ok {
			return receipt_finish_confirmed(t)
		}
		return receipt_begin_head_phase(t)
	case .Idle, .Waiting_Receipt_Retry, .Awaiting_Head, .Waiting_Head,
	     .Confirmed, .Timed_Out, .Cancelled:
		return receipt_wait_action(t)
	}
	return {}
}

// receipt_tracker_on_new_head consumes a head RPC response (request_id > 0)
// or an unsolicited pushed head (request_id == 0). Stale head responses are
// ignored without changing state.
@(require_results)
receipt_tracker_on_new_head :: proc(t: ^Receipt_Tracker, event: Head_Event) -> Receipt_Action {
	if t == nil || receipt_tracker_terminal(t.state) {
		return {}
	}
	now := receipt_tracker_now(t, event.now_ms)
	if now >= t.deadline_ms {
		return receipt_finish_timeout(t)
	}
	if event.request_id != 0 {
		if t.state != .Awaiting_Head || t.outstanding_id == 0 ||
		   event.request_id != t.outstanding_id {
			return receipt_wait_action(t)
		}
		t.outstanding_id = 0
		t.state = .Waiting_Head
	}
	return receipt_handle_head_update(t, event.number)
}

// receipt_tracker_on_tick consumes the caller timer firing at now_ms. While
// a request is outstanding it never repeats the RPC; only the deadline can
// end the wait.
@(require_results)
receipt_tracker_on_tick :: proc(t: ^Receipt_Tracker, now_ms: u64) -> Receipt_Action {
	if t == nil || receipt_tracker_terminal(t.state) {
		return {}
	}
	now := receipt_tracker_now(t, now_ms)
	if now >= t.deadline_ms {
		return receipt_finish_timeout(t)
	}
	if t.outstanding_id != 0 {
		return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
	}
	switch t.state {
	case .Waiting_Receipt_Retry:
		switch t.head_source {
		case .Request:
			if now < t.wait_until_ms {
				return Receipt_Action{kind = .Wait, wait_until_ms = t.wait_until_ms}
			}
			return receipt_issue_request(t, .Request_Receipt, .Awaiting_Receipt)
		case .Push:
			// Push mode has no periodic receipt retry timer.
			return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
		}
	case .Waiting_Head:
		switch t.head_source {
		case .Request:
			if now < t.wait_until_ms {
				return Receipt_Action{kind = .Wait, wait_until_ms = t.wait_until_ms}
			}
			return receipt_issue_request(t, .Request_Head, .Awaiting_Head)
		case .Push:
			return Receipt_Action{kind = .Wait, wait_until_ms = t.deadline_ms}
		}
	case .Idle, .Awaiting_Receipt, .Awaiting_Head, .Awaiting_Recheck,
	     .Confirmed, .Timed_Out, .Cancelled:
		return receipt_wait_action(t)
	}
	return {}
}

// receipt_tracker_cancel abandons active work and invalidates any
// outstanding request id; late responses are ignored.
@(require_results)
receipt_tracker_cancel :: proc(t: ^Receipt_Tracker) -> Receipt_Action {
	if t == nil || receipt_tracker_terminal(t.state) {
		return {}
	}
	t.outstanding_id = 0
	t.has_candidate = false
	t.state = .Cancelled
	return Receipt_Action{kind = .Cancelled}
}
