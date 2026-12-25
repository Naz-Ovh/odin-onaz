// Opt-in js_wasm32 Node fixture for asynchronous ENS resolution through the
// Fetch adapter against a local loopback JSON-RPC fixture.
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

function read_address(ctx) {
	const ptr = Number(ctx.call("ens_test_result_addr_ptr")) >>> 0;
	assert(ptr !== 0, "address result pointer");
	const bytes = new Uint8Array(ctx.wmi.memory.buffer, ptr, 20);
	return "0x" + Buffer.from(bytes).toString("hex");
}

function read_text(ctx) {
	const len = Number(ctx.call("ens_test_result_text_len"));
	if (len <= 0) {
		return "";
	}
	const ptr = Number(ctx.call("ens_test_result_text_ptr")) >>> 0;
	assert(ptr !== 0, "text result pointer");
	const bytes = new Uint8Array(ctx.wmi.memory.buffer, ptr, len);
	return Buffer.from(bytes).toString("utf8");
}

function assert_wire(record, expected_data, label) {
	assert(record !== undefined, label + ": fetch request captured");
	assert(record.raw === JSON.stringify(record.body), label + ": canonical JSON bytes");
	const want = {
		jsonrpc: "2.0",
		id: record.body.id,
		method: "eth_call",
		params: [{ to: F.RESOLVER, data: expected_data }, F.BLOCK],
	};
	assert(JSON.stringify(record.body) === JSON.stringify(want), label + ": exact eth_call wire");
}

async function run_case(ctx, fixture, case_id, responses) {
	fixture.state.responses = responses.slice();
	fixture.state.fetchRequests.length = 0;
	const done = ctx.done_waiter();
	const rc = Number(ctx.call("ens_test_start", case_id));
	assert(rc === 0, `case ${case_id}: request submitted`);
	const completion = await done;
	assert(completion.case_id === case_id, `case ${case_id}: completion id`);
	return completion;
}

async function run_wasm(wasm_bytes) {
	const fixture = F.create_fixture();
	const url = await fixture.start();
	try {
		F.odin_root();
		const ctx = F.instantiate(wasm_bytes, fixture, url);
		const init_rc = Number(ctx.call("ens_test_init"));
		assert(init_rc === 0, "Fetch adapter initialized");

		// 1. resolve_address known answer and exact wire.
		const resolve_done = await run_case(ctx, fixture, 1, [
			{ result: F.VITALIK_RESOLVE_RESULT },
		]);
		assert(resolve_done.status === 0, "resolve_address succeeds");
		assert(Number(ctx.call("ens_test_result_kind")) === 1, "resolve_address kind");
		assert(read_address(ctx) === F.VITALIK, "resolve_address known answer");
		assert(fixture.state.fetchRequests.length === 1, "resolve_address one request");
		assert_wire(fixture.state.fetchRequests[0], F.VITALIK_RESOLVE_CALL, "resolve_address");

		// 2. get_text known answer and exact wire.
		const text_done = await run_case(ctx, fixture, 2, [
			{ result: F.TEXT_RESOLVE_RESULT },
		]);
		assert(text_done.status === 0, "get_text succeeds");
		assert(Number(ctx.call("ens_test_result_kind")) === 2, "get_text kind");
		assert(read_text(ctx) === "hello", "get_text known answer");
		assert(fixture.state.fetchRequests.length === 1, "get_text one request");
		assert_wire(fixture.state.fetchRequests[0], F.TEXT_RESOLVE_CALL, "get_text");

		// 3. lookup_address reverse then forward on the same resolver and block.
		const lookup_done = await run_case(ctx, fixture, 3, [
			{ result: F.VITALIK_REVERSE_RESULT },
			{ result: F.VITALIK_RESOLVE_RESULT },
		]);
		assert(lookup_done.status === 0, "lookup_address succeeds");
		assert(Number(ctx.call("ens_test_result_kind")) === 2, "lookup_address kind");
		assert(read_text(ctx) === "vitalik.eth", "lookup_address confirmed name");
		assert(fixture.state.fetchRequests.length === 2, "lookup_address two requests");
		assert_wire(fixture.state.fetchRequests[0], F.VITALIK_REVERSE_CALL, "lookup reverse");
		assert_wire(fixture.state.fetchRequests[1], F.VITALIK_RESOLVE_CALL, "lookup forward");
		assert(
			fixture.state.fetchRequests[0].body.params[1] ===
				fixture.state.fetchRequests[1].body.params[1],
			"lookup keeps the same block tag across steps",
		);
		assert(
			fixture.state.fetchRequests[0].body.params[0].to === F.RESOLVER &&
				fixture.state.fetchRequests[1].body.params[0].to === F.RESOLVER,
			"lookup keeps the same resolver address across steps",
		);

		// 4. Forward mismatch is rejected after both requests.
		const mismatch_done = await run_case(ctx, fixture, 4, [
			{ result: F.VITALIK_REVERSE_RESULT },
			{ result: F.MISMATCH_RESOLVE_RESULT },
		]);
		assert(mismatch_done.status === 14, "lookup_address forward mismatch rejected");
		assert(fixture.state.fetchRequests.length === 2, "mismatch two requests");
		assert_wire(fixture.state.fetchRequests[0], F.VITALIK_REVERSE_CALL, "mismatch reverse");
		assert_wire(fixture.state.fetchRequests[1], F.VITALIK_RESOLVE_CALL, "mismatch forward");

		// 5. Malformed ABI result is rejected by the shared strict decoder.
		const malformed_done = await run_case(ctx, fixture, 5, [{ result: "0x" }]);
		assert(malformed_done.status === 14, "malformed result rejected");
		assert(fixture.state.fetchRequests.length === 1, "malformed one request");
		assert_wire(fixture.state.fetchRequests[0], F.VITALIK_RESOLVE_CALL, "malformed");

		// 6. JSON-RPC revert reaches the adapter error path.
		const revert_done = await run_case(ctx, fixture, 6, [{
			error: { code: -32000, message: "execution reverted", data: "0x08c379a0" },
		}]);
		assert(revert_done.status === 12, "revert reported as adapter error");
		assert(revert_done.error_code !== 0, "revert keeps JSON-RPC error code");
		assert(fixture.state.fetchRequests.length === 1, "revert one request");
		assert_wire(fixture.state.fetchRequests[0], F.VITALIK_RESOLVE_CALL, "revert");

		assert(fixture.state.broadcasts.length === 0, "no broadcast or signing method seen");
		assert(fixture.state.allMethods.length === 8, "exactly eight adapter requests");
		assert(
			fixture.state.allMethods.every((method) => method === "eth_call"),
			"every request is eth_call",
		);
		assert(Number(ctx.call("ens_test_destroy")) === 0, "adapters destroyed");
	} finally {
		await fixture.close();
	}
	console.log(`ens_test: passed ${passed} assertions`);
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
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-ens-run-"));
	const built = path.join(temp_dir, "ens_test.wasm");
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
