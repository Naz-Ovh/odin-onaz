"use strict";

const F = require("./fixtures.cjs");
const { sleep } = require("./test_support.cjs");

function submit_send(api, opts) {
	const max_retries = opts.max_retries === undefined ? 3 : opts.max_retries;
	const attempt = opts.attempt === undefined ? 1000 : opts.attempt;
	const operation = opts.operation === undefined ? 5000 : opts.operation;
	const now = opts.now === undefined ? 0 : opts.now;
	return Number(api.call(
		"bt_policy_submit_send",
		max_retries,
		BigInt(attempt),
		BigInt(operation),
		BigInt(now),
	));
}

async function test_policy_success_and_wrong_hash(api) {
	const { call, fixture, assert, EVENT, OUTCOME, REASON, PACTION } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result(F.HASH_V07);
	const id = submit_send(api, {});
	assert(id > 0, "policy send submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.POLICY && e.tag === id);
	assert(ev.status === OUTCOME.SUBMITTED && ev.a === REASON.COMPLETED, "policy send completed");
	assert(Number(call("bt_policy_last_reason")) === REASON.COMPLETED, "policy reason getter");
	assert(Number(call("bt_policy_last_logical")) === id, "policy logical id getter");
	assert(Number(call("bt_policy_last_attempt")) === 1, "policy first attempt");
	assert(Number(call("bt_policy_last_retry_index")) === 0, "policy no retry");
	const state = api.read_send();
	assert(state.outcome === OUTCOME.SUBMITTED && state.user_hash === F.HASH_V07, "policy send outcome");
	assert(state.returned_hash === F.HASH_V07, "policy send returned hash");
	let calls = api.fetch_calls();
	assert(calls.length === 1, "policy send one HTTP request");
	api.assert_fetch_wire(calls[0], "eth_sendUserOperation", [F.OP_V07, F.V07_ENTRY], "policy send");
	assert(Number(call("bt_policy_has_deadline")) === 0, "policy idle after completion");
	assert(Number(call("bt_policy_advance", 100n)) === PACTION.NONE, "policy advance after completion no-op");
	await sleep(20);
	assert(fixture.state.calls.length === 1, "policy send completed exactly once");

	api.reset_case();
	const wrong = "0x" + "cd".repeat(32);
	fixture.state.handler = (rec, reply) => reply.result(wrong);
	const wrong_id = submit_send(api, {});
	assert(wrong_id > id, "second policy logical id monotonic");
	ev = await api.wait_event((e) => e.kind === EVENT.POLICY && e.tag === wrong_id);
	assert(ev.status === OUTCOME.UNKNOWN && ev.a === REASON.COMPLETED, "wrong hash policy outcome Unknown");
	const err = api.read_error();
	assert(err.cls === api.ERR.BUNDLER_CLIENT, "wrong hash policy client error");
	assert(err.variant === api.BUNDLER_CLIENT_ERR.HASH_MISMATCH, "wrong hash policy Hash_Mismatch");
	calls = api.fetch_calls();
	assert(calls.length === 1, "wrong hash policy one HTTP request");
	await sleep(20);
	assert(fixture.state.calls.length === 1, "wrong hash policy never retried");
	assert(Number(call("bt_policy_has_deadline")) === 0, "wrong hash policy idle");
}

async function test_policy_transport_not_retried(api) {
	const { call, fixture, assert, EVENT, OUTCOME, REASON, ERR, PACTION } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.destroy();
	let id = submit_send(api, { max_retries: 3, attempt: 1000 });
	assert(id > 0, "policy network failure submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.POLICY && e.tag === id);
	assert(ev.status === OUTCOME.UNKNOWN && ev.a === REASON.FAILED, "network failure terminal Failed");
	let err = api.read_error();
	assert(err.cls === ERR.TRANSPORT, "network failure transport class");
	assert(err.variant === api.TRANSPORT_ERR.HTTP_FAILED, "network failure Http_Failed");
	assert(Number(call("bt_policy_last_retry_index")) === 0, "network failure no retry scheduled");
	assert(fixture.state.calls.length === 1, "network failure one HTTP request");
	assert(Number(call("bt_policy_has_deadline")) === 0, "network failure no retry deadline");
	assert(Number(call("bt_policy_advance", 1000n)) === PACTION.NONE, "network failure advance no-op");
	await sleep(30);
	assert(fixture.state.calls.length === 1, "network failure never retried");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.http(500, "oops");
	id = submit_send(api, { max_retries: 3, attempt: 1000 });
	ev = await api.wait_event((e) => e.kind === EVENT.POLICY && e.tag === id);
	assert(ev.status === OUTCOME.UNKNOWN && ev.a === REASON.FAILED, "HTTP 500 terminal Failed");
	err = api.read_error();
	assert(err.cls === ERR.TRANSPORT && err.variant === api.TRANSPORT_ERR.HTTP_STATUS, "HTTP 500 Http_Status");
	assert(fixture.state.calls.length === 1, "HTTP 500 one request");
	assert(Number(call("bt_policy_has_deadline")) === 0, "HTTP 500 no retry deadline");
	await sleep(30);
	assert(fixture.state.calls.length === 1, "HTTP 500 never retried");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.error(-32500, "AA21 didn't pay prefund", "0xdeadbeef");
	id = submit_send(api, { max_retries: 3, attempt: 1000 });
	ev = await api.wait_event((e) => e.kind === EVENT.POLICY && e.tag === id);
	assert(ev.status === OUTCOME.REJECTED && ev.a === REASON.FAILED, "policy RPC reject Rejected");
	err = api.read_error();
	assert(err.cls === ERR.RPC && err.code === -32500, "policy RPC rejection code");
	assert(err.message === "AA21 didn't pay prefund" && err.data === "0xdeadbeef", "policy RPC rejection data");
	assert(fixture.state.calls.length === 1, "policy RPC reject one request");
	assert(Number(call("bt_policy_has_deadline")) === 0, "policy RPC reject no retry deadline");
	await sleep(30);
	assert(fixture.state.calls.length === 1, "policy RPC reject never retried");
}

async function test_policy_timeout_and_cancel(api) {
	const { call, fixture, assert, EVENT, OUTCOME, REASON, PACTION, SEL, PSTATUS } = api;

	api.reset_case();
	let held = null;
	fixture.state.handler = (rec, reply) => {
		held = reply;
	};
	let id = submit_send(api, { max_retries: 3, attempt: 100, operation: 1000, now: 0 });
	assert(id > 0, "policy timeout send submitted");
	await api.wait_calls(1, "policy timeout");
	api.assert_pending(SEL.POLICY_FETCH, 1, "policy fetch pending before timeout");
	assert(Number(call("bt_policy_has_deadline")) === 1, "policy attempt deadline armed");
	assert(Number(call("bt_policy_next_deadline")) === 100, "policy attempt deadline is 100");
	assert(Number(call("bt_policy_advance", 100n)) === PACTION.TERMINAL, "policy timeout terminal action");
	let ev = await api.wait_event((e) => e.kind === EVENT.POLICY && e.tag === id);
	assert(ev.status === OUTCOME.UNKNOWN && ev.a === REASON.ATTEMPT_TIMEOUT, "policy attempt timeout reason");
	assert(Number(call("bt_policy_last_reason")) === REASON.ATTEMPT_TIMEOUT, "policy timeout getter");
	api.assert_pending(SEL.POLICY_FETCH, 0, "policy timeout cancels fetch");
	assert(fixture.state.calls.length === 1, "policy timeout one HTTP request");
	assert(Number(call("bt_policy_has_deadline")) === 0, "policy timeout clears deadline");
	assert(Number(call("bt_policy_advance", 1000n)) === PACTION.NONE, "policy timeout advance no-op");
	held.result(F.HASH_V07);
	await api.assert_no_event("policy timeout late reply ignored");
	assert(fixture.state.calls.length === 1, "policy timeout never retried");

	api.reset_case();
	held = null;
	fixture.state.handler = (rec, reply) => {
		held = reply;
	};
	id = submit_send(api, { max_retries: 3, attempt: 1000, operation: 5000, now: 0 });
	assert(id > 0, "policy cancel send submitted");
	await api.wait_calls(1, "policy cancel");
	api.assert_pending(SEL.POLICY_FETCH, 1, "policy fetch pending before cancel");
	assert(Number(call("bt_policy_cancel", BigInt(id))) === PSTATUS.OK, "policy cancel accepted");
	ev = await api.wait_event((e) => e.kind === EVENT.POLICY && e.tag === id);
	assert(ev.status === OUTCOME.UNKNOWN && ev.a === REASON.CANCELLED, "policy cancel reason");
	assert(Number(call("bt_policy_last_reason")) === REASON.CANCELLED, "policy cancel getter");
	api.assert_pending(SEL.POLICY_FETCH, 0, "policy cancel aborts fetch");
	assert(fixture.state.calls.length === 1, "policy cancel one HTTP request");
	assert(Number(call("bt_policy_has_deadline")) === 0, "policy cancel clears deadline");
	assert(Number(call("bt_policy_cancel", BigInt(id))) === PSTATUS.NOT_FOUND, "repeat cancel NotFound");
	held.result(F.HASH_V07);
	await api.assert_no_event("policy cancel late reply ignored");
	assert(Number(call("bt_policy_advance", 5000n)) === PACTION.NONE, "policy cancel advance no-op");
	assert(fixture.state.calls.length === 1, "policy cancel never retried");
}

module.exports = {
	test_policy_success_and_wrong_hash,
	test_policy_transport_not_retried,
	test_policy_timeout_and_cancel,
};
