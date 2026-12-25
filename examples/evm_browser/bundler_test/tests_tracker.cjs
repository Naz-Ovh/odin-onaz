"use strict";

const F = require("./fixtures.cjs");
const { sleep } = require("./test_support.cjs");

function config_tracker(api, opts) {
	const expect_sender = opts.expect_sender === undefined ? 1 : opts.expect_sender;
	const expect_nonce = opts.expect_nonce === undefined ? 1 : opts.expect_nonce;
	return Number(api.call(
		"bt_tracker_config",
		opts.hash_sel,
		opts.sel,
		opts.tag,
		BigInt(opts.interval),
		BigInt(opts.deadline),
		BigInt(opts.max_polls),
		expect_sender,
		expect_nonce,
	));
}

async function test_tracker_success_fetch(api) {
	const { call, fixture, assert, SEL, EVENT, TSTATE, TACTION, assert_fetch_wire } = api;
	api.reset_case();
	let receipts = 0;
	fixture.state.handler = (rec, reply) => {
		receipts += 1;
		if (receipts === 1) {
			reply.result(null);
		} else {
			reply.result(F.receipt_result({
				hash: F.HASH_V07,
				entry: F.V07_ENTRY,
				sender: F.SENDER,
				success: true,
			}));
		}
	};
	const rc = config_tracker(api, {
		hash_sel: 0,
		sel: SEL.TRACKER_FETCH,
		tag: 30,
		interval: 100,
		deadline: 1000,
		max_polls: 5,
	});
	assert(rc === 0, "v0.7 tracker fetch configured");
	assert(Number(call("bt_tracker_state")) === TSTATE.IDLE, "tracker starts idle");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.SEND_POLL, "first tracker step polls");
	let pid = Number(call("bt_tracker_poll"));
	assert(pid > 0, "first tracker poll started");
	api.assert_pending(SEL.TRACKER_FETCH, 1, "tracker first poll");
	api.assert_tracker_local_pending(1, "tracker first local poll");
	let ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === 30);
	assert(ev.status === 1 && ev.a === TACTION.WAIT, "null receipt waits");
	assert(ev.b === TSTATE.PENDING, "null receipt keeps tracker pending");
	assert(Number(call("bt_tracker_state")) === TSTATE.PENDING, "tracker state pending");
	assert(Number(call("bt_tracker_next_ms")) === 100, "null receipt next poll at 100");
	assert(Number(call("bt_tracker_outstanding")) === 0, "null receipt clears outstanding");
	api.assert_pending(SEL.TRACKER_FETCH, 0, "tracker after null reply");
	api.assert_tracker_local_pending(0, "tracker local after null reply");
	let calls = api.fetch_calls();
	assert(calls.length === 1, "first receipt poll one request");
	assert_fetch_wire(calls[0], "eth_getUserOperationReceipt", [F.HASH_V07], "tracker poll 1");
	assert(Number(calls[0].body.id) === pid, "tracker poll id matches adapter id");
	assert(Number(call("bt_tracker_step", 99n)) === TACTION.WAIT, "early step waits");
	assert(Number(call("bt_tracker_next_ms")) === 100, "early wait keeps next poll time");
	assert(Number(call("bt_tracker_step", 100n)) === TACTION.SEND_POLL, "due step polls again");
	pid = Number(call("bt_tracker_poll"));
	assert(pid > 0, "second tracker poll started");
	ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === 30);
	assert(ev.status === 1 && ev.a === TACTION.NONE, "success receipt finishes tracking");
	assert(ev.b === TSTATE.SUCCESS, "success receipt state Included_Success");
	assert(Number(call("bt_tracker_state")) === TSTATE.SUCCESS, "tracker success getter");
	assert(Number(call("bt_tracker_outstanding")) === 0, "success clears outstanding");
	assert(Number(call("bt_tracker_polls_started")) === 2, "two polls counted");
	api.assert_pending(SEL.TRACKER_FETCH, 0, "tracker success no pending");
	api.assert_tracker_local_pending(0, "tracker success local no pending");
	calls = api.fetch_calls();
	assert(calls.length === 2, "two receipt requests total");
	assert_fetch_wire(calls[1], "eth_getUserOperationReceipt", [F.HASH_V07], "tracker poll 2");
	assert(Number(calls[1].body.id) === pid, "second tracker poll id matches adapter id");
	assert(Number(call("bt_tracker_step", 500n)) === TACTION.NONE, "terminal tracker never polls");
	assert(Number(call("bt_tracker_poll")) === 0, "terminal tracker rejects poll begin");
	await sleep(20);
	assert(fixture.state.calls.length === 2, "no extra receipt requests after success");
	assert(Number(call("bt_tracker_destroy")) === 0, "tracker destroy ok");
	assert(Number(call("bt_tracker_state")) === TSTATE.IDLE, "tracker idle after destroy");
}

