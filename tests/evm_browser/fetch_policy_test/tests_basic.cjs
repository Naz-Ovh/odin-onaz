// Core dispatch, clock/handoff, deadline, failover and write-safety tests.
"use strict";

const { STATUS, REASON, ACTION, ERR, U, N, assert, settle } = require("./support.cjs");

async function test_mark_before_dispatch_and_success(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	let probe = null;
	harness.hook = (call_record) => {
		probe = {
			has_deadline: call("fp_test_has_deadline") !== 0,
			deadline: N(call("fp_test_next_deadline")),
			busy_slots: call("fp_test_busy_slots"),
			bindings: call("fp_test_active_bindings"),
			call_index: call_record.index,
		};
	};
	const result = submit({ method: 0, attempt: 100, op: 0, retries: 0, now: 0 });
	assert(result.id === 1 && result.err === ERR.NONE, "submit first request");
	assert(probe != null && probe.call_index === 0, "fake fetch observed dispatch");
	assert(probe.has_deadline && probe.deadline === 100, "mark_started ran before dispatch");
	assert(probe.busy_slots === 1 && probe.bindings === 1, "slot and binding active during dispatch");
	assert(harness.calls.length === 1, "one fetch call dispatched");
	assert(harness.calls[0].url === "http://fake/0", "primary endpoint used");
	assert(harness.calls[0].method === "eth_chainId", "method dispatched");
	assert(harness.calls[0].id === 1 && N(call("fp_test_adapter_pending", 0)) === 1, "pending transport bound");
	assert(N(call("fp_test_next_deadline")) === 100, "attempt deadline exposed");
	assert(logs.deadlines.length === 1 && logs.timer === 100, "single timer armed");
	set_clock(50);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1, "exactly one terminal event");
	assert(logs.events[0].logical_id === 1 && logs.events[0].reason === REASON.COMPLETED, "completed reason");
	assert(logs.events[0].result === `"0x1"` && logs.events[0].err_code === ERR.NONE, "borrowed result forwarded");
	assert(logs.events[0].attempt === 1 && logs.events[0].endpoint_index === 0 && logs.events[0].transport_id === 1, "transport metadata forwarded");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "slot freed on terminal");
	assert(call("fp_test_has_deadline") === 0 && logs.timer === null, "timer cleared on terminal");
	assert(logs.originals.length === 0, "original adapter callback suppressed while attached");
	cleanup();
}

async function test_next_deadline_getter_without_callback(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: false });
	const result = submit({ method: 0, attempt: 100, now: 0 });
	assert(result.id === 1 && harness.calls.length === 1, "no-callback request dispatched");
	assert(call("fp_test_has_deadline") !== 0 && N(call("fp_test_next_deadline")) === 100, "getter scans without subscribed callback");
	assert(logs.deadlines.length === 0 && logs.deadline_arms === 0, "no deadline callback without subscription");
	set_clock(10);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.COMPLETED, "no-callback request completes");
	assert(logs.deadlines.length === 0 && call("fp_test_has_deadline") === 0, "no-callback completion emits nothing");
	cleanup();
}

async function test_expired_handoff_max_tick(api) {
	const { logs, harness, call, reset_case, init, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	const max_u64 = 0xffffffffffffffffn;
	api.set_clock(max_u64);
	const id = N(call("fp_test_submit", 0, 0, 0n, 10n, 1n, 2, max_u64));
	assert(id === 1 && call("fp_test_last_error_code") === ERR.NONE, "expired handoff terminal accepted");
	assert(harness.calls.length === 0, "expired handoff never dispatches");
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.OPERATION_TIMEOUT, "expired handoff reason");
	assert(logs.events[0].transport_id === 0 && logs.events[0].result === "" && logs.events[0].err_code === ERR.NONE, "expired handoff has no transport/result");
	assert(call("fp_test_busy_slots") === 0 && call("fp_test_active_bindings") === 0, "expired handoff frees storage");
	assert(call("fp_test_has_deadline") === 0 && logs.timer === null, "expired handoff leaves no timer");
	cleanup();
}

