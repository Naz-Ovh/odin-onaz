"use strict";

const F = require("./fixtures.cjs");
const { sleep } = require("./test_support.cjs");

async function test_init(api) {
	const { call, assert, SEL } = api;
	for (let sel = 0; sel <= 5; sel += 1) {
		assert(Number(call("bt_pending", sel)) === 0, `adapter ${sel} starts idle`);
	}
	assert(Number(call("bt_stray_events")) === 0, "no stray adapter events at init");
	assert(Number(call("bt_last_error_class")) === 0, "no recorded error at init");
}

async function test_discovery_fetch(api) {
	const { call, fixture, assert, read_addresses, assert_fetch_wire, SEL, KIND, EVENT, ERR } = api;
	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result([F.V07_ENTRY, F.V08_ENTRY]);
	const id = Number(call("bt_begin", SEL.FETCH, KIND.DISCOVERY, 1));
	assert(id > 0, "discovery fetch request submitted");
	const ev = await api.wait_event((e) => e.kind === EVENT.DISCOVERY && e.tag === 1);
	assert(ev.status === 0 && ev.a === 2, "discovery fetch succeeded with two entries");
	assert(Number(call("bt_discovery_count")) === 2, "discovery count getter");
	assert(
		JSON.stringify(read_addresses()) === JSON.stringify([F.V07_ENTRY, F.V08_ENTRY]),
		"discovery addresses match server order",
	);
	const calls = api.fetch_calls();
	assert(calls.length === 1, "discovery one HTTP request");
	assert_fetch_wire(calls[0], "eth_supportedEntryPoints", [], "discovery");
	api.assert_pending(SEL.FETCH, 0, "discovery fetch");
	api.assert_no_error("discovery fetch");
	assert(Number(call("bt_last_error_class")) === ERR.NONE, "discovery error class none");
}

