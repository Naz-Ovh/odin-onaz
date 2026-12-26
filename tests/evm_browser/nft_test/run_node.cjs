// Isolated js_wasm32 Node suite for committed async_nft typed reads through
// the actual browser Fetch_Adapter and Provider_Adapter over local fake
// channels. No default example module or host code is modified.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const F = require("./fixtures.cjs");

const MAX_CALLDATA_HEX = 1024;
const MAX_REPORT_BYTES = 256;

let passed = 0;
function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
	passed += 1;
}

function call(ctx, name, ...args) {
	return ctx.exports[name](...args, ctx.exports.default_context_ptr());
}

function is_signing_or_dispatch(method) {
	return method.startsWith("eth_send") ||
		method.startsWith("eth_sign") ||
		method === "personal_sign" ||
		method.startsWith("wallet_");
}

function expected_params(query) {
	return [{ to: query.token, data: query.data }, query.block];
}

function assert_init_is_idle(ctx) {
	const all_calls = [...ctx.fetch_calls, ...ctx.provider_calls];
	assert(all_calls.length === 0, "init dispatches no fetch or provider request");
	assert(ctx.reports.length === 0, "init completes no case");
	assert(call(ctx, "nft_test_pending") === 0, "init leaves no pending slot");
	assert(!all_calls.some((entry) => is_signing_or_dispatch(entry.method)),
		"init performs no signing or dispatch");
}

async function run_case(ctx, test_case, wire_by_query) {
	const label = `case ${test_case.id} ${test_case.query}/${test_case.source}`;
	const query = F.QUERIES[test_case.query];
	const expected = expected_params(query);
	const fetch_before = ctx.fetch_calls.length;
	const provider_before = ctx.provider_calls.length;
	const report_before = ctx.reports.length;

	assert(Number(call(ctx, "nft_test_start", test_case.id)) === 0, `${label}: begin accepted`);
	assert(Number(call(ctx, "nft_test_pending")) === 1, `${label}: one pending slot`);

	const chosen_calls = test_case.source === "fetch" ? ctx.fetch_calls : ctx.provider_calls;
	const other_calls = test_case.source === "fetch" ? ctx.provider_calls : ctx.fetch_calls;
	const chosen_before = test_case.source === "fetch" ? fetch_before : provider_before;
	const other_before = test_case.source === "fetch" ? provider_before : fetch_before;
	assert(chosen_calls.length === chosen_before + 1, `${label}: one chosen adapter request`);
	assert(other_calls.length === other_before, `${label}: other adapter remains idle`);

	const request = chosen_calls[chosen_calls.length - 1];
	assert(request.method === "eth_call", `${label}: eth_call method`);
	assert(expected[0].data.length <= MAX_CALLDATA_HEX, `${label}: bounded calldata`);
	assert(JSON.stringify(request.params) === JSON.stringify(expected), `${label}: exact request params`);
	const parity = wire_by_query.get(test_case.query);
	if (parity) {
		assert(JSON.stringify(request.params) === JSON.stringify(parity), `${label}: fetch provider parity`);
	} else {
		wire_by_query.set(test_case.query, request.params);
	}
	if (test_case.source === "fetch") {
		assert(request.url === F.URL, `${label}: fetch endpoint`);
		const expected_body = JSON.stringify({
			jsonrpc: "2.0",
			id: request.id,
			method: "eth_call",
			params: expected,
		});
		assert(request.body === expected_body, `${label}: exact fetch wire body`);
		request.resolve(F.response_ok(request.id, test_case.result));
	} else {
		request.resolve(test_case.result);
	}
	await F.settle();

	assert(ctx.reports.length === report_before + 1, `${label}: one completion report`);
	const report = ctx.reports[ctx.reports.length - 1];
	assert(report.case_id === test_case.id, `${label}: report case id`);
	assert(report.status === test_case.expect.status, `${label}: report status`);
	assert(report.value.length <= MAX_REPORT_BYTES, `${label}: bounded report value`);
	if (test_case.expect.status === F.STATUS_OK) {
		assert(report.error_tag === 0, `${label}: no error tag`);
		assert(report.value.equals(test_case.expect.value), `${label}: decoded value bytes`);
	} else {
		assert(report.error_tag === test_case.expect.error_tag, `${label}: error tag`);
		assert(report.value.length === 0, `${label}: no decoded value`);
	}
	assert(Number(call(ctx, "nft_test_pending")) === 0, `${label}: pending cleared`);
}

async function run_suite(wasm_bytes) {
	F.install_runtime();
	const fetch_harness = F.create_fake_fetch();
	const provider_harness = F.create_fake_provider();
	const ctx = F.instantiate(wasm_bytes, fetch_harness, provider_harness);
	ctx.fetch_calls = fetch_harness.calls;
	ctx.provider_calls = provider_harness.calls;

	assert(Number(call(ctx, "nft_test_init")) === 0, "browser adapters initialized");
	assert_init_is_idle(ctx);

	const wire_by_query = new Map();
	for (const test_case of F.CASES) {
		await run_case(ctx, test_case, wire_by_query);
	}

	const all_calls = [...ctx.fetch_calls, ...ctx.provider_calls];
	const methods = all_calls.map((entry) => entry.method);
	assert(ctx.fetch_calls.length === 25, "twenty-five Fetch adapter requests");
	assert(ctx.provider_calls.length === 24, "twenty-four Provider adapter requests");
	assert(methods.length === 49, "forty-nine total adapter requests");
	assert(methods.every((method) => method === "eth_call"), "only eth_call methods");
	assert(!methods.some((method) => is_signing_or_dispatch(method)),
		"no signing or dispatch method across suite");
	assert(all_calls.every((entry) => entry.params &&
		entry.params.length === 2 && entry.params[1] !== undefined),
		"every request carries call object and block tag");
	assert(Number(call(ctx, "nft_test_pending")) === 0, "all cases settled");
	call(ctx, "nft_test_destroy");
	assert(Number(call(ctx, "nft_test_pending")) === 0, "destroy leaves no pending slot");
	assert(ctx.fetch_calls.length === 25 && ctx.provider_calls.length === 24,
		"destroy dispatches no request");

	console.log(`nft_test: passed ${passed} assertions`);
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
	if (wasm_path) {
		await run_suite(fs.readFileSync(wasm_path));
		return;
	}
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-nft-run-"));
	const built = path.join(temp_dir, "nft_test.wasm");
	try {
		F.build_opt_in_wasm(built);
		await run_suite(fs.readFileSync(built));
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
