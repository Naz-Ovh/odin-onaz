package evm_rpc

import "core:testing"

@(test)
test_async_policy_failover_reused_transport_id_stale_events :: proc(t: ^testing.T) {
	a0: Async_Policy_Action
	retry: Async_Policy_Action
	terminal: Async_Policy_Action
	endpoints := [2]Async_Policy_Endpoint{
		{chain_id = 1, verified = true},
		{chain_id = 1, verified = true},
	}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(slots[:], async_policy_test_options(endpoints[:]))
	testing.expect(t, status == .Ok)
	s0, e0 := async_session_init(2)
	testing.expect(t, e0 == nil)
	defer async_session_destroy(&s0)
	s1, e1 := async_session_init(2)
	testing.expect(t, e1 == nil)
	defer async_session_destroy(&s1)

	a0, status = async_policy_submit(&p, async_policy_test_request("eth_getBalance", max_retries = 1), 0)
	testing.expect(t, status == .Ok && a0.endpoint_index == 0)
	id0, req0, berr0 := async_begin(&s0, "eth_getBalance", `["latest"]`)
	testing.expect(t, berr0 == nil && id0 == 1)
	async_policy_test_delete_bytes(req0)
	testing.expect(t, async_policy_test_mark_ok(&p, a0.logical_id, 1, id0, 0))

	wrong, st := async_policy_on_event(&p, Async_Policy_Event{logical_id = a0.logical_id + 1, attempt = 1, transport_id = id0}, 5)
	testing.expect(t, st == .Stale && wrong.kind == .None)
	wrong, st = async_policy_on_event(&p, Async_Policy_Event{logical_id = a0.logical_id, attempt = 2, transport_id = id0}, 5)
	testing.expect(t, st == .Stale && wrong.kind == .None)
	wrong, st = async_policy_on_event(&p, Async_Policy_Event{logical_id = a0.logical_id, attempt = 1, transport_id = 2}, 5)
	testing.expect(t, st == .Stale && wrong.kind == .None)
	testing.expect_value(t, async_session_len(&s0), 1)

	retry, status = async_policy_on_event(&p, Async_Policy_Event{
		logical_id = a0.logical_id, attempt = 1, transport_id = id0, err = Transport_Error.Http_Failed,
	}, 10)
	testing.expect(t, status == .Ok && retry.kind == .Retry_Scheduled)
	testing.expect(t, retry.reason == .Transient_Failure && retry.endpoint_index == 0)
	testing.expect(t, retry.transport_id == 1 && retry.retry_at == 10)
	old_fail: Error = Transport_Error.Http_Failed
	testing.expect(t, async_fail(&s0, id0, old_fail) == Transport_Error.Http_Failed)
	testing.expect_value(t, async_session_len(&s0), 0)

	duplicate, dup_st := async_policy_on_event(&p, Async_Policy_Event{
		logical_id = a0.logical_id, attempt = 1, transport_id = id0, err = Transport_Error.Http_Failed,
	}, 11)
	testing.expect(t, dup_st == .Stale && duplicate.kind == .None)
	next_action, advance_st := async_policy_advance(&p, 10)
	testing.expect(t, advance_st == .Ok && next_action.kind == .Start_Attempt)
	testing.expect(t, next_action.endpoint_index == 1 && next_action.attempt == 2)
	id1, req1, berr1 := async_begin(&s1, "eth_getBalance", `["latest"]`)
	testing.expect(t, berr1 == nil && id1 == 1)
	async_policy_test_delete_bytes(req1)
	testing.expect(t, async_policy_test_mark_ok(&p, a0.logical_id, 2, id1, 10))

	// Same transport id 1 exists on the new endpoint; the old attempt
	// generation must be rejected before the host touches session 1.
	late, late_st := async_policy_on_event(&p, Async_Policy_Event{
		logical_id = a0.logical_id, attempt = 1, transport_id = id1, err = Transport_Error.Http_Failed,
	}, 12)
	testing.expect(t, late_st == .Stale && late.kind == .None)
	testing.expect(t, async_session_contains(&s1, id1))
	testing.expect_value(t, async_session_len(&s1), 1)

	terminal, status = async_policy_on_event(&p, Async_Policy_Event{
		logical_id = a0.logical_id, attempt = 2, transport_id = id1,
	}, 20)
	testing.expect(t, status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Completed && terminal.endpoint_index == 1)
	raw, complete_err := async_complete(&s1, id1, `{"jsonrpc":"2.0","id":1,"result":"0x2a"}`)
	testing.expect(t, complete_err == nil)
	async_policy_test_delete_string(raw)
	duplicate, dup_st = async_policy_on_event(&p, Async_Policy_Event{
		logical_id = a0.logical_id, attempt = 2, transport_id = id1,
	}, 21)
	testing.expect(t, dup_st == .Stale && duplicate.kind == .None)
}

