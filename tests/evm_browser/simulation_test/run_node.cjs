// Isolated js_wasm32 Node suite for rpc.eth_call_params_write over the default
// browser Fetch_Adapter and Provider_Adapter with deterministic fake channels.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const {
	EXPECTED_CASES,
	VALIDATION_ERRORS,
	TYPED_VALIDATION_ERRORS,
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

async function run_fetch_case(ctx, case_id, entry = "sim_test_run", mutate_after_begin = false) {
	const { logs, fetch_calls } = ctx;
	const label = entry === "sim_test_run" ? `fetch case ${case_id}` : `typed fetch case ${case_id}`;
	const before = fetch_calls.length;
	const events_before = logs.events.length;
	const code = call(ctx, entry, case_id, 0);
	assert(code === 0, `${label} builder accepted`);
	assert(fetch_calls.length === before + 1, `${label} one request`);
	assert(call(ctx, "sim_test_pending") === 1, `${label} one pending slot`);
	const request = fetch_calls[before];
	assert(request.url === "http://simulation.test/rpc", `${label} default endpoint`);
	assert(request.method === "eth_call", `${label} method`);
	assert_wire_params(case_id, request.params, label);
	const expected_body = `{"jsonrpc":"2.0","id":${request.id},"method":"eth_call","params":${JSON.stringify(EXPECTED_CASES[case_id])}}`;
	assert(request.body === expected_body, `${label} exact raw wire body`);
	const fetch_wire = request.body.slice(request.body.indexOf('"params":') + 9, -1);
	if (mutate_after_begin) {
		call(ctx, "sim_test_mutate_scratch");
		assert(request.body === expected_body, `${label} request independent of borrowed params`);
	}
	request.resolve(response_ok(request.id, "0x1234"));
	await settle();
	assert(logs.events.length === events_before + 1, `${label} one callback`);
	const event = logs.events[logs.events.length - 1];
	assert(event.channel === 0 && event.id === request.id, `${label} callback identity`);
	assert(!event.err_present && JSON.parse(event.result) === "0x1234", `${label} result propagation`);
	assert(call(ctx, "sim_test_pending") === 0, `${label} pending cleared`);
	return fetch_wire;
}

async function run_provider_case(ctx, case_id, fetch_wire, entry = "sim_test_run", mutate_after_begin = false) {
	const { logs, provider_calls } = ctx;
	const label = entry === "sim_test_run" ? `provider case ${case_id}` : `typed provider case ${case_id}`;
	const before = provider_calls.length;
	const events_before = logs.events.length;
	const code = call(ctx, entry, case_id, 1);
	assert(code === 0, `${label} builder accepted`);
	assert(provider_calls.length === before + 1, `${label} one request`);
	assert(call(ctx, "sim_test_pending") === 1, `${label} one pending slot`);
	const request = provider_calls[before];
	assert(request.method === "eth_call", `${label} method`);
	assert_wire_params(case_id, request.params, label);
	assert(JSON.stringify(request.params) === fetch_wire, `${label} matches fetch wire params`);
	if (mutate_after_begin) {
		call(ctx, "sim_test_mutate_scratch");
		assert(JSON.stringify(request.params) === fetch_wire, `${label} request independent of borrowed params`);
	}
	request.resolve("0x5678");
	await settle();
	assert(logs.events.length === events_before + 1, `${label} one callback`);
	const event = logs.events[logs.events.length - 1];
	assert(event.channel === 1 && !event.err_present, `${label} success callback`);
	assert(JSON.parse(event.result) === "0x5678", `${label} result propagation`);
	assert(call(ctx, "sim_test_pending") === 0, `${label} pending cleared`);
}

async function assert_wire_cases(ctx, entry = "sim_test_run") {
	for (const case_id of Object.keys(EXPECTED_CASES).map(Number)) {
		const mutate = entry === "sim_test_run_simulation" && case_id === 0;
		const fetch_wire = await run_fetch_case(ctx, case_id, entry, mutate);
		await run_provider_case(ctx, case_id, fetch_wire, entry, mutate);
	}
}

async function assert_typed_validation_errors(ctx) {
	const { logs, fetch_calls, provider_calls } = ctx;
	for (const entry of TYPED_VALIDATION_ERRORS) {
		for (const use_provider of [0, 1]) {
			const source = use_provider ? "provider" : "fetch";
			const fetch_before = fetch_calls.length;
			const provider_before = provider_calls.length;
			const events_before = logs.events.length;
			const code = call(ctx, "sim_test_run_simulation", entry.case_id, use_provider);
			assert(code === entry.error, `typed ${entry.label}/${source} code=${code}`);
			assert(fetch_calls.length === fetch_before, `typed ${entry.label} no fetch dispatch`);
			assert(provider_calls.length === provider_before, `typed ${entry.label} no provider dispatch`);
			assert(logs.events.length === events_before, `typed ${entry.label} no event`);
			assert(call(ctx, "sim_test_pending") === 0, `typed ${entry.label} no pending slot`);
		}
	}
	await settle();
	assert(logs.failures.length === 0, `typed validation failures: ${logs.failures.join("; ")}`);
}

