// Lifecycle, reentrancy, exclusive adapter ownership and validation tests.
"use strict";

const { STATUS, REASON, ERR, U, N, assert, settle } = require("./support.cjs");

async function test_destroy_in_terminal_callback(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ slots: 3, bindings: 3, capacity: 4, deadline_cb: true });
	api.set_controls(true, false);
	const result = submit({ method: 0, attempt: 100, retries: 1, now: 0 });
	const extra = submit({ method: 0, attempt: 100, retries: 1, now: 0 });
	assert(result.id === 1 && extra.id === 2 && harness.calls.length === 2, "destroy race requests");
	set_clock(10);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.COMPLETED, "destroy callback delivered once");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "destroy clears storage");
	assert(call("fp_test_has_deadline") === 0 && logs.timer === null, "destroy clears deadline");
	assert(harness.calls[1].aborted, "destroy aborts other pending fetch");
	harness.calls[1].resolve_result("late");
	await settle();
	assert(logs.events.length === 1 && logs.originals.length === 0, "no callbacks after destroy");
	assert(call("fp_test_advance", U(10)) === STATUS.DISABLED, "advance disabled after destroy");
	assert(call("fp_test_cancel", U(1)) === STATUS.DISABLED, "cancel disabled after destroy");
	set_clock(20);
	const direct_id = N(call("fp_test_direct_begin", 0, 0, 0));
	assert(direct_id === 3 && harness.calls.length === 3, "restored adapter accepts direct begin");
	harness.calls[2].resolve_result("0x4");
	await settle();
	assert(logs.originals.length === 1 && logs.originals[0].index === 0 && logs.originals[0].id === 3, "original adapter callback restored");
	assert(logs.events.length === 1, "policy callback not called after destroy");
	cleanup();
}

async function test_destroy_disarms_deadline_once(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	const active = submit({ method: 0, attempt: 100, now: 0 });
	assert(active.id === 1 && logs.timer === 100 && logs.deadline_arms === 1, "timer armed while active");
	call("fp_test_destroy_policy");
	assert(logs.deadlines.length === 2 && logs.deadlines[1].has_deadline === false, "destroy disarms notified deadline");
	assert(logs.deadline_clears === 1 && logs.redundant_clears === 0 && logs.timer === null, "exactly one timer clear");
	call("fp_test_destroy_policy");
	assert(logs.deadlines.length === 2 && logs.deadline_clears === 1, "repeat destroy does not re-disarm");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "destroy clears storage");
	assert(harness.calls[0].aborted, "destroy aborts pending fetch");
	harness.calls[0].resolve_result("late");
	await settle();
	assert(logs.events.length === 0 && logs.deadline_clears === 1, "late event neither callback nor timer clear");

	reset_case();
	init({ deadline_cb: true });
	const done = submit({ method: 0, attempt: 100, now: 0 });
	assert(done.id === 1 && logs.timer === 100, "terminal clear fixture armed");
	set_clock(10);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1 && logs.deadline_clears === 1 && logs.timer === null, "normal terminal clears timer");
	call("fp_test_destroy_policy");
	assert(logs.deadline_clears === 1, "destroy after terminal emits no duplicate clear");
	cleanup();
}

async function test_destroy_in_deadline_callback(api) {
	const { logs, harness, call, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	api.set_controls(false, true);
	const result = submit({ method: 0, attempt: 100, now: 0 });
	assert(result.id === 1, "deadline destroy submit returns");
	await settle();
	assert(logs.events.length === 0, "deadline destroy suppresses terminal");
	assert(harness.calls[0].aborted, "deadline destroy aborts dispatched fetch");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "deadline destroy clears storage");
	assert(call("fp_test_has_deadline") === 0 && logs.timer === null, "deadline destroy disarms timer");
	assert(logs.deadline_clears === 1 && logs.redundant_clears === 0, "deadline destroy clears exactly once");
	harness.calls[0].resolve_result("late");
	await settle();
	assert(logs.events.length === 0 && logs.originals.length === 0, "late event dropped after deadline destroy");
	cleanup();
}

