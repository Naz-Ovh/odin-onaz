// Isolated js_wasm32 Node suite for rpc.eth_call_params_write over the default
// browser Fetch_Adapter and Provider_Adapter with deterministic fake channels.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const {
	EXPECTED_CASES,
	VALIDATION_ERRORS,
	build_opt_in_wasm,
	create_fake_fetch,
	create_fake_provider,
	response_ok,
	response_error,
	install_runtime,
	instantiate,
	settle,
} = require("./fixtures.cjs");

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

async function assert_validation_errors(ctx) {
	const { logs, fetch_calls, provider_calls } = ctx;
	for (const entry of VALIDATION_ERRORS) {
		for (const use_provider of [0, 1]) {
			const fetch_before = fetch_calls.length;
			const provider_before = provider_calls.length;
			const events_before = logs.events.length;
			const code = call(ctx, "sim_test_run", entry.case_id, use_provider);
			assert(code === entry.error, `${entry.label} code=${code}`);
			assert(fetch_calls.length === fetch_before, `${entry.label} issued no fetch`);
			assert(provider_calls.length === provider_before, `${entry.label} issued no provider request`);
			assert(logs.events.length === events_before, `${entry.label} emitted no event`);
		}
	}
	await settle();
	assert(logs.failures.length === 0, `validation failures: ${logs.failures.join("; ")}`);
}

function assert_wire_params(case_id, params, source) {
	const expected = EXPECTED_CASES[case_id];
	assert(JSON.stringify(params) === JSON.stringify(expected), `${source} case ${case_id} exact Geth params`);
}

async function run_fetch_case(ctx, case_id) {
	const { logs, fetch_calls } = ctx;
	const before = fetch_calls.length;
	const events_before = logs.events.length;
	const code = call(ctx, "sim_test_run", case_id, 0);
	assert(code === 0, `fetch case ${case_id} builder accepted`);
	assert(fetch_calls.length === before + 1, `fetch case ${case_id} one request`);
	const request = fetch_calls[before];
	assert(request.url === "http://simulation.test/rpc", `fetch case ${case_id} default endpoint`);
	assert(request.method === "eth_call", `fetch case ${case_id} method`);
	assert_wire_params(case_id, request.params, "fetch");
	const expected_body = `{"jsonrpc":"2.0","id":${request.id},"method":"eth_call","params":${JSON.stringify(EXPECTED_CASES[case_id])}}`;
	assert(request.body === expected_body, `fetch case ${case_id} exact raw wire body`);
	const fetch_wire = request.body.slice(request.body.indexOf('"params":') + 9, -1);
	request.resolve(response_ok(request.id, "0x1234"));
	await settle();
	assert(logs.events.length === events_before + 1, `fetch case ${case_id} one callback`);
	const event = logs.events[logs.events.length - 1];
	assert(event.channel === 0 && event.id === request.id, `fetch case ${case_id} callback identity`);
	assert(!event.err_present && JSON.parse(event.result) === "0x1234", `fetch case ${case_id} result propagation`);
	return fetch_wire;
}

async function run_provider_case(ctx, case_id, fetch_wire) {
	const { logs, provider_calls } = ctx;
	const before = provider_calls.length;
	const events_before = logs.events.length;
	const code = call(ctx, "sim_test_run", case_id, 1);
	assert(code === 0, `provider case ${case_id} builder accepted`);
	assert(provider_calls.length === before + 1, `provider case ${case_id} one request`);
	const request = provider_calls[before];
	assert(request.method === "eth_call", `provider case ${case_id} method`);
	assert_wire_params(case_id, request.params, "provider");
	assert(JSON.stringify(request.params) === fetch_wire, `provider case ${case_id} matches fetch wire params`);
	request.resolve("0x5678");
	await settle();
	assert(logs.events.length === events_before + 1, `provider case ${case_id} one callback`);
	const event = logs.events[logs.events.length - 1];
	assert(event.channel === 1 && !event.err_present, `provider case ${case_id} success callback`);
	assert(JSON.parse(event.result) === "0x5678", `provider case ${case_id} result propagation`);
}

async function assert_wire_cases(ctx) {
	for (const case_id of Object.keys(EXPECTED_CASES).map(Number)) {
		const fetch_wire = await run_fetch_case(ctx, case_id);
		await run_provider_case(ctx, case_id, fetch_wire);
	}
}

async function assert_error_propagation(ctx) {
	const { logs, fetch_calls, provider_calls } = ctx;
	const fetch_before = fetch_calls.length;
	const events_before = logs.events.length;
	assert(call(ctx, "sim_test_run", 5, 0) === 0, "fetch revert build");
	const fetch_request = fetch_calls[fetch_before];
	const revert_error = {
		code: 3,
		message: "execution reverted",
		data: "0x4e487b71",
	};
	fetch_request.resolve(response_error(fetch_request.id, revert_error));
	await settle();
	assert(logs.events.length === events_before + 1, "fetch revert callback");
	const fetch_event = logs.events[logs.events.length - 1];

	const provider_before = provider_calls.length;
	const provider_events_before = logs.events.length;
	assert(call(ctx, "sim_test_run", 5, 1) === 0, "provider revert build");
	const provider_request = provider_calls[provider_before];
	provider_request.reject(revert_error);
	await settle();
	assert(logs.events.length === provider_events_before + 1, "provider revert callback");
	const provider_event = logs.events[logs.events.length - 1];
	for (const [label, event] of [["fetch", fetch_event], ["provider", provider_event]]) {
		assert(event.err_present && event.err_kind === 1 && event.err_code === 3, `${label} revert code/kind`);
		assert(event.message === "execution reverted", `${label} revert message`);
		assert(event.data === "0x4e487b71", `${label} revert data`);
		assert(event.result === "", `${label} revert has no result`);
	}
	assert(fetch_event.channel === 0 && provider_event.channel === 1, "revert channel identity");
}

async function run_suite(wasm_bytes) {
	install_runtime();
	const fetch_harness = create_fake_fetch();
	const provider_harness = create_fake_provider();
	const ctx = instantiate(wasm_bytes, fetch_harness, provider_harness);
	ctx.fetch_calls = fetch_harness.calls;
	ctx.provider_calls = provider_harness.calls;
	assert(call(ctx, "sim_test_init") === 0, "browser adapters init");
	assert(ctx.fetch_calls.length === 0 && ctx.provider_calls.length === 0, "init makes no request");
	await assert_validation_errors(ctx);
	await assert_wire_cases(ctx);
	await assert_error_propagation(ctx);
	assert(ctx.logs.failures.length === 0, `internal failures: ${ctx.logs.failures.join("; ")}`);
	call(ctx, "sim_test_destroy");
	console.log(
		`simulation_test: passed ${passed} assertions ` +
		`(valid=${Object.keys(EXPECTED_CASES).length}, validation=${VALIDATION_ERRORS.length}, fetch=${ctx.fetch_calls.length}, provider=${ctx.provider_calls.length})`,
	);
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
	if (!wasm_path) {
		const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-simulation-run-"));
		const built = path.join(temp_dir, "simulation_test.wasm");
		try {
			build_opt_in_wasm(built);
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
	} else {
		await run_suite(fs.readFileSync(wasm_path));
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