async function test_handoff_clock_expiry(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	// Injected clock is past the operation deadline at handoff even though
	// submit's explicit now is 0: mark must use the clock tick, not submit now.
	const first = submit({ method: 0, attempt: 50, op: 100, retries: 2, now: 0, clock: 100 });
	assert(first.id === 1 && harness.calls.length === 0, "first handoff expiry is not dispatched");
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.OPERATION_TIMEOUT, "first handoff expiry terminal");
	assert(call("fp_test_busy_slots") === 0 && logs.timer === null, "first handoff expiry cleanup");

	reset_case();
	init({ deadline_cb: true });
	const request = submit({ method: 0, attempt: 100, op: 150, retries: 1, now: 0, clock: 0 });
	assert(request.id === 1 && harness.calls.length === 1, "retry fixture dispatched");
	set_clock(10);
	harness.calls[0].reject_network();
	await settle();
	assert(logs.events.length === 0 && N(api.call("fp_test_next_deadline")) === 20, "retry scheduled at 20");
	set_clock(200);
	const status = api.call("fp_test_advance", U(20));
	assert(status === STATUS.OK, "retry advance accepted");
	assert(harness.calls.length === 1, "expired retry handoff never dispatches");
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.OPERATION_TIMEOUT, "retry handoff expiry terminal");
	assert(logs.events[0].attempt === 2 && logs.events[0].transport_id === 0, "retry expiry metadata");
	assert(api.call("fp_test_busy_slots") === 0 && logs.timer === null, "retry expiry frees storage/timer");
	cleanup();
}

async function test_dispatch_failure_fresh_clock(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	harness.hook = () => {
		call("fp_test_set_clock", U(25));
		throw new Error("synchronous fake fetch failure");
	};
	const expired = submit({ method: 0, attempt: 100, op: 20, retries: 2, now: 0, clock: 0 });
	assert(expired.id === 1 && harness.calls.length === 1, "dispatch failure attempted fetch");
	assert(logs.events.length === 1, "dispatch failure terminal delivered");
	assert(logs.events[0].reason === REASON.OPERATION_TIMEOUT, "fresh clock expires dispatch failure");
	assert(logs.events[0].err_code === ERR.NONE && logs.events[0].result === "", "timeout dispatch failure has no borrowed error");
	assert(logs.events[0].retry_index === 0 && call("fp_test_busy_slots") === 0, "timeout dispatch failure does not retry");
	assert(logs.timer === null, "timeout dispatch failure clears timer");

	reset_case();
	init({ deadline_cb: true });
	harness.hook = () => {
		harness.hook = null;
		call("fp_test_set_clock", U(7));
		throw new Error("synchronous transient failure");
	};
	const retry = submit({ method: 0, attempt: 0, op: 100, retries: 1, now: 0, clock: 0 });
	assert(retry.id === 1 && harness.calls.length === 1, "fresh failure retry fixture");
	assert(logs.events.length === 0, "transient failure schedules retry without callback");
	assert(N(call("fp_test_next_deadline")) === 17, "retry time uses fresh failure clock");
	set_clock(17);
	api.advance_all(17);
	assert(harness.calls.length === 2, "retry after fresh failure dispatched");
	harness.calls[1].resolve_result("0x2");
	set_clock(20);
	await settle();
	assert(logs.events.length === 1 && logs.events[0].attempt === 2, "fresh failure retry completes");
	cleanup();
}

async function test_operation_deadline_precedence(api) {
	const { logs, harness, set_clock, submit, init, reset_case, call, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	let result = submit({ method: 0, attempt: 100, op: 120, retries: 2, now: 0 });
	assert(result.id === 1, "op deadline request");
	set_clock(120);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.OPERATION_TIMEOUT, "exact op deadline ignores success");
	assert(logs.events[0].result === "" && harness.calls.length === 1, "op deadline does not retry/forward success");
	result = submit({ method: 0, attempt: 100, op: 120, retries: 2, now: 200 });
	assert(result.id === 2, "op deadline second request");
	set_clock(330);
	harness.calls[1].resolve_result("0x2");
	await settle();
	assert(logs.events.length === 2 && logs.events[1].reason === REASON.OPERATION_TIMEOUT, "operation deadline wins over both elapsed deadlines");
	assert(logs.events[1].attempt === 1 && logs.events[1].endpoint_index === 0, "operation timeout metadata");
	assert(call("fp_test_has_deadline") === 0 && logs.timer === null, "idle after op timeout");
	cleanup();
}

