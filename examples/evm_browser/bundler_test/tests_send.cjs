"use strict";

const F = require("./fixtures.cjs");
const { sleep } = require("./test_support.cjs");

async function test_send_success(api) {
	const { call, fixture, assert, SEL, KIND, EVENT, OUTCOME, assert_fetch_wire, assert_provider_wire } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result(F.HASH_V07);
	let id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 40));
	assert(id > 0, "v0.7 send submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 40);
	assert(ev.status === OUTCOME.SUBMITTED && ev.a === 0, "v0.7 send submitted once");
	let state = api.read_send();
	assert(state.has && state.outcome === OUTCOME.SUBMITTED, "v0.7 send outcome Submitted");
	assert(state.user_hash === F.HASH_V07, "v0.7 expected userOpHash");
	assert(state.returned_hash === F.HASH_V07, "v0.7 returned userOpHash matches");
	let calls = api.fetch_calls();
	assert(calls.length === 1, "v0.7 send one HTTP request");
	assert_fetch_wire(calls[0], "eth_sendUserOperation", [F.OP_V07, F.V07_ENTRY], "send v0.7");
	api.assert_pending(SEL.FETCH, 0, "send v0.7");
	api.assert_no_error("send v0.7");

	api.reset_case();
	fixture.state.handler = (rec, reply) => {
		assert(rec.channel === "provider", "v0.8 send provider channel");
		reply.result(F.HASH_V08);
	};
	id = Number(call("bt_begin", SEL.PROVIDER, KIND.SEND_V08, 41));
	assert(id > 0, "v0.8 send submitted via provider");
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 41);
	assert(ev.status === OUTCOME.SUBMITTED, "v0.8 provider send submitted");
	state = api.read_send();
	assert(state.user_hash === F.HASH_V08 && state.returned_hash === F.HASH_V08, "v0.8 hashes match");
	assert(fixture.state.providerCalls.length === 1, "v0.8 one provider call");
	assert_provider_wire(
		fixture.state.providerCalls[0],
		"eth_sendUserOperation",
		[F.OP_V08, F.V08_ENTRY],
		"send v0.8",
	);
	assert(api.provider_server_calls().length === 1, "v0.8 provider proxy request recorded");
	api.assert_pending(SEL.PROVIDER, 0, "send v0.8");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result(F.HASH_7702);
	id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_7702, 42));
	assert(id > 0, "EIP-7702 send submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 42);
	assert(ev.status === OUTCOME.SUBMITTED, "EIP-7702 send submitted");
	state = api.read_send();
	assert(state.user_hash === F.HASH_7702 && state.returned_hash === F.HASH_7702, "EIP-7702 hash");
	calls = api.fetch_calls();
	assert(calls.length === 1, "EIP-7702 send one request");
	assert_fetch_wire(calls[0], "eth_sendUserOperation", [F.OP_7702, F.V08_ENTRY], "send 7702");
	api.assert_pending(SEL.FETCH, 0, "send 7702");
}