async function test_tracker_revert_provider(api) {
	const { call, fixture, assert, SEL, EVENT, TSTATE, TACTION, assert_fetch_wire } = api;
	api.reset_case();
	fixture.state.handler = (rec, reply) => {
		assert(rec.channel === "provider", "revert tracker uses provider channel");
		reply.result(F.receipt_result({
			hash: F.HASH_V08,
			entry: F.V08_ENTRY,
			sender: F.SENDER,
			success: false,
			txStatus: "0x1",
		}));
	};
	const rc = config_tracker(api, {
		hash_sel: 1,
		sel: SEL.TRACKER_PROVIDER,
		tag: 31,
		interval: 100,
		deadline: 1000,
		max_polls: 5,
	});
	assert(rc === 0, "v0.8 tracker provider configured");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.SEND_POLL, "provider tracker polls");
	const pid = Number(call("bt_tracker_poll"));
	assert(pid > 0, "provider tracker poll started");
	api.assert_pending(SEL.TRACKER_PROVIDER, 1, "provider tracker pending");
	api.assert_tracker_local_pending(1, "provider tracker local pending");
	const ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === 31);
	assert(ev.status === 1 && ev.a === TACTION.NONE, "reverted userOp finishes tracking");
	assert(ev.b === TSTATE.REVERTED, "reverted userOp state Included_Reverted");
	assert(Number(call("bt_tracker_state")) === TSTATE.REVERTED, "reverted state getter");
	assert(fixture.state.providerCalls.length === 1, "provider tracker one call");
	api.assert_provider_wire(
		fixture.state.providerCalls[0],
		"eth_getUserOperationReceipt",
		[F.HASH_V08],
		"tracker provider",
	);
	const server_calls = api.provider_server_calls();
	assert(server_calls.length === 1, "provider tracker reached loopback fixture");
	assert(server_calls[0].channel === "provider", "tracker provider server channel");
	assert(server_calls[0].raw === JSON.stringify(server_calls[0].body), "tracker provider raw JSON");
	assert(server_calls[0].method === "eth_getUserOperationReceipt", "tracker provider server method");
	assert(
		JSON.stringify(server_calls[0].body.params) === JSON.stringify([F.HASH_V08]),
		"tracker provider server params",
	);
	assert(Number(server_calls[0].body.id) === pid, "provider tracker id matches adapter id");
	assert(Number(call("bt_tracker_step", 200n)) === TACTION.NONE, "reverted tracker stops polling");
	await sleep(20);
	assert(fixture.state.calls.length === 1, "reverted tracker no extra requests");
	assert(Number(call("bt_tracker_destroy")) === 0, "provider tracker destroyed");
}

async function test_tracker_timeout(api) {
	const { call, fixture, assert, SEL, EVENT, TSTATE, TACTION } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result(null);
	let rc = config_tracker(api, {
		hash_sel: 0,
		sel: SEL.TRACKER_FETCH,
		tag: 32,
		interval: 100,
		deadline: 300,
		max_polls: 5,
	});
	assert(rc === 0, "timeout tracker configured");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.SEND_POLL, "timeout poll 1 due");
	assert(Number(call("bt_tracker_poll")) > 0, "timeout poll 1 started");
	let ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === 32);
	assert(ev.a === TACTION.WAIT && Number(call("bt_tracker_next_ms")) === 100, "timeout poll 1 waits");
	assert(Number(call("bt_tracker_step", 100n)) === TACTION.SEND_POLL, "timeout poll 2 due");
	assert(Number(call("bt_tracker_poll")) > 0, "timeout poll 2 started");
	ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === 32);
	assert(ev.a === TACTION.WAIT && Number(call("bt_tracker_next_ms")) === 200, "timeout poll 2 waits");
	assert(Number(call("bt_tracker_step", 200n)) === TACTION.SEND_POLL, "timeout poll 3 due");
	assert(Number(call("bt_tracker_poll")) > 0, "timeout poll 3 started");
	ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === 32);
	assert(ev.a === TACTION.WAIT && Number(call("bt_tracker_next_ms")) === 300, "timeout poll 3 waits at deadline");
	assert(Number(call("bt_tracker_step", 299n)) === TACTION.WAIT, "step before deadline waits");
	assert(Number(call("bt_tracker_next_ms")) === 300, "deadline wait timestamp");
	assert(Number(call("bt_tracker_step", 300n)) === TACTION.NONE, "deadline step times out");
	assert(Number(call("bt_tracker_state")) === TSTATE.TIMED_OUT, "tracker state Timed_Out");
	assert(Number(call("bt_tracker_outstanding")) === 0, "deadline timeout no outstanding");
	assert(api.fetch_calls().length === 3, "deadline timeout three receipt requests");
	assert(Number(call("bt_tracker_poll")) === 0, "timed out tracker refuses new poll");
	await sleep(20);
	assert(fixture.state.calls.length === 3, "deadline timeout never retries");
	assert(Number(call("bt_tracker_destroy")) === 0, "deadline timeout tracker destroyed");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result(null);
	rc = config_tracker(api, {
		hash_sel: 0,
		sel: SEL.TRACKER_FETCH,
		tag: 33,
		interval: 100,
		deadline: 10000,
		max_polls: 1,
	});
	assert(rc === 0, "max poll tracker configured");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.SEND_POLL, "max poll first poll due");
	assert(Number(call("bt_tracker_poll")) > 0, "max poll started");
	ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === 33);
	assert(ev.a === TACTION.NONE && ev.b === TSTATE.TIMED_OUT, "max_polls exhaustion times out");
	assert(Number(call("bt_tracker_state")) === TSTATE.TIMED_OUT, "max_polls state Timed_Out");
	assert(fixture.state.calls.length === 1, "max_polls one receipt request");
	assert(Number(call("bt_tracker_destroy")) === 0, "max poll tracker destroyed");

	api.reset_case();
	rc = config_tracker(api, {
		hash_sel: 0,
		sel: SEL.TRACKER_FETCH,
		tag: 34,
		interval: 100,
		deadline: 10000,
		max_polls: 0,
	});
	assert(rc === 0, "zero max polls configured");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.NONE, "zero max polls immediate timeout");
	assert(Number(call("bt_tracker_state")) === TSTATE.TIMED_OUT, "zero max polls Timed_Out");
	assert(fixture.state.calls.length === 0, "zero max polls sends nothing");
	assert(Number(call("bt_tracker_destroy")) === 0, "zero max poll tracker destroyed");
}