@(test)
test_async_policy_attempt_timeout_retries_then_terminal :: proc(t: ^testing.T) {
	start: Async_Policy_Action
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(
			endpoints[:],
			backoff_base = 50,
			backoff_cap = 500,
		),
	)
	testing.expect(t, status == .Ok)

	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)

	start, status = async_policy_submit(
		&p,
		async_policy_test_request(
			"eth_chainId",
			group_id = 3,
			attempt_timeout = 100,
			operation_timeout = 1000,
			max_retries = 1,
		),
		0,
	)
	testing.expect(t, status == .Ok && start.kind == .Start_Attempt)
	id, req, berr := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr == nil && id == 1)
	async_policy_test_delete_bytes(req)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, id, 0))
	deadline, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == 100)

	none_action, none_status := async_policy_advance(&p, 99)
	testing.expect(t, none_status == .None && none_action.kind == .None)
	retry, retry_status := async_policy_advance(&p, 100)
	testing.expect(t, retry_status == .Ok && retry.kind == .Retry_Scheduled)
	testing.expect(t, retry.reason == .Attempt_Timeout)
	testing.expect_value(t, retry.attempt, u64(1))
	testing.expect_value(t, retry.retry_index, u32(1))
	testing.expect_value(t, retry.transport_id, u64(1))
	testing.expect_value(t, retry.retry_at, u64(150))
	testing.expect(t, async_cancel(&session, id))
	deadline, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == 150)

	next_action, next_status := async_policy_advance(&p, 149)
	testing.expect(t, next_status == .None && next_action.kind == .None)
	next_action, next_status = async_policy_advance(&p, 150)
	testing.expect(t, next_status == .Ok && next_action.kind == .Start_Attempt)
	testing.expect_value(t, next_action.attempt, u64(2))
	testing.expect_value(t, next_action.retry_index, u32(1))
	id2, req2, berr2 := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr2 == nil && id2 == 2)
	async_policy_test_delete_bytes(req2)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 2, id2, 150))
	deadline, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == 250)
	terminal, terminal_status := async_policy_advance(&p, 250)
	testing.expect(t, terminal_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Attempt_Timeout)
	testing.expect_value(t, terminal.attempt, u64(2))
	testing.expect_value(t, terminal.retry_index, u32(1))
	testing.expect_value(t, terminal.transport_id, u64(2))
	_, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
	testing.expect(t, async_cancel(&session, id2))
}

@(test)
test_async_policy_operation_deadline_precedence :: proc(t: ^testing.T) {
	start: Async_Policy_Action
	start2: Async_Policy_Action
	start3: Async_Policy_Action
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(
			endpoints[:],
			backoff_base = 50,
			backoff_cap = 500,
		),
	)
	testing.expect(t, status == .Ok)

	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)

	// Attempt timeout schedules a retry that would land after the whole
	// operation deadline: the deadline wins exactly at tick 120.
	start, status = async_policy_submit(
		&p,
		async_policy_test_request(
			"eth_chainId",
			attempt_timeout = 100,
			operation_timeout = 120,
			max_retries = 2,
		),
		0,
	)
	testing.expect(t, status == .Ok)
	id, req, berr := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr == nil)
	async_policy_test_delete_bytes(req)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, id, 0))
	retry, retry_status := async_policy_advance(&p, 100)
	testing.expect(t, retry_status == .Ok && retry.kind == .Retry_Scheduled)
	testing.expect(t, retry.reason == .Attempt_Timeout && retry.retry_at == 150)
	deadline, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == 120)
	none_action, none_status := async_policy_advance(&p, 119)
	testing.expect(t, none_status == .None && none_action.kind == .None)
	terminal, terminal_status := async_policy_advance(&p, 120)
	testing.expect(t, terminal_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Operation_Timeout)
	testing.expect_value(t, terminal.attempt, u64(1))
	testing.expect(t, async_cancel(&session, id))

	// Operation deadline wins while an attempt is still active.
	start2, status = async_policy_submit(
		&p,
		async_policy_test_request(
			"eth_chainId",
			attempt_timeout = 1000,
			operation_timeout = 50,
		),
		200,
	)
	testing.expect(t, status == .Ok)
	id2, req2, berr2 := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr2 == nil)
	async_policy_test_delete_bytes(req2)
	testing.expect(t, async_policy_test_mark_ok(&p, start2.logical_id, 1, id2, 200))
	terminal, terminal_status = async_policy_advance(&p, 250)
	testing.expect(t, terminal_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Operation_Timeout)
	testing.expect_value(t, terminal.attempt, u64(1))
	testing.expect(t, async_cancel(&session, id2))

	// Saturated operation deadline does not wrap around.
	start3, status = async_policy_submit(
		&p,
		async_policy_test_request(
			"eth_chainId",
			operation_timeout = 100,
		),
		max(u64) - 10,
	)
	testing.expect(t, status == .Ok)
	deadline, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == max(u64))
	none_action, none_status = async_policy_advance(&p, max(u64) - 1)
	testing.expect(t, none_status == .None && none_action.kind == .None)
	terminal, terminal_status = async_policy_advance(&p, max(u64))
	testing.expect(t, terminal_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Operation_Timeout)
	testing.expect_value(t, terminal.logical_id, start3.logical_id)
}