async function test_discovery_provider_and_errors(api) {
	const { call, fixture, assert, read_addresses, assert_provider_wire, SEL, KIND, EVENT, ERR } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => {
		assert(rec.channel === "provider", "discovery provider hits provider path");
		reply.result([F.V08_ENTRY]);
	};
	let id = Number(call("bt_begin", SEL.PROVIDER, KIND.DISCOVERY, 2));
	assert(id > 0, "discovery provider request submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.DISCOVERY && e.tag === 2);
	assert(ev.status === 0 && ev.a === 1, "discovery provider succeeded");
	assert(JSON.stringify(read_addresses()) === JSON.stringify([F.V08_ENTRY]), "provider address");
	assert(fixture.state.providerCalls.length === 1, "one provider call");
	assert_provider_wire(fixture.state.providerCalls[0], "eth_supportedEntryPoints", [], "discovery provider");
	const server_calls = api.provider_server_calls();
	assert(server_calls.length === 1, "provider proxy reached loopback fixture");
	assert(server_calls[0].method === "eth_supportedEntryPoints", "provider server method");
	api.assert_pending(SEL.PROVIDER, 0, "discovery provider");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.error(-32601, "method not found", "0xdead");
	id = Number(call("bt_begin", SEL.FETCH, KIND.DISCOVERY, 3));
	assert(id > 0, "discovery error request submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.DISCOVERY && e.tag === 3);
	assert(ev.status === 1 && ev.a === ERR.RPC, "discovery RPC error reported");
	let err = api.read_error();
	assert(err.code === -32601 && err.message === "method not found", "discovery RPC code/message");
	assert(err.data === "0xdead", "discovery RPC data preserved");
	assert(api.fetch_calls().length === 1, "discovery error one request");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result(["0x1234"]);
	id = Number(call("bt_begin", SEL.FETCH, KIND.DISCOVERY, 4));
	assert(id > 0, "malformed discovery submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.DISCOVERY && e.tag === 4);
	assert(ev.status === 1, "malformed discovery rejected");
	err = api.read_error();
	assert(err.cls === ERR.DECODE, "malformed discovery decode error");
	assert(err.variant === api.DECODE_ERR.INVALID_ADDRESS, "malformed discovery invalid address");
	assert(api.fetch_calls().length === 1, "malformed discovery one request");

	api.reset_case();
	fixture.state.handler = (rec, reply) => {
		reply.raw_json(
			`{"jsonrpc":"2.0","id":${rec.body.id},"result":[${" ".repeat(64 * 1024)}]}`,
		);
	};
	id = Number(call("bt_begin", SEL.FETCH, KIND.DISCOVERY, 5));
	assert(id > 0, "oversized discovery submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.DISCOVERY && e.tag === 5);
	assert(ev.status === 1, "oversized discovery rejected");
	err = api.read_error();
	assert(err.cls === ERR.CLIENT, "oversized discovery client error");
	assert(err.variant === api.CLIENT_ERR.INVALID_PARAMS, "oversized discovery Invalid_Params");
	assert(api.fetch_calls().length === 1, "oversized discovery one request");
}

async function test_estimate_operations(api) {
	const { call, fixture, assert, assert_fetch_wire, assert_provider_wire, SEL, KIND, EVENT } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result({
		preVerificationGas: "0x6000",
		verificationGasLimit: "0x20000",
		callGasLimit: "0x40000",
		paymasterPostOpGasLimit: "0x777",
		unknown: { nested: true },
	});
	let id = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V07, 10));
	assert(id > 0, "v0.7 estimate submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 10);
	assert(ev.status === 0, "v0.7 estimate succeeded");
	assert(Number(call("bt_estimate_has_result")) === 1, "v0.7 estimate stored");
	assert(Number(call("bt_estimate_pre_verification_gas")) === 0x6000, "v0.7 preVerificationGas");
	assert(Number(call("bt_estimate_verification_gas_limit")) === 0x20000, "v0.7 verificationGasLimit");
	assert(Number(call("bt_estimate_call_gas_limit")) === 0x40000, "v0.7 callGasLimit");
	assert(Number(call("bt_estimate_has_paymaster_gas")) === 0, "v0.7 no paymaster gas");
	assert(Number(call("bt_estimate_op_call_gas_limit")) === 0x40000, "v0.7 applied op gas");
	let calls = api.fetch_calls();
	assert(calls.length === 1, "v0.7 estimate one request");
	assert_fetch_wire(calls[0], "eth_estimateUserOperationGas", [F.OP_V07, F.V07_ENTRY], "estimate v0.7");
	api.assert_pending(SEL.FETCH, 0, "estimate v0.7");

	api.reset_case();
	fixture.state.handler = (rec, reply) => {
		assert(rec.channel === "provider", "v0.8 estimate provider channel");
		reply.result({
			preVerificationGas: "0x6000",
			verificationGasLimit: "0x20000",
			callGasLimit: "0x40000",
			paymasterVerificationGasLimit: "0x8000",
			paymasterPostOpGasLimit: "0x777",
			unknown: true,
		});
	};
	id = Number(call("bt_begin", SEL.PROVIDER, KIND.ESTIMATE_V08, 11));
	assert(id > 0, "v0.8 estimate submitted via provider");
	ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 11);
	assert(ev.status === 0, "v0.8 estimate succeeded");
	assert(Number(call("bt_estimate_has_paymaster_gas")) === 1, "v0.8 paymaster gas present");
	assert(Number(call("bt_estimate_paymaster_verification_gas")) === 0x8000, "v0.8 paymaster gas value");
	assert(Number(call("bt_estimate_op_call_gas_limit")) === 0x40000, "v0.8 applied call gas");
	assert(Number(call("bt_estimate_op_post_op_gas_limit")) === 0x9c40, "v0.8 postOp preserved");
	assert(fixture.state.providerCalls.length === 1, "v0.8 one provider call");
	assert_provider_wire(
		fixture.state.providerCalls[0],
		"eth_estimateUserOperationGas",
		[F.OP_V08, F.V08_ENTRY],
		"estimate v0.8",
	);
	assert(api.provider_server_calls().length === 1, "v0.8 provider server call");
	api.assert_pending(SEL.PROVIDER, 0, "estimate v0.8");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result({
		preVerificationGas: "0x6000",
		verificationGasLimit: "0x20000",
		callGasLimit: "0x40000",
	});
	id = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_7702, 12));
	assert(id > 0, "EIP-7702 estimate submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 12);
	assert(ev.status === 0, "EIP-7702 estimate succeeded");
	calls = api.fetch_calls();
	assert(calls.length === 1, "EIP-7702 estimate one request");
	assert_fetch_wire(
		calls[0],
		"eth_estimateUserOperationGas",
		[F.OP_7702, F.V08_ENTRY],
		"estimate 7702",
	);
	assert(Number(call("bt_estimate_op_call_gas_limit")) === 0x40000, "EIP-7702 applied call gas");
	api.assert_pending(SEL.FETCH, 0, "estimate 7702");
}

async function test_estimate_errors(api) {
	const { call, fixture, assert, SEL, KIND, EVENT, ERR, GAS_ERR } = api;

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.error(-32521, "AA21 didn't pay prefund", "0xdeadbeef");
	let id = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V08, 13));
	assert(id > 0, "estimate RPC error submitted");
	let ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 13);
	assert(ev.status === 1 && ev.a === ERR.RPC, "estimate RPC error status");
	let err = api.read_error();
	assert(err.code === -32521, "estimate RPC failure code");
	assert(err.message === "AA21 didn't pay prefund", "estimate RPC message");
	assert(err.data === "0xdeadbeef", "estimate RPC data");
	assert(api.fetch_calls().length === 1, "estimate error one request");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result({
		preVerificationGas: "0x6000",
		verificationGasLimit: "0x20000",
	});
	id = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V07, 14));
	assert(id > 0, "estimate missing field submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 14);
	assert(ev.status === 1, "estimate missing field rejected");
	err = api.read_error();
	assert(err.cls === ERR.BUNDLER_GAS && err.variant === GAS_ERR.MISSING_FIELD, "missing field error");

	api.reset_case();
	fixture.state.handler = (rec, reply) => {
		reply.raw_json(
			`{"jsonrpc":"2.0","id":${rec.body.id},"result":{"preVerificationGas":"0x1",` +
			`"preVerificationGas":"0x2","verificationGasLimit":"0x1","callGasLimit":"0x1"}}`,
		);
	};
	id = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V07, 15));
	assert(id > 0, "estimate duplicate field submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 15);
	assert(ev.status === 1, "estimate duplicate field rejected");
	err = api.read_error();
	assert(err.cls === ERR.BUNDLER_GAS && err.variant === GAS_ERR.DUPLICATE_FIELD, "duplicate field error");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result([]);
	id = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V07, 16));
	assert(id > 0, "estimate wrong type submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 16);
	assert(ev.status === 1, "estimate wrong type rejected");
	err = api.read_error();
	assert(err.cls === ERR.BUNDLER_GAS && err.variant === GAS_ERR.WRONG_TYPE, "wrong type error");

	api.reset_case();
	fixture.state.handler = (rec, reply) => reply.result({
		preVerificationGas: "0x1",
		verificationGasLimit: "0x1",
		callGasLimit: "0x1",
		pad: "a".repeat(17000),
	});
	id = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V07, 17));
	assert(id > 0, "oversized estimate submitted");
	ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 17);
	assert(ev.status === 1, "oversized estimate rejected");
	err = api.read_error();
	assert(err.cls === ERR.BUNDLER_GAS && err.variant === GAS_ERR.INVALID_SIZE, "estimate invalid size");
	assert(api.fetch_calls().length === 1, "estimate oversized one request");
}

