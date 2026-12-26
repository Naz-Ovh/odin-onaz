// Opt-in js_wasm32 Node fixture for the ERC-4337 bundler browser client flow:
// EntryPoint discovery, estimate, send and receipt tracking over the real
// Fetch and EIP-1193 provider adapters plus the Fetch retry policy.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const F = require("./fixtures.cjs");
const { create_api } = require("./test_support.cjs");
const flows = require("./tests_flows.cjs");
const send_tests = require("./tests_send.cjs");
const tracker_tests = require("./tests_tracker.cjs");
const policy_tests = require("./tests_policy.cjs");

function setup_runtime() {
	const odin = F.odin_root();
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(odin, "core", "sys", "wasm", "js", "odin.js"));
}

async function run_wasm(wasm_bytes) {
	setup_runtime();
	const fixture = F.create_fixture();
	const url = await fixture.start();
	try {
		const ctx = F.instantiate(wasm_bytes, fixture, url);
		const api = create_api(ctx, fixture);
		const init_rc = Number(api.call("bt_init"));
		api.assert(init_rc === 0, `bt_init returned ${init_rc}`);

		await flows.test_init(api);
		await flows.test_discovery_fetch(api);
		await flows.test_discovery_provider_and_errors(api);
		await flows.test_estimate_operations(api);
		await flows.test_estimate_errors(api);
		await flows.test_out_of_order(api);
		await flows.test_cancel_direct(api);

		await send_tests.test_send_success(api);
		await send_tests.test_send_rejections(api);
		await send_tests.test_send_bad_responses(api);

		await tracker_tests.test_tracker_success_fetch(api);
		await tracker_tests.test_tracker_revert_provider(api);
		await tracker_tests.test_tracker_timeout(api);
		await tracker_tests.test_tracker_errors(api);
		await tracker_tests.test_tracker_cancel_and_stale(api);

		await policy_tests.test_policy_success_and_wrong_hash(api);
		await policy_tests.test_policy_transport_not_retried(api);
		await policy_tests.test_policy_timeout_and_cancel(api);

		api.assert(Number(api.call("bt_stray_events")) === 0, "no stray adapter events");
		for (let sel = 0; sel <= 5; sel += 1) {
			api.assert(Number(api.call("bt_pending", sel)) === 0, `adapter ${sel} left idle`);
		}
		const shutdown_rc = Number(api.call("bt_shutdown"));
		api.assert(shutdown_rc === 0, `bt_shutdown returned ${shutdown_rc}`);
		api.assert(Number(api.call("bt_leaks")) === 0, "zero tracked leaks");
		api.assert(Number(api.call("bt_bad_frees")) === 0, "zero tracked bad frees");
		console.log(`bundler_test: passed ${api.passed} assertions`);
	} finally {
		await fixture.close();
	}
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
		await run_wasm(fs.readFileSync(wasm_path));
		return;
	}
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-bundler-run-"));
	const built = path.join(temp_dir, "bundler_test.wasm");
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