async function test_attempt_deadline_retry(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	let result = submit({ method: 0, attempt: 100, op: 1000, retries: 0, now: 0 });
	assert(result.id === 1, "attempt timeout terminal request");
	set_clock(100);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.ATTEMPT_TIMEOUT, "exact attempt deadline emits timeout");
	assert(logs.events[0].result === "", "late success not forwarded");
	result = submit({ method: 0, attempt: 100, op: 1000, retries: 1, now: 200 });
	assert(result.id === 2 && harness.calls.length === 2, "retry request dispatched");
	set_clock(300);
	harness.calls[1].resolve_result("0x2");
	await settle();
	assert(logs.events.length === 1, "attempt timeout with budget schedules retry only");
	assert(call("fp_test_busy_slots") === 1 && call("fp_test_active_bindings") === 1, "retry keeps logical op");
	assert(N(call("fp_test_next_deadline")) === 310, "backoff deadline armed");
	assert(N(call("fp_test_adapter_pending", 0)) === 0, "consumed response leaves no pending adapter id");
	set_clock(310);
	assert(call("fp_test_advance", U(310)) === STATUS.OK, "retry start advance accepted");
	assert(harness.calls.length === 3 && harness.calls[2].method === "eth_chainId", "retry uses borrowed method");
	assert(N(call("fp_test_last_action_kind")) === ACTION.START_ATTEMPT, "advance returns start action");
	assert(N(call("fp_test_last_action_attempt")) === 2, "retry attempt metadata");
	assert(call("fp_test_advance", U(310)) === STATUS.NONE, "retry start loop settles");
	set_clock(320);
	harness.calls[2].resolve_result("0x3");
	await settle();
	assert(logs.events.length === 2 && logs.events[1].reason === REASON.COMPLETED, "retry completion once");
	assert(logs.events[1].attempt === 2 && logs.events[1].result === `"0x3"`, "retry result metadata");
	cleanup();
}

async function test_timer_races(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, advance_all, cleanup } = api;
	reset_case();
	init({ deadline_cb: true });
	let result = submit({ method: 0, attempt: 100, op: 1000, retries: 1, now: 0 });
	assert(result.id === 1, "early success request");
	set_clock(50);
	harness.calls[0].resolve_result("0x1");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.COMPLETED, "early success completed");
	advance_all(1000);
	assert(logs.events.length === 1 && call("fp_test_has_deadline") === 0, "delayed timer after terminal is a no-op");
	result = submit({ method: 0, attempt: 100, op: 1000, retries: 1, now: 2000 });
	assert(result.id === 2 && harness.calls.length === 2, "timer-before-response request");
	const old_call = harness.calls[1];
	set_clock(2100);
	assert(call("fp_test_advance", U(2100)) === STATUS.OK, "attempt timeout advance accepted");
	assert(N(call("fp_test_last_action_kind")) === ACTION.RETRY_SCHEDULED, "attempt timeout schedules retry");
	assert(N(call("fp_test_last_action_attempt")) === 1 && N(call("fp_test_last_action_transport")) === 2, "retry action binds old endpoint/transport");
	assert(old_call.aborted, "timed-out fetch aborted");
	assert(call("fp_test_advance", U(2100)) === STATUS.NONE, "same tick loop settles to none");
	assert(logs.events.length === 1, "timeout schedules no terminal callback");
	set_clock(2110);
	advance_all(2110);
	assert(harness.calls.length === 3, "retry after timeout dispatched");
	const new_call = harness.calls[2];
	old_call.resolve_result("late");
	await settle();
	assert(logs.events.length === 1, "late old response ignored after timeout");
	set_clock(2120);
	new_call.resolve_result("0x2");
	await settle();
	assert(logs.events.length === 2 && logs.events[1].attempt === 2 && logs.events[1].reason === REASON.COMPLETED, "new attempt completes once");
	cleanup();
}

async function test_failover_same_id(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ endpoints: 2, deadline_cb: true });
	const result = submit({ method: 0, attempt: 200, op: 1000, retries: 1, now: 0 });
	assert(result.id === 1 && harness.calls.length === 1, "failover primary dispatched");
	assert(harness.calls[0].url === "http://fake/0" && harness.calls[0].id === 1, "primary id 1");
	const first_body = harness.calls[0].body;
	set_clock(5);
	harness.calls[0].reject_network();
	await settle();
	assert(logs.events.length === 0 && call("fp_test_busy_slots") === 1, "transient failure schedules retry only");
	assert(N(call("fp_test_next_deadline")) === 15, "failover backoff deadline");
	set_clock(15);
	assert(call("fp_test_advance", U(15)) === STATUS.OK, "failover start accepted");
	assert(harness.calls.length === 2 && harness.calls[1].url === "http://fake/1" && harness.calls[1].id === 1, "second endpoint reuses transport id 1");
	assert(N(call("fp_test_last_action_endpoint")) === 1 && N(call("fp_test_last_action_attempt")) === 2, "start action selects next endpoint");
	const second_body = harness.calls[1].body;
	const first_req = JSON.parse(first_body);
	const second_req = JSON.parse(second_body);
	assert(first_req.method === second_req.method && JSON.stringify(first_req.params) === JSON.stringify(second_req.params), "retry reuses immutable method/params");
	assert(first_body === second_body, "equal transport ids on endpoints carry same request");
	assert(call("fp_test_advance", U(15)) === STATUS.NONE, "failover start loop settles");
	assert(call("fp_test_inject_adapter_event", 0, U(1), ERR.HTTP_FAILED) === 1, "stale old-endpoint callback injected");
	assert(logs.events.length === 0 && call("fp_test_busy_slots") === 1, "equal id on old endpoint rejected");
	assert(N(call("fp_test_next_deadline")) === 215, "stale event did not change deadline");
	set_clock(20);
	harness.calls[1].resolve_result("0x9");
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.COMPLETED, "failover completes once");
	assert(logs.events[0].endpoint_index === 1 && logs.events[0].attempt === 2 && logs.events[0].transport_id === 1, "failover metadata");
	assert(logs.events[0].result === `"0x9"`, "failover result forwarded");
	cleanup();
}