async function test_tracker_errors(api) {
	const { call, fixture, assert, SEL, EVENT, TSTATE, TACTION, ERR } = api;

	const run_error_case = async (opts) => {
		api.reset_case();
		fixture.state.handler = opts.handler;
		const rc = config_tracker(api, {
			hash_sel: 0,
			sel: SEL.TRACKER_FETCH,
			tag: opts.tag,
			interval: 100,
			deadline: 1000,
			max_polls: 5,
		});
		assert(rc === 0, opts.label + " tracker configured");
		assert(Number(call("bt_tracker_step", 0n)) === TACTION.SEND_POLL, opts.label + " poll due");
		assert(Number(call("bt_tracker_poll")) > 0, opts.label + " poll started");
		const ev = await api.wait_event((e) => e.kind === EVENT.TRACKER && e.tag === opts.tag);
		assert(ev.status === 1 && ev.b === TSTATE.FAILED, opts.label + " tracker Failed");
		assert(Number(call("bt_tracker_state")) === TSTATE.FAILED, opts.label + " Failed getter");
		const err = api.read_tracker_error();
		opts.check(err);
		assert(Number(call("bt_tracker_step", 200n)) === TACTION.NONE, opts.label + " failed stops");
		assert(api.fetch_calls().length === 1, opts.label + " one request");
		assert(Number(call("bt_tracker_destroy")) === 0, opts.label + " destroy ok");
	};

	await run_error_case({
		tag: 35,
		label: "identity mismatch",
		handler: (rec, reply) => reply.result(F.receipt_result({
			hash: F.HASH_V07,
			entry: F.V07_ENTRY,
			sender: "0x9999999999999999999999999999999999999999",
			success: true,
		})),
		check: (err) => {
			assert(err.cls === 3, "identity mismatch decode error class");
			assert(err.variant === api.DECODE_ERR.WRONG_TYPE, "identity mismatch Wrong_Type");
		},
	});
	await run_error_case({
		tag: 36,
		label: "rpc error",
		handler: (rec, reply) => reply.error(-32001, "bundler boom", "0xdead"),
		check: (err) => {
			assert(err.cls === 1, "tracker RPC error class");
			assert(err.code === -32001, "tracker RPC error code");
			assert(err.message === "bundler boom" && err.data === "0xdead", "tracker RPC data preserved");
		},
	});
	await run_error_case({
		tag: 37,
		label: "malformed envelope",
		handler: (rec, reply) => reply.raw_json("{bad"),
		check: (err) => {
			assert(err.cls === 3 && err.variant === api.DECODE_ERR.INVALID_JSON, "malformed envelope error");
		},
	});
	assert(Number(call("bt_stray_events")) === 0, "tracker errors no stray events");
}

