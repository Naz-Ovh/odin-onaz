// Opt-in js_wasm32 Node fixture for typed async Multicall3 with Fetch and
// EIP-1193 provider adapters. Runs only local loopback fixtures.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const F = require("./fixtures.cjs");

let passed = 0;
function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
	passed += 1;
}

function read_results(ctx) {
	const count = Number(ctx.call("m3_test_result_count"));
	const results = [];
	for (let i = 0; i < count; i += 1) {
		const success = Number(ctx.call("m3_test_result_success", i));
		const len = Number(ctx.call("m3_test_result_data_len", i));
		const ptr = Number(ctx.call("m3_test_result_data_ptr", i)) >>> 0;
		const bytes = len > 0
			? Buffer.from(new Uint8Array(ctx.wmi.memory.buffer, ptr, len))
			: Buffer.alloc(0);
		results.push({ success, bytes });
	}
	return results;
}

function expect_results(ctx, label) {
	const results = read_results(ctx);
	assert(results.length === 3, label + ": three retained results");
	return results;
}

async function run_case(ctx, fixture, case_id, result_wire) {
	fixture.state.fetchResult = result_wire;
	fixture.state.providerResult = result_wire;
	const done = ctx.done_waiter();
	const rc = Number(ctx.call("m3_test_start", case_id));
	assert(rc === 0, `case ${case_id}: request submitted`);
	const completion = await done;
	assert(completion.case_id === case_id, `case ${case_id}: completion id`);
	return completion;
}

function assert_fetch_wire(record, expected_data, label) {
	assert(record !== undefined, label + ": fetch request captured");
	assert(record.raw === JSON.stringify(record.body), label + ": canonical JSON bytes");
	const want = {
		jsonrpc: "2.0",
		id: record.body.id,
		method: "eth_call",
		params: [{ to: F.CONTRACT, data: expected_data }, F.BLOCK],
	};
	assert(JSON.stringify(record.body) === JSON.stringify(want), label + ": exact fetch aggregate3 wire");
}

function assert_provider_wire(record, expected_data, label) {
	assert(record !== undefined, label + ": provider request captured");
	const want = {
		method: "eth_call",
		params: [{ to: F.CONTRACT, data: expected_data }, F.BLOCK],
	};
	assert(JSON.stringify(record.args) === JSON.stringify(want), label + ": exact provider aggregate3 wire");
}