async function test_write_no_retry(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, advance_all, cleanup } = api;
	reset_case();
	init({ endpoints: 2, deadline_cb: true });
	let result = submit({ method: 2, params: 2, attempt: 50, op: 200, retries: 3, now: 0 });
	assert(result.id === 1 && harness.calls.length === 1, "write dispatched once");
	set_clock(10);
	harness.calls[0].reject_network();
	await settle();
	assert(logs.events.length === 1 && logs.events[0].reason === REASON.FAILED, "write transient failure terminal");
	assert(logs.events[0].err_code === ERR.HTTP_FAILED, "write failure keeps borrowed error");
	assert(harness.calls.length === 1 && logs.timer === null, "write failure never retries/fails over");
	result = submit({ method: 2, params: 2, attempt: 50, op: 200, retries: 3, now: 100 });
	assert(result.id === 2 && harness.calls.length === 2, "write timeout request");
	const write_call = harness.calls[1];
	set_clock(150);
	advance_all(150);
	await settle();
	assert(logs.events.length === 2 && logs.events[1].reason === REASON.ATTEMPT_TIMEOUT, "write timeout terminal");
	assert(logs.events[1].err_code === ERR.NONE && logs.events[1].result === "", "write timeout has no result/error");
	assert(write_call.aborted && harness.calls.length === 2, "write timeout aborts without retry");
	write_call.resolve_result("late");
	await settle();
	assert(logs.events.length === 2, "late write response ignored");
	cleanup();
}

async function test_cancel_exact_once(api) {
	const { logs, harness, call, set_clock, submit, init, reset_case, cleanup } = api;
	reset_case();
	init({ slots: 3, bindings: 3, capacity: 4, deadline_cb: true });
	const c1 = submit({ method: 1, params: 1, group: 7, attempt: 100, retries: 2, now: 0 });
	const c2 = submit({ method: 1, params: 1, group: 7, attempt: 100, retries: 2, now: 0 });
	assert(c1.id === 1 && c2.id === 2 && harness.calls.length === 2, "two grouped requests");
	set_clock(5);
	assert(call("fp_test_cancel", U(1)) === STATUS.OK, "cancel first");
	assert(harness.calls[0].aborted && logs.events.length === 1, "cancel aborts and emits event");
	assert(logs.events[0].reason === REASON.CANCELLED && logs.events[0].logical_id === 1, "cancel metadata");
	assert(logs.events[0].transport_id === 1 && logs.events[0].attempt === 1, "cancel carries active transport");
	assert(call("fp_test_cancel", U(1)) === STATUS.NOT_FOUND && logs.events.length === 1, "cancel idempotent");
	assert(call("fp_test_cancel_group", U(7)) === STATUS.OK, "cancel_group first");
	assert(logs.events.length === 2 && logs.events[1].logical_id === 2, "cancel_group cancels second");
	assert(harness.calls[1].aborted, "cancel_group aborts second fetch");
	assert(call("fp_test_cancel_group", U(7)) === STATUS.NONE, "cancel_group drained");
	assert(logs.events.length === 2 && logs.timer === null, "cancel leaves no duplicates/timer");
	cleanup();
}

async function run_basic_tests(api) {
	await test_mark_before_dispatch_and_success(api);
	await test_next_deadline_getter_without_callback(api);
	await test_expired_handoff_max_tick(api);
	await test_handoff_clock_expiry(api);
	await test_dispatch_failure_fresh_clock(api);
	await test_operation_deadline_precedence(api);
	await test_attempt_deadline_retry(api);
	await test_timer_races(api);
	await test_failover_same_id(api);
	await test_write_no_retry(api);
	await test_cancel_exact_once(api);
}

module.exports = { run_basic_tests };