async function assert_typed_oom(ctx) {
	const { logs, fetch_calls, provider_calls } = ctx;
	for (const use_provider of [0, 1]) {
		const source = use_provider ? "provider" : "fetch";
		let failures = 0;
		let completed = false;
		for (let fail_at = 0; fail_at < 8; fail_at += 1) {
			const fetch_before = fetch_calls.length;
			const provider_before = provider_calls.length;
			const events_before = logs.events.length;
			const code = call(ctx, "sim_test_oom_begin", use_provider, fail_at);
			if (code === 0) {
				failures += 1;
				assert(fetch_calls.length === fetch_before, `${source} OOM ${fail_at} no fetch dispatch`);
				assert(provider_calls.length === provider_before, `${source} OOM ${fail_at} no provider dispatch`);
				assert(logs.events.length === events_before, `${source} OOM ${fail_at} no event`);
				assert(call(ctx, "sim_test_pending") === 0, `${source} OOM ${fail_at} no pending slot`);
				continue;
			}
			assert(code === 1, `${source} OOM ${fail_at} unexpected code ${code}`);
			assert(failures > 0, `${source} success after OOM failures`);
			const calls = use_provider ? provider_calls : fetch_calls;
			const before = use_provider ? provider_before : fetch_before;
			assert(calls.length === before + 1, `${source} post-OOM dispatch`);
			assert(call(ctx, "sim_test_pending") === 1, `${source} post-OOM pending slot`);
			const request = calls[calls.length - 1];
			assert(request.method === "eth_call", `${source} post-OOM method`);
			if (use_provider) {
				request.resolve("0x01");
			} else {
				request.resolve(response_ok(request.id, "0x01"));
			}
			await settle();
			assert(logs.events.length === events_before + 1, `${source} post-OOM event`);
			const event = logs.events[logs.events.length - 1];
			assert(!event.err_present && JSON.parse(event.result) === "0x01", `${source} post-OOM result`);
			assert(call(ctx, "sim_test_pending") === 0, `${source} post-OOM pending cleared`);
			completed = true;
			break;
		}
		assert(completed, `${source} OOM loop reached success`);
		assert(failures === 3, `${source} OOM allocation points=${failures}`);
	}
}

async function assert_error_propagation(ctx, entry = "sim_test_run") {
	const { logs, fetch_calls, provider_calls } = ctx;
	const label = entry === "sim_test_run" ? "" : "typed ";
	const fetch_before = fetch_calls.length;
	const events_before = logs.events.length;
	assert(call(ctx, entry, 5, 0) === 0, `${label}fetch revert build`);
	const fetch_request = fetch_calls[fetch_before];
	const revert_error = {
		code: 3,
		message: "execution reverted",
		data: "0x4e487b71",
	};
	fetch_request.resolve(response_error(fetch_request.id, revert_error));
	await settle();
	assert(logs.events.length === events_before + 1, `${label}fetch revert callback`);
	const fetch_event = logs.events[logs.events.length - 1];

	const provider_before = provider_calls.length;
	const provider_events_before = logs.events.length;
	assert(call(ctx, entry, 5, 1) === 0, `${label}provider revert build`);
	const provider_request = provider_calls[provider_before];
	provider_request.reject(revert_error);
	await settle();
	assert(logs.events.length === provider_events_before + 1, `${label}provider revert callback`);
	const provider_event = logs.events[logs.events.length - 1];
	for (const [source, event] of [["fetch", fetch_event], ["provider", provider_event]]) {
		assert(event.err_present && event.err_kind === 1 && event.err_code === 3, `${label}${source} revert code/kind`);
		assert(event.message === "execution reverted", `${label}${source} revert message`);
		assert(event.data === "0x4e487b71", `${label}${source} revert data`);
		assert(event.result === "", `${label}${source} revert has no result`);
	}
	assert(fetch_event.channel === 0 && provider_event.channel === 1, `${label}revert channel identity`);
	assert(call(ctx, "sim_test_pending") === 0, `${label}revert pending cleared`);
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
	await assert_typed_validation_errors(ctx);
	await assert_wire_cases(ctx, "sim_test_run_simulation");
	await assert_error_propagation(ctx, "sim_test_run_simulation");
	await assert_typed_oom(ctx);
	assert(ctx.logs.failures.length === 0, `internal failures: ${ctx.logs.failures.join("; ")}`);
	call(ctx, "sim_test_destroy");
	console.log(
		`simulation_test: passed ${passed} assertions ` +
		`(valid=${Object.keys(EXPECTED_CASES).length}, validation=${VALIDATION_ERRORS.length + TYPED_VALIDATION_ERRORS.length}, fetch=${ctx.fetch_calls.length}, provider=${ctx.provider_calls.length})`,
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