async function test_out_of_order(api) {
	const { call, fixture, assert, SEL, KIND, EVENT, assert_fetch_wire } = api;

	api.reset_case();
	fixture.state.handler = () => {};
	const id_v07 = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V07, 11));
	const id_v08 = Number(call("bt_begin", SEL.FETCH, KIND.ESTIMATE_V08, 12));
	assert(id_v07 > 0 && id_v08 > 0, "two concurrent fetch estimates submitted");
	assert(Number(call("bt_pending", SEL.FETCH)) === 2, "two fetch requests pending");
	for (let i = 0; i < 100 && fixture.state.calls.length < 2; i += 1) {
		await sleep(5);
	}
	const calls = api.fetch_calls();
	assert(calls.length === 2, "two estimate HTTP requests reached fixture");
	const call_v08 = calls.find((c) => c.body.params[0].paymaster === F.PAYMASTER);
	const call_v07 = calls.find((c) => c.body.params[0].paymaster === undefined);
	assert(call_v07 !== undefined && call_v08 !== undefined, "both operation requests identified");
	assert_fetch_wire(call_v07, "eth_estimateUserOperationGas", [F.OP_V07, F.V07_ENTRY], "ooo v07");
	assert_fetch_wire(call_v08, "eth_estimateUserOperationGas", [F.OP_V08, F.V08_ENTRY], "ooo v08");
	call_v08.reply.result({
		preVerificationGas: "0x4444",
		verificationGasLimit: "0x5555",
		callGasLimit: "0x6666",
		paymasterVerificationGasLimit: "0x7777",
	});
	let ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 12);
	assert(ev.status === 0, "second-started request answered first");
	assert(Number(call("bt_estimate_pre_verification_gas")) === 0x4444, "v0.8 estimate matched by id");
	assert(Number(call("bt_estimate_paymaster_verification_gas")) === 0x7777, "v0.8 paymaster gas");
	assert(Number(call("bt_pending", SEL.FETCH)) === 1, "one fetch request still pending");
	call_v07.reply.result({
		preVerificationGas: "0x1111",
		verificationGasLimit: "0x2222",
		callGasLimit: "0x3333",
	});
	ev = await api.wait_event((e) => e.kind === EVENT.ESTIMATE && e.tag === 11);
	assert(ev.status === 0, "first-started request answered second");
	assert(Number(call("bt_estimate_pre_verification_gas")) === 0x1111, "v0.7 estimate matched by id");
	assert(Number(call("bt_estimate_has_paymaster_gas")) === 0, "v0.7 estimate has no paymaster gas");
	assert(Number(call("bt_pending", SEL.FETCH)) === 0, "no fetch requests pending after out-of-order");

	api.reset_case();
	const held = [];
	fixture.state.providerHandler = (args) => new Promise((resolve) => {
		held.push({ args, resolve });
	});
	const pid_v07 = Number(call("bt_begin", SEL.PROVIDER, KIND.SEND_V07, 21));
	const pid_v08 = Number(call("bt_begin", SEL.PROVIDER, KIND.SEND_V08, 22));
	assert(pid_v07 > 0 && pid_v08 > 0, "two concurrent provider sends submitted");
	assert(Number(call("bt_pending", SEL.PROVIDER)) === 2, "two provider requests pending");
	assert(held.length === 2 && fixture.state.providerCalls.length === 2, "two provider calls started");
	api.assert_provider_wire(fixture.state.providerCalls[0], "eth_sendUserOperation", [F.OP_V07, F.V07_ENTRY], "ooo provider v07");
	api.assert_provider_wire(fixture.state.providerCalls[1], "eth_sendUserOperation", [F.OP_V08, F.V08_ENTRY], "ooo provider v08");
	held[1].resolve(F.HASH_V08);
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 22);
	assert(ev.status === 1, "provider second send answered first");
	assert(api.read_send().user_hash === F.HASH_V08, "provider v0.8 hash after out-of-order");
	held[0].resolve(F.HASH_V07);
	ev = await api.wait_event((e) => e.kind === EVENT.SEND && e.tag === 21);
	assert(ev.status === 1, "provider first send answered second");
	assert(api.read_send().user_hash === F.HASH_V07, "provider v0.7 hash after out-of-order");
	assert(Number(call("bt_pending", SEL.PROVIDER)) === 0, "no provider requests pending after out-of-order");
}