async function test_destroy_during_dispatch_and_reinit(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	let reinit_inside = null;
	harness.hook = () => {
		harness.hook = null;
		call("fp_test_destroy_policy");
		reinit_inside = call("fp_test_init_reuse_current");
		// Intentionally surface the stale dispatch failure to the wrapper.
		throw new Error("stale dispatch failure after destroy");
	};
	let first = submit({ method: 0, attempt: 100, op: 0, now: 0 });
	assert(reinit_inside === STATUS.INVALID, "reinit forbidden while dispatch unwinds");
	assert(first.id === 1 && first.err === ERR.NONE, "destroy-during-dispatch submit returns");
	assert(harness.calls.length === 1 && harness.calls[0].aborted, "destroy during dispatch aborts fetch");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "destroy during dispatch clears storage");
	assert(logs.timer === null, "destroy during dispatch clears timer");
	await settle();
	first = call("fp_test_init_reuse_current");
	assert(first === STATUS.OK, `reinit allowed after callbacks unwind: ${first}`);
	set_clock(5);
	const second = submit({ method: 0, attempt: 100, op: 0, now: 5 });
	assert(second.id === 1 && harness.calls.length === 2, "reinit resets logical id and uses next transport id");
	assert(harness.calls[1].id === 2, "adapter transport id monotonic across policy lifetime");
	await settle();
	assert(call("fp_test_inject_adapter_event", 0, U(1), ERR.NONE) === 1, "old transport callback injected after reinit");
	assert(logs.events.length === 0 && call("fp_test_busy_slots") === 1, "old callback does not cross policy lifetime");
	await settle();
	assert(logs.events.length === 0, "stale old callback remains suppressed after reinit");
	set_clock(10);
	harness.calls[1].resolve_result("0x2");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.COMPLETED, "reinit operation completes");
	assert(logs.events[0].logical_id === 1 && logs.events[0].transport_id === 2, "reinit completion metadata");
	cleanup();
}

async function test_reentrant_cancel_binding_reuse_stale_failure(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ slots: 2, bindings: 2, capacity: 4, deadline_cb: true });
	let triggered = false;
	let reentrant_cancel = -1;
	let nested_id = 0;
	harness.hook = () => {
		if (triggered) {
			return;
		}
		triggered = true;
		harness.hook = null;
		reentrant_cancel = call("fp_test_cancel", U(1));
		nested_id = N(call("fp_test_submit", 0, 0, 0n, 100n, 0n, 0, 0n));
		throw new Error("stale synchronous failure");
	};
	const outer = submit({ method: 0, attempt: 100, op: 0, retries: 0, now: 0 });
	assert(reentrant_cancel === STATUS.OK, "reentrant cancel inside dispatch");
	assert(nested_id === 2, "nested submit reuses binding storage");
	assert(outer.id === 1 && outer.err === ERR.NONE, "outer submit returns after stale failure");
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.CANCELLED, "only cancel terminal emitted");
	assert(logs.events[0].logical_id === 1, "cancel terminal belongs to old operation");
	assert(harness.calls.length === 2, "old and new request dispatched once each");
	assert(harness.calls[0].aborted && !harness.calls[1].aborted, "stale failure does not cancel newer request");
	assert(call("fp_test_busy_slots") === 1 && call("fp_test_active_bindings") === 1, "newer binding remains active");
	assert(N(call("fp_test_next_deadline")) === 100 && logs.timer === 100, "newer operation deadline preserved");
	set_clock(50);
	harness.calls[1].resolve_result("0x2");
	await settle();
	assert(logs.events.length === 2 && logs.events[1].reason === REASON.COMPLETED, "newer operation completes once");
	assert(logs.events[1].logical_id === 2 && logs.events[1].transport_id === 2, "newer completion metadata");
	cleanup();
}

async function test_clock_destroy_reinit_same_address(api) {
	const { logs, harness, call, set_clock, set_clock_action, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ slots: 2, bindings: 2, capacity: 4, deadline_cb: true });
	set_clock(0);
	set_clock_action(2);
	const result = submit({ method: 0, attempt: 100, op: 0, now: 0 });
	assert(call("fp_test_reinit_same") === 1, "clock action re-init reused state address");
	assert(result.id === 0 && result.err === ERR.NOT_CONFIGURED, "reused-address handoff rejected");
	assert(harness.calls.length === 0, "reused-address handoff never dispatches");
	assert(logs.events.length === 0, "reused-address handoff emits no callback");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "reused-address handoff frees storage");
	assert(logs.timer === null && call("fp_test_has_deadline") === 0, "reused-address handoff leaves no timer");
	cleanup();
}

async function test_destroy_only_adapter_during_handoff(api) {
	const { logs, harness, call, set_clock, submit, init, init_reuse_current, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	set_clock(0);
	call("fp_test_set_clock_action", 1);
	let result = submit({ method: 0, attempt: 100, op: 0, now: 0 });
	assert(result.id === 0 && result.err === ERR.NOT_CONFIGURED, "destroy-only handoff rejected safely");
	assert(harness.calls.length === 0, "destroy-only handoff never dispatches");
	assert(logs.events.length === 0 && logs.originals.length === 0, "destroy-only handoff emits no callback");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "destroy-only handoff frees storage");
	assert(logs.timer === null && call("fp_test_has_deadline") === 0, "destroy-only handoff leaves no timer");

	reset_case();
	init({ deadline_cb: true });
	result = submit({ method: 0, attempt: 100, op: 0, retries: 1, now: 0 });
	assert(result.id === 1 && harness.calls.length === 1, "retry destroy-only fixture");
	set_clock(5);
	harness.calls[0].reject_network();
	await settle();
	assert(logs.events.length === 0 && N(call("fp_test_next_deadline")) === 15, "retry scheduled before destroy-only handoff");
	set_clock(15);
	call("fp_test_set_clock_action", 1);
	const advance_status = call("fp_test_advance", U(15));
	assert(advance_status === STATUS.OK, "retry destroy-only advance processed");
	assert(harness.calls.length === 1, "destroy-only retry handoff never dispatches");
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.FAILED, "destroy-only retry terminal failed");
	assert(logs.events[0].err_code === ERR.NOT_CONFIGURED && logs.events[0].attempt === 2, "destroy-only retry error metadata");
	assert(logs.events[0].transport_id === 0, "destroy-only retry never marked transport");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "destroy-only retry frees storage");
	assert(logs.timer === null, "destroy-only retry clears timer");
	cleanup();
}