@(test)
test_async_policy_cancel_idempotent_late_events :: proc(t: ^testing.T) {
	start: Async_Policy_Action
	active: Async_Policy_Action
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(slots[:], async_policy_test_options(endpoints[:]))
	testing.expect(t, status == .Ok)

	start, status = async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", group_id = 10),
		0,
	)
	testing.expect(t, status == .Ok)
	cancelled, cancel_status := async_policy_cancel(&p, start.logical_id)
	testing.expect(t, cancel_status == .Ok && cancelled.kind == .Terminal)
	testing.expect(t, cancelled.reason == .Cancelled && cancelled.group_id == 10)
	testing.expect_value(t, cancelled.transport_id, u64(0))
	repeat, repeat_status := async_policy_cancel(&p, start.logical_id)
	testing.expect(t, repeat_status == .NotFound && repeat.kind == .None)
	_, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)

	// Active cancellation preserves the attached transport id, but that id
	// does not prove the request was unsent; stale events still cannot emit.
	session, serr := async_session_init(1)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)
	active, status = async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", group_id = 20),
		10,
	)
	testing.expect(t, status == .Ok)
	id, req, berr := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr == nil)
	async_policy_test_delete_bytes(req)
	testing.expect(t, async_policy_test_mark_ok(&p, active.logical_id, 1, id, 10))
	cancelled, cancel_status = async_policy_cancel(&p, active.logical_id)
	testing.expect(t, cancel_status == .Ok && cancelled.kind == .Terminal)
	testing.expect(t, cancelled.reason == .Cancelled)
	testing.expect_value(t, cancelled.transport_id, u64(id))
	late, late_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = active.logical_id, attempt = 1, transport_id = id},
		20,
	)
	testing.expect(t, late_status == .Stale && late.kind == .None)
	_, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
	testing.expect(t, async_cancel(&session, id))
}

@(test)
test_async_policy_cancel_group_exact_once :: proc(t: ^testing.T) {
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [4]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(
			endpoints[:],
			backoff_base = 100,
			backoff_cap = 100,
		),
	)
	testing.expect(t, status == .Ok)

	ops: [3]Async_Policy_Action
	for i in 0 ..< len(ops) {
		ops[i], status = async_policy_submit(
			&p,
			async_policy_test_request("eth_chainId", group_id = 7, max_retries = 1),
			0,
		)
		testing.expect(t, status == .Ok && ops[i].kind == .Start_Attempt)
	}
	session, serr := async_session_init(4)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)
	ids: [2]u64
	for i in 0 ..< 2 {
		id, req, err := async_begin(&session, "eth_chainId", "[]")
		testing.expect(t, err == nil)
		async_policy_test_delete_bytes(req)
		ids[i] = id
		testing.expect(t, async_policy_test_mark_ok(&p, ops[i].logical_id, 1, id, 0))
	}
	// Put the second op into Backoff; the third remains Starting.
	retry, retry_status := async_policy_on_event(
		&p,
		Async_Policy_Event{
			logical_id   = ops[1].logical_id,
			attempt      = 1,
			transport_id = ids[1],
			err          = Transport_Error.Ws_Failed,
		},
		10,
	)
	testing.expect(t, retry_status == .Ok && retry.kind == .Retry_Scheduled)
	other, other_status := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", group_id = 8),
		10,
	)
	testing.expect(t, other_status == .Ok)

	seen := [3]bool{false, false, false}
	cancel_count := 0
	for _ in 0 ..< 6 {
		action, st := async_policy_cancel_group(&p, 7)
		if st == .None {
			break
		}
		testing.expect(t, st == .Ok && action.kind == .Terminal)
		testing.expect(t, action.reason == .Cancelled && action.group_id == 7)
		cancel_count += 1
		matched := false
		for i in 0 ..< len(ops) {
			if action.logical_id == ops[i].logical_id {
				testing.expect(t, !seen[i])
				seen[i] = true
				matched = true
			}
		}
		testing.expect(t, matched)
	}
	testing.expect_value(t, cancel_count, 3)
	for seen_op in seen {
		testing.expect(t, seen_op)
	}
	none_action, none_status := async_policy_cancel_group(&p, 7)
	testing.expect(t, none_status == .None && none_action.kind == .None)

	// The other group survives and can still complete/cancel independently.
	testing.expect(t, async_policy_test_mark_ok(&p, other.logical_id, 1, 99, 10))
	terminal, terminal_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = other.logical_id, attempt = 1, transport_id = 99},
		20,
	)
	testing.expect(t, terminal_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Completed && terminal.group_id == 8)
	testing.expect(t, async_cancel(&session, ids[0]))
	testing.expect(t, async_fail(&session, ids[1], Transport_Error.Ws_Failed) == Transport_Error.Ws_Failed)
}