async function test_cancel_direct(api) {
	const { call, fixture, assert, SEL, KIND, OUTCOME } = api;

	const cases = [
		{ kind: KIND.DISCOVERY, tag: 31, method: "eth_supportedEntryPoints", params: [], result: [F.V07_ENTRY], label: "discovery" },
		{ kind: KIND.ESTIMATE_V07, tag: 32, method: "eth_estimateUserOperationGas", params: [F.OP_V07, F.V07_ENTRY], result: { preVerificationGas: "0x1", verificationGasLimit: "0x1", callGasLimit: "0x1" }, label: "estimate" },
		{ kind: KIND.SEND_V07, tag: 33, method: "eth_sendUserOperation", params: [F.OP_V07, F.V07_ENTRY], result: F.HASH_V07, label: "send" },
	];
	for (const item of cases) {
		api.reset_case();
		fixture.state.handler = () => {};
		const id = Number(call("bt_begin", SEL.FETCH, item.kind, item.tag));
		assert(id > 0, `${item.label} submitted before cancel`);
		api.assert_pending(SEL.FETCH, 1, `${item.label} before cancel`);
		await api.wait_calls(1, item.label + " cancel");
		assert(fixture.state.calls.length === 1, `${item.label} one wire request before cancel`);
		assert(fixture.state.calls[0].method === item.method, `${item.label} cancel method`);
		assert(
			JSON.stringify(fixture.state.calls[0].params) === JSON.stringify(item.params),
			`${item.label} cancel params`,
		);
		const cancelled = Number(call("bt_cancel", SEL.FETCH, BigInt(id)));
		assert(cancelled === 1, `${item.label} cancel accepted`);
		api.assert_pending(SEL.FETCH, 0, `${item.label} after cancel`);
		fixture.state.calls[0].reply.result(item.result);
		await api.assert_no_event(item.label + " late reply ignored");
		assert(fixture.state.calls.length === 1, `${item.label} no retried request`);
	}

	api.reset_case();
	let held = null;
	fixture.state.providerHandler = () => new Promise((resolve) => {
		held = resolve;
	});
	const pid = Number(call("bt_begin", SEL.PROVIDER, KIND.ESTIMATE_V08, 34));
	assert(pid > 0, "provider estimate submitted before cancel");
	api.assert_pending(SEL.PROVIDER, 1, "provider before cancel");
	assert(fixture.state.providerCalls.length === 1, "provider one call before cancel");
	const cancelled = Number(call("bt_cancel", SEL.PROVIDER, BigInt(pid)));
	assert(cancelled === 1, "provider cancel accepted");
	api.assert_pending(SEL.PROVIDER, 0, "provider after cancel");
	assert(held !== null, "provider promise captured");
	held({
		preVerificationGas: "0x6000",
		verificationGasLimit: "0x20000",
		callGasLimit: "0x40000",
		paymasterVerificationGasLimit: "0x8000",
	});
	await api.assert_no_event("provider late promise ignored");
	assert(fixture.state.providerCalls.length === 1, "provider no retried call");
	assert(fixture.state.calls.length === 0, "provider scripted no HTTP request");
	assert(Number(call("bt_cancel", SEL.PROVIDER, BigInt(pid))) === 0, "repeat cancel rejected");
	assert(Number(call("bt_stray_events")) === 0, "no stray adapter events after cancels");
}

module.exports = {
	test_init,
	test_discovery_fetch,
	test_discovery_provider_and_errors,
	test_estimate_operations,
	test_estimate_errors,
	test_out_of_order,
	test_cancel_direct,
};