async function run_wasm(wasm_bytes) {
	const fixture = F.create_fixture();
	const url = await fixture.start();
	try {
		F.odin_root();
		const ctx = F.instantiate(wasm_bytes, fixture, url);
		const init_rc = Number(ctx.call("m3_test_init"));
		assert(init_rc === 0, "adapters initialized");

		// 1. Fetch mixed results: owned result survives callback exit.
		fixture.state.fetchRequests.length = 0;
		fixture.state.providerRequests.length = 0;
		const mixed = await run_case(ctx, fixture, 1, F.RESULT_WIRE_MAIN);
		assert(mixed.status === 0 && mixed.result_count === 3, "fetch mixed decode succeeds");
		assert(fixture.state.fetchRequests.length === 1, "fetch mixed one request");
		assert(fixture.state.providerRequests.length === 0, "fetch case never uses provider");
		assert_fetch_wire(fixture.state.fetchRequests[0], F.WIRE_MAIN, "fetch mixed");
		const fetch_results = expect_results(ctx, "fetch");
		assert(fetch_results[0].success === 0, "fetch failed result retained as failure");
		assert(fetch_results[0].bytes.toString("hex") === F.FAILURE_HEX, "fetch retained failed payload after callback");
		assert(fetch_results[1].success === 1, "fetch success result");
		assert("0x" + fetch_results[1].bytes.toString("hex") === F.SUCCESS_WORD, "fetch successful payload");
		assert(fetch_results[2].success === 1 && fetch_results[2].bytes.length === 0, "fetch empty success payload");

		// 2. Provider mixed results: borrowed scratch views stay valid after callback.
		fixture.state.fetchRequests.length = 0;
		fixture.state.providerRequests.length = 0;
		const provider_mixed = await run_case(ctx, fixture, 2, F.RESULT_WIRE_MAIN);
		assert(provider_mixed.status === 0 && provider_mixed.result_count === 3, "provider mixed decode succeeds");
		assert(fixture.state.providerRequests.length === 1, "provider mixed one request");
		assert(fixture.state.fetchRequests.length === 0, "provider case never uses fetch");
		assert_provider_wire(fixture.state.providerRequests[0], F.WIRE_MAIN, "provider mixed");
		const provider_results = expect_results(ctx, "provider");
		assert(provider_results[0].success === 0, "provider failed result retained as failure");
		assert(provider_results[0].bytes.toString("hex") === F.FAILURE_HEX, "provider retained failed payload");
		assert(provider_results[1].success === 1, "provider success result");
		assert("0x" + provider_results[1].bytes.toString("hex") === F.SUCCESS_WORD, "provider successful payload");
		assert(provider_results[2].success === 1 && provider_results[2].bytes.length === 0, "provider empty success");

		// 3. Fetch rejection: allowFailure=false with success=false.
		fixture.state.fetchRequests.length = 0;
		fixture.state.providerRequests.length = 0;
		const reject_policy = await run_case(ctx, fixture, 3, F.RESULT_WIRE_DENY);
		assert(reject_policy.status === 13 && reject_policy.error_code === -32602 && reject_policy.result_count === 0,
			"allowFailure policy rejection maps to Invalid_Params");
		assert(fixture.state.fetchRequests.length === 1, "policy rejection request captured");
		assert_fetch_wire(fixture.state.fetchRequests[0], F.WIRE_DENY, "fetch deny");
		assert(Number(ctx.call("m3_test_result_count")) === 0, "policy rejection retains no result");

		// 4. Provider rejection: result count mismatch.
		fixture.state.fetchRequests.length = 0;
		fixture.state.providerRequests.length = 0;
		const reject_count = await run_case(ctx, fixture, 4, F.RESULT_WIRE_COUNT);
		assert(reject_count.status === 13 && reject_count.error_code === -32603 && reject_count.result_count === 0,
			"count mismatch rejected before result publication");
		assert(fixture.state.providerRequests.length === 1, "count rejection request captured");
		assert_provider_wire(fixture.state.providerRequests[0], F.WIRE_TWO, "provider count mismatch");
		assert(Number(ctx.call("m3_test_result_count")) === 0, "count rejection retains no result");

		// 5. Only read-only eth_call traffic; no broadcast or signing method.
		assert(fixture.state.broadcasts.length === 0, "no broadcast or signing method seen");
		assert(fixture.state.allMethods.length === 4, "exactly four adapter requests");
		assert(fixture.state.allMethods.every((method) => method === "eth_call"), "every request is eth_call");
		assert(Number(ctx.call("m3_test_destroy")) === 0, "adapters destroyed");
	} finally {
		await fixture.close();
	}
	console.log(`multicall3_test: passed ${passed} assertions`);
}

async function main() {
	let wasm_path = null;
	const args = process.argv.slice(2);
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] === "--wasm" && i + 1 < args.length) {
			wasm_path = path.resolve(args[i + 1]);
			i += 1;
		} else if (!args[i].startsWith("--") && !wasm_path) {
			wasm_path = path.resolve(args[i]);
		}
	}
	const odin = F.odin_root();
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(odin, "core", "sys", "wasm", "js", "odin.js"));
	if (wasm_path) {
		await run_wasm(fs.readFileSync(wasm_path));
		return;
	}
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-multicall3-run-"));
	const built = path.join(temp_dir, "multicall3_test.wasm");
	try {
		F.build_opt_in_wasm(built);
		await run_wasm(fs.readFileSync(built));
	} finally {
		try {
			fs.unlinkSync(built);
		} catch (_err) {
			// Already gone.
		}
		try {
			fs.rmdirSync(temp_dir);
		} catch (_err) {
			// Already gone.
		}
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