async function test_send_rejections(api) {
	const { call, fixture, assert, SEL, KIND, EVENT, OUTCOME, ERR } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.error(-32507, "AA25 invalid account nonce", "0x1234");
	let id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 43));
	assert(id > 0, "v0.7 rejection submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 43);
	assert(ev.status === OUTCOME.REJECTED, "v0.7 rejection outcome Rejected");
	let err = api.read_error();
	assert(err.cls === ERR.RPC && err.code === -32507, "v0.7 rejection code preserved");
	assert(err.message === "AA25 invalid account nonce", "v0.7 rejection message preserved");
	assert(err.data === "0x1234", "v0.7 rejection data preserved");
	let state = api.read_send();
	assert(state.outcome === OUTCOME.REJECTED && state.user_hash === F.HASH_V07, "v0.7 rejection expected hash");
	assert(api.fetch_calls().length === 1, "v0.7 rejection one request");
	await sleep(20);
	assert(fixture.state.calls.length === 1, "v0.7 rejection not retried");

	api.reset_case();
	fixture.state.providerHandler = () => Promise.reject(Object.assign(
		new Error("userop rejected"),
		{ code: -32500, data: "0xbeef" },
	));
	id = Number(call("bt_begin", SEL.PROVIDER, KIND.SEND_V08, 44));
	assert(id > 0, "provider rejection submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 44);
	assert(ev.status === OUTCOME.REJECTED, "provider rejection outcome Rejected");
	err = api.read_error();
	assert(err.cls === ERR.RPC && err.code === -32500, "provider rejection code");
	assert(err.message === "userop rejected" && err.data === "0xbeef", "provider rejection data");
	assert(fixture.state.providerCalls.length === 1, "provider rejection one call");
	assert(fixture.state.calls.length === 0, "provider rejection no HTTP proxy call");
	await sleep(20);
	assert(fixture.state.providerCalls.length === 1, "provider rejection not retried");
}

async function test_send_bad_responses(api) {
	const { call, fixture, assert, SEL, KIND, EVENT, OUTCOME, ERR } = api;

	// Wrong returned hash: terminal Unknown, never retried.
	api.reset_case();
	const wrong_hash = "0x" + "ab".repeat(32);
	fixture.state.handler = (rec, reply) => reply.result(wrong_hash);
	let id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 45));
	assert(id > 0, "wrong hash send submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 45);
	assert(ev.status === OUTCOME.UNKNOWN && ev.a === 1, "wrong hash outcome Unknown");
	let err = api.read_error();
	assert(err.cls === ERR.BUNDLER_CLIENT, "wrong hash client error class");
	assert(err.variant === api.BUNDLER_CLIENT_ERR.HASH_MISMATCH, "wrong hash Hash_Mismatch variant");
	let state = api.read_send();
	assert(state.outcome === OUTCOME.UNKNOWN, "wrong hash send outcome Unknown");
	assert(state.user_hash === F.HASH_V07, "wrong hash keeps expected hash");
	assert(state.returned_hash === wrong_hash, "wrong hash exposes returned hash");
	assert(fixture.state.calls.length === 1, "wrong hash one request");
	await sleep(20);
	assert(fixture.state.calls.length === 1, "wrong hash not retried");

	// Malformed short hash.
	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result("0x1234");
	id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 46));
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 46);
	assert(ev.status === OUTCOME.UNKNOWN, "short hash outcome Unknown");
	err = api.read_error();
	assert(err.cls === ERR.DECODE && err.variant === api.DECODE_ERR.INVALID_HASH, "short hash Invalid_Hash");
	assert(api.fetch_calls().length === 1, "short hash one request");

	// Wrong result type.
	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result(null);
	id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 47));
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 47);
	assert(ev.status === OUTCOME.UNKNOWN, "null result outcome Unknown");
	err = api.read_error();
	assert(err.cls === ERR.DECODE, "null result decode error");
	assert(Number(call("bt_send_outcome")) === OUTCOME.UNKNOWN, "null result send outcome");

	// Malformed JSON envelope.
	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.raw_json("not-json");
	id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 48));
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 48);
	assert(ev.status === OUTCOME.UNKNOWN, "invalid envelope outcome Unknown");
	err = api.read_error();
	assert(err.cls === ERR.DECODE && err.variant === api.DECODE_ERR.INVALID_JSON, "invalid envelope Invalid_Json");
	assert(api.fetch_calls().length === 1, "invalid envelope one request");

	// Response carrying a different JSON-RPC id.
	api.reset_case();
	fixture.state.handler = (rec, reply) => {
		reply.raw_json(JSON.stringify({
			jsonrpc: "2.0",
			id: Number(rec.body.id) + 1,
			result: F.HASH_V07,
		}));
	};
	id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 49));
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 49);
	assert(ev.status === OUTCOME.UNKNOWN, "wrong response id outcome Unknown");
	err = api.read_error();
	assert(err.cls === ERR.DECODE && err.variant === api.DECODE_ERR.INVALID_ID, "wrong response id Invalid_Id");
	assert(api.fetch_calls().length === 1, "wrong response id one request");

	// Send result over the bundler result byte bound (256 bytes).
	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result("0x" + "11".repeat(130));
	id = Number(call("bt_begin", SEL.FETCH, KIND.SEND_V07, 50));
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 50);
	assert(ev.status === OUTCOME.UNKNOWN, "oversized bundler result outcome Unknown");
	err = api.read_error();
	assert(err.cls === ERR.DECODE && err.variant === api.DECODE_ERR.INVALID_JSON, "oversized result Invalid_Json");
	assert(api.fetch_calls().length === 1, "oversized result one request");

	// Response over the browser adapter response cap.
	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result("0x" + "11".repeat(200));
	id = Number(call("bt_begin", SEL.SMALL_FETCH, KIND.SEND_V07, 51));
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 51);
	assert(ev.status === OUTCOME.UNKNOWN, "adapter oversized outcome Unknown");
	err = api.read_error();
	assert(err.cls === ERR.TRANSPORT, "adapter oversized transport error");
	assert(err.variant === api.TRANSPORT_ERR.RESPONSE_TOO_LARGE, "adapter oversized Response_Too_Large");
	api.assert_pending(SEL.SMALL_FETCH, 0, "small fetch oversized");
	assert(fixture.state.calls.length === 1, "adapter oversized one request");
}

module.exports = {
	test_send_success,
	test_send_rejections,
	test_send_bad_responses,
};