async function test_tracker_cancel_and_stale(api) {
	const { call, fixture, assert, SEL, EVENT, TSTATE, TACTION } = api;

	api.reset_case();
	let held = null;
	fixture.state.handler = (rec, reply) => {
		held = reply;
	};
	let rc = config_tracker(api, {
		hash_sel: 0,
		sel: SEL.TRACKER_FETCH,
		tag: 38,
		interval: 100,
		deadline: 1000,
		max_polls: 5,
	});
	assert(rc === 0, "cancel tracker configured");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.SEND_POLL, "cancel tracker poll due");
	const pid = Number(call("bt_tracker_poll"));
	assert(pid > 0, "cancel tracker poll started");
	await api.wait_calls(1, "tracker cancel");
	assert(held !== null, "tracker request held open");
	api.assert_pending(SEL.TRACKER_FETCH, 1, "tracker before cancel");
	api.assert_tracker_local_pending(1, "tracker local before cancel");
	assert(Number(call("bt_tracker_outstanding")) === Number(pid), "outstanding id recorded");
	assert(Number(call("bt_tracker_wrong_id_probe")) === 0, "stale tracker id rejected");
	assert(Number(call("bt_tracker_state")) === TSTATE.PENDING, "stale probe keeps state pending");
	assert(Number(call("bt_tracker_outstanding")) === Number(pid), "stale probe keeps outstanding");
	assert(Number(call("bt_tracker_cancel")) === 1, "tracker cancel accepted");
	assert(Number(call("bt_tracker_state")) === TSTATE.CANCELLED, "tracker Cancelled");
	assert(Number(call("bt_tracker_outstanding")) === 0, "cancel clears outstanding");
	api.assert_pending(SEL.TRACKER_FETCH, 0, "tracker after cancel");
	api.assert_tracker_local_pending(0, "tracker local after cancel");
	held.result(null);
	await api.assert_no_event("tracker late receipt ignored");
	assert(Number(call("bt_tracker_state")) === TSTATE.CANCELLED, "late receipt keeps Cancelled");
	assert(fixture.state.calls.length === 1, "cancelled tracker no resend");
	assert(Number(call("bt_tracker_step", 200n)) === TACTION.NONE, "cancelled tracker no poll");
	assert(Number(call("bt_tracker_poll")) === 0, "cancelled tracker refuses poll");
	assert(Number(call("bt_tracker_destroy")) === 0, "cancelled tracker destroyed");

	api.reset_case();
	held = null;
	fixture.state.handler = (rec, reply) => {
		held = reply;
	};
	rc = config_tracker(api, {
		hash_sel: 0,
		sel: SEL.TRACKER_FETCH,
		tag: 39,
		interval: 50,
		deadline: 100,
		max_polls: 5,
	});
	assert(rc === 0, "timed out cancel tracker configured");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.SEND_POLL, "timed out cancel poll due");
	assert(Number(call("bt_tracker_poll")) > 0, "timed out cancel poll started");
	await api.wait_calls(1, "timed out cancel");
	const timed_id = Number(call("bt_tracker_outstanding"));
	assert(timed_id > 0, "timed out cancel outstanding present");
	assert(Number(call("bt_tracker_step", 100n)) === TACTION.NONE, "step at deadline times out");
	assert(Number(call("bt_tracker_state")) === TSTATE.TIMED_OUT, "timed out with outstanding");
	assert(Number(call("bt_tracker_outstanding")) === timed_id, "timeout leaves outstanding id");
	assert(Number(call("bt_tracker_cancel")) === 0, "cancel Timed_Out cleans without Cancelled");
	assert(Number(call("bt_tracker_outstanding")) === 0, "Timed_Out cleanup clears outstanding");
	assert(Number(call("bt_tracker_state")) === TSTATE.TIMED_OUT, "Timed_Out state retained");
	api.assert_pending(SEL.TRACKER_FETCH, 0, "Timed_Out cleanup cancels fetch");
	api.assert_tracker_local_pending(0, "Timed_Out cleanup local pending");
	held.result(null);
	await api.assert_no_event("Timed_Out late reply ignored");
	assert(Number(call("bt_tracker_destroy")) === 0, "Timed_Out tracker destroyed");

	api.reset_case();
	rc = config_tracker(api, {
		hash_sel: 0,
		sel: SEL.TRACKER_FETCH,
		tag: 40,
		interval: 100,
		deadline: 1000,
		max_polls: 5,
	});
	assert(rc === 0, "idle cancel tracker configured");
	assert(Number(call("bt_tracker_cancel")) === 1, "idle cancel accepted");
	assert(Number(call("bt_tracker_state")) === TSTATE.CANCELLED, "idle cancel Cancelled");
	assert(Number(call("bt_tracker_step", 0n)) === TACTION.NONE, "cancelled idle never polls");
	assert(Number(call("bt_tracker_destroy")) === 0, "idle cancel tracker destroyed");
}

module.exports = {
	test_tracker_success_fetch,
	test_tracker_revert_provider,
	test_tracker_timeout,
	test_tracker_errors,
	test_tracker_cancel_and_stale,
};