@(test)
test_async_policy_capacity_and_logical_id_overflow :: proc(t: ^testing.T) {
	first: Async_Policy_Action
	second: Async_Policy_Action
	third: Async_Policy_Action
	last: Async_Policy_Action
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(slots[:], async_policy_test_options(endpoints[:]))
	testing.expect(t, status == .Ok)
	request := async_policy_test_request("eth_chainId")
	empty_action, empty_status := async_policy_submit(&p, Async_Policy_Request{}, 0)
	testing.expect(t, empty_status == .Invalid && empty_action.kind == .None)

	first, status = async_policy_submit(&p, request, 0)
	testing.expect(t, status == .Ok && first.logical_id == 1)
	second, status = async_policy_submit(&p, request, 0)
	testing.expect(t, status == .Ok && second.logical_id == 2)
	full_action, full_status := async_policy_submit(&p, request, 0)
	testing.expect(t, full_status == .Full && full_action.kind == .None)

	// A rejected full submit burns no logical id.
	_, cancel_status := async_policy_cancel(&p, first.logical_id)
	testing.expect(t, cancel_status == .Ok)
	third, status = async_policy_submit(&p, request, 0)
	testing.expect(t, status == .Ok && third.logical_id == 3)
	_, cancel_status = async_policy_cancel(&p, second.logical_id)
	testing.expect(t, cancel_status == .Ok)
	_, cancel_status = async_policy_cancel(&p, third.logical_id)
	testing.expect(t, cancel_status == .Ok)

	// Logical ids never wrap or reuse; overflow leaves every slot untouched.
	p.next_logical_id = max(u64)
	last, status = async_policy_submit(&p, request, 0)
	testing.expect(t, status == .Ok && last.logical_id == max(u64))
	overflow, overflow_status := async_policy_submit(&p, request, 0)
	testing.expect(t, overflow_status == .Overflow && overflow.kind == .None)
	_, cancel_status = async_policy_cancel(&p, last.logical_id)
	testing.expect(t, cancel_status == .Ok)
	after_overflow, after_status := async_policy_submit(&p, request, 0)
	testing.expect(t, after_status == .Overflow && after_overflow.kind == .None)
}