async function test_exclusive_live_session_and_copied_state(api) {
	const { logs, harness, call, set_clock, init_direct, try_second_policy, reset_case, cleanup } = api;
	reset_case();
	init_direct(1, 4);
	set_clock(0);
	const direct_id = N(call("fp_test_direct_begin", 0, 0, 0));
	assert(direct_id === 1 && harness.calls.length === 1, "direct adapter has live session request");
	assert(try_second_policy(false) === STATUS.INVALID, "policy init rejects existing live session request");
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.originals.length === 1 && logs.originals[0].id === 1, "direct callback still works");
	assert(try_second_policy(true) === STATUS.INVALID, "policy init rejects copied adapter pointers sharing state");
	assert(call("fp_test_adapter_pending", 0) === 0, "rejected attach leaves adapter untouched");
	cleanup();
}

async function test_second_policy_attach_rejected(api) {
	const { logs, harness, set_clock, submit, init, try_second_policy, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	assert(try_second_policy(false) === STATUS.INVALID, "second policy attach to attached adapter rejected");
	assert(try_second_policy(true) === STATUS.INVALID, "second policy with copied adapter state rejected");
	const result = submit({ method: 0, attempt: 100, now: 0 });
	assert(result.id === 1 && harness.calls.length === 1, "first policy still owns adapter");
	set_clock(10);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.COMPLETED, "first policy completes normally");
	cleanup();
}

async function test_validation_and_capacity(api) {
	const { logs, harness, call, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ slots: 1, bindings: 1, capacity: 4 });
	let result = submit({ method: 0, params: 3, now: 0 });
	assert(result.id === 0 && result.err === ERR.WRONG_TYPE && harness.calls.length === 0, "non-array params rejected");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "non-array rejection frees slot");
	result = submit({ method: 0, params: 4, now: 0 });
	assert(result.id === 0 && result.err === ERR.INVALID_JSON && harness.calls.length === 0, "bad json params rejected");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "bad json rejection frees slot");
	result = submit({ method: 0, params: 0, attempt: 100, now: 0 });
	assert(result.id > 0 && harness.calls.length === 1, "valid request accepted after local failures");
	const full = submit({ method: 0, params: 0, attempt: 100, now: 0 });
	assert(full.id === 0 && full.err === ERR.QUEUE_FULL, "full policy rejects");
	assert(call("fp_test_busy_slots") === 1 && harness.calls.length === 1, "full rejection neither dispatches nor leaks");

	reset_case();
	init({ slots: 2, bindings: 2, capacity: 1, deadline_cb: true });
	result = submit({ method: 0, attempt: 100, now: 0 });
	assert(result.id === 1 && harness.calls.length === 1, "adapter capacity fixture");
	const capacity_reject = submit({ method: 0, attempt: 100, now: 0 });
	assert(capacity_reject.id === 0 && capacity_reject.err === ERR.QUEUE_FULL, "adapter capacity failure rejected locally");
	assert(harness.calls.length === 1 && logs.events.length === 0, "capacity failure does not dispatch/callback");
	assert(call("fp_test_busy_slots") === 1 && call("fp_test_active_bindings") === 1, "capacity failure leaks no storage");
	assert(N(call("fp_test_next_deadline")) === 100, "capacity failure preserves existing deadline");
	cleanup();
}

async function run_lifecycle_tests(api) {
	await test_destroy_in_terminal_callback(api);
	await test_destroy_disarms_deadline_once(api);
	await test_destroy_in_deadline_callback(api);
	await test_destroy_during_dispatch_and_reinit(api);
	await test_reentrant_cancel_binding_reuse_stale_failure(api);
	await test_clock_destroy_reinit_same_address(api);
	await test_destroy_only_adapter_during_handoff(api);
	await test_exclusive_live_session_and_copied_state(api);
	await test_second_policy_attach_rejected(api);
	await test_validation_and_capacity(api);
}

module.exports = { run_lifecycle_tests };