@(test)
test_async_policy_handoff_deadline_boundaries :: proc(t: ^testing.T) {
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 100),
	)
	testing.expect(t, status == .Ok)
	session, serr := async_session_init(4)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)

	// Handoff one tick before the operation deadline succeeds.
	start, sub_status := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", attempt_timeout = 100, operation_timeout = 120, max_retries = 2),
		0,
	)
	testing.expect(t, sub_status == .Ok)
	id, req, berr := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr == nil && id == 1)
	async_policy_test_delete_bytes(req)
	action, mark_status := async_policy_mark_started(&p, start.logical_id, 1, id, 119)
	testing.expect(t, mark_status == .Ok && action.kind == .None)
	deadline, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == 120)
	cancelled, cancel_status := async_policy_cancel(&p, start.logical_id)
	testing.expect(t, cancel_status == .Ok && cancelled.kind == .Terminal)
	testing.expect(t, async_cancel(&session, id))

	// Handoff exactly at the operation deadline is refused with a terminal
	// action and frees the slot instead of leaving an Active/timed-out slot.
	start2, sub_status2 := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", attempt_timeout = 100, operation_timeout = 120, max_retries = 2),
		0,
	)
	testing.expect(t, sub_status2 == .Ok)
	id2, req2, berr2 := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr2 == nil && id2 == 2)
	async_policy_test_delete_bytes(req2)
	action, mark_status = async_policy_mark_started(&p, start2.logical_id, 1, id2, 120)
	testing.expect(t, mark_status == .Ok && action.kind == .Terminal)
	testing.expect(t, action.reason == .Operation_Timeout)
	testing.expect_value(t, action.logical_id, start2.logical_id)
	testing.expect_value(t, action.attempt, u64(1))
	testing.expect_value(t, action.endpoint_index, 0)
	testing.expect_value(t, action.transport_id, u64(0))
	for slot in slots {
		testing.expect(t, slot.state == .Free && slot.logical_id == 0)
	}
	_, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
	none_action, none_status := async_policy_advance(&p, 120)
	testing.expect(t, none_status == .None && none_action.kind == .None)
	action, mark_status = async_policy_mark_started(&p, start2.logical_id, 1, id2, 120)
	testing.expect(t, mark_status == .Stale && action.kind == .None)
	cancelled, cancel_status = async_policy_cancel(&p, start2.logical_id)
	testing.expect(t, cancel_status == .NotFound && cancelled.kind == .None)
	testing.expect(t, async_cancel(&session, id2))
}

@(test)
test_async_policy_late_event_operation_deadline :: proc(t: ^testing.T) {
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 100),
	)
	testing.expect(t, status == .Ok)
	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)

	// Success arriving exactly at the operation deadline is Operation_Timeout,
	// not Completed.
	start, sub_status := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", attempt_timeout = 100, operation_timeout = 120, max_retries = 2),
		0,
	)
	testing.expect(t, sub_status == .Ok)
	id, req, berr := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr == nil && id == 1)
	async_policy_test_delete_bytes(req)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, id, 0))
	terminal, ev_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start.logical_id, attempt = 1, transport_id = id},
		120,
	)
	testing.expect(t, ev_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Operation_Timeout)
	testing.expect_value(t, terminal.transport_id, u64(id))
	_, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
	none_action, none_status := async_policy_advance(&p, 120)
	testing.expect(t, none_status == .None && none_action.kind == .None)
	duplicate, dup_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start.logical_id, attempt = 1, transport_id = id},
		130,
	)
	testing.expect(t, dup_status == .Stale && duplicate.kind == .None)
	testing.expect(t, async_cancel(&session, id))

	// When both deadlines have elapsed, operation deadline wins.
	start2, sub_status2 := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", attempt_timeout = 100, operation_timeout = 120, max_retries = 0),
		0,
	)
	testing.expect(t, sub_status2 == .Ok)
	id2, req2, berr2 := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr2 == nil && id2 == 2)
	async_policy_test_delete_bytes(req2)
	testing.expect(t, async_policy_test_mark_ok(&p, start2.logical_id, 1, id2, 0))
	terminal, ev_status = async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start2.logical_id, attempt = 1, transport_id = id2},
		200,
	)
	testing.expect(t, ev_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Operation_Timeout)
	testing.expect(t, async_cancel(&session, id2))
}

@(test)
test_async_policy_late_event_attempt_deadline :: proc(t: ^testing.T) {
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 100),
	)
	testing.expect(t, status == .Ok)
	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)

	// Attempt deadline wins over a late success when operation deadline is far.
	start, sub_status := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", attempt_timeout = 100, operation_timeout = 1000, max_retries = 0),
		0,
	)
	testing.expect(t, sub_status == .Ok)
	id, req, berr := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr == nil && id == 1)
	async_policy_test_delete_bytes(req)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, id, 0))
	terminal, ev_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start.logical_id, attempt = 1, transport_id = id},
		100,
	)
	testing.expect(t, ev_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Attempt_Timeout)
	_, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
	testing.expect(t, async_cancel(&session, id))

	// Late success after attempt deadline with retry budget schedules a retry
	// bound to the old endpoint/transport pair.
	start2, sub_status2 := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", attempt_timeout = 100, operation_timeout = 1000, max_retries = 1),
		0,
	)
	testing.expect(t, sub_status2 == .Ok)
	id2, req2, berr2 := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, berr2 == nil && id2 == 2)
	async_policy_test_delete_bytes(req2)
	testing.expect(t, async_policy_test_mark_ok(&p, start2.logical_id, 1, id2, 0))
	retry, retry_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start2.logical_id, attempt = 1, transport_id = id2},
		150,
	)
	testing.expect(t, retry_status == .Ok && retry.kind == .Retry_Scheduled)
	testing.expect(t, retry.reason == .Attempt_Timeout && retry.endpoint_index == 0)
	testing.expect(t, retry.transport_id == id2 && retry.retry_at == 160)
	testing.expect(t, async_cancel(&session, id2))
}

@(test)
test_async_policy_mutation_timeout_no_retry :: proc(t: ^testing.T) {
	endpoints := [2]Async_Policy_Endpoint{
		{chain_id = 1, verified = true},
		{chain_id = 1, verified = true},
	}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 100),
	)
	testing.expect(t, status == .Ok)
	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)

	start, sub_status := async_policy_submit(
		&p,
		async_policy_test_request("eth_sendRawTransaction", attempt_timeout = 50, operation_timeout = 200, max_retries = 3),
		0,
	)
	testing.expect(t, sub_status == .Ok)
	id, req, berr := async_begin(&session, "eth_sendRawTransaction", "[]")
	testing.expect(t, berr == nil && id == 1)
	async_policy_test_delete_bytes(req)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, id, 0))
	terminal, ev_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start.logical_id, attempt = 1, transport_id = id},
		50,
	)
	testing.expect(t, ev_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Attempt_Timeout)
	testing.expect(t, terminal.endpoint_index == 0 && terminal.transport_id == id)
	_, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
	testing.expect(t, async_cancel(&session, id))

	start2, sub_status2 := async_policy_submit(
		&p,
		async_policy_test_request("eth_sendRawTransaction", operation_timeout = 100, max_retries = 3),
		0,
	)
	testing.expect(t, sub_status2 == .Ok)
	id2, req2, berr2 := async_begin(&session, "eth_sendRawTransaction", "[]")
	testing.expect(t, berr2 == nil && id2 == 2)
	async_policy_test_delete_bytes(req2)
	testing.expect(t, async_policy_test_mark_ok(&p, start2.logical_id, 1, id2, 0))
	terminal, ev_status = async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start2.logical_id, attempt = 1, transport_id = id2},
		100,
	)
	testing.expect(t, ev_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Operation_Timeout)
	testing.expect_value(t, terminal.transport_id, u64(id2))
	testing.expect(t, async_cancel(&session, id2))
}

@(test)
test_async_policy_reinitialization_lifecycle :: proc(t: ^testing.T) {
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	options := async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 100)
	p, status := async_policy_init(slots[:], options)
	testing.expect(t, status == .Ok)
	start, sub_status := async_policy_submit(
		&p,
		async_policy_test_request("eth_chainId", attempt_timeout = 100, operation_timeout = 1000, max_retries = 1),
		0,
	)
	testing.expect(t, sub_status == .Ok && start.logical_id == 1)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, 1, 0))
	deadline, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == 100)

	// Reinit clears slots/timers and restarts ids; a fresh policy instance has
	// no epoch field, so hosts must discard old in-flight events/transports
	// before reinit and never replay them after a new submit.
	p, status = async_policy_init(slots[:], options)
	testing.expect(t, status == .Ok)
	for slot in slots {
		testing.expect(t, slot.state == .Free && slot.logical_id == 0)
	}
	_, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
	old_event, old_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start.logical_id, attempt = 1, transport_id = 1},
		1,
	)
	testing.expect(t, old_status == .Stale && old_event.kind == .None)
	cancelled, cancel_status := async_policy_cancel(&p, start.logical_id)
	testing.expect(t, cancel_status == .NotFound && cancelled.kind == .None)
	none_action, none_status := async_policy_advance(&p, 100)
	testing.expect(t, none_status == .None && none_action.kind == .None)

	fresh, fresh_status := async_policy_submit(&p, async_policy_test_request("eth_chainId"), 0)
	testing.expect(t, fresh_status == .Ok && fresh.logical_id == 1)
	testing.expect(t, async_policy_test_mark_ok(&p, fresh.logical_id, 1, 1, 5))
	terminal, ev_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = fresh.logical_id, attempt = 1, transport_id = 1},
		10,
	)
	testing.expect(t, ev_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Completed)
}
