// Dedicated opt-in js_wasm32 regression suite for browser Fetch_Policy.
// Builds its own module with a generated test-file overlay and drives it with
// host.js plus a fake monotonic clock and deterministic fake fetch promises.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const support = require("./support.cjs");
const { create_api } = require("./context.cjs");
const { run_basic_tests } = require("./tests_basic.cjs");
const { run_lifecycle_tests } = require("./tests_lifecycle.cjs");
const { run_measure_tests } = require("./tests_measure.cjs");

async function run_wasm(wasm_bytes) {
	support.install_runtime();
	const harness = support.create_fetch_harness();
	const ctx = support.instantiate(wasm_bytes, harness);
	const api = create_api(ctx, harness);
	await run_basic_tests(api);
	await run_lifecycle_tests(api);
	const measured = await run_measure_tests(api);
	const sizes = measured.sizes;
	const parity = measured.parity;
	const latency = measured.latency;
	console.log(
		`fetch_policy_test: passed ${support.passed} assertions ` +
		`sizes policy=${sizes.policy} endpoint=${sizes.endpoint} binding=${sizes.binding} ` +
		`options=${sizes.options} event=${sizes.event} request=${sizes.request}`,
	);
	console.log(
		`fetch_policy_test: alloc parity success(allocs=${parity.policy_success.allocs} bytes=${parity.policy_success.bytes} peak=${parity.policy_success.peak}) ` +
		`failure(allocs=${parity.policy_failure.allocs} bytes=${parity.policy_failure.bytes} peak=${parity.policy_failure.peak})`,
	);
	console.log(
		`fetch_policy_test: latency batch=${latency.count} ops_per_arm=${latency.ops_measured_each} ` +
		`warmup=${latency.warmup} abba_rounds=${latency.rounds} ` +
		`direct_ns_per_op=${latency.direct_ns_per_op.toFixed(1)} ` +
		`policy_ns_per_op=${latency.policy_ns_per_op.toFixed(1)} ` +
		`paired_overhead_ns_per_op=${latency.overhead_ns_per_op.toFixed(1)} ` +
		`paired_samples=${latency.paired_overheads.map((v) => v.toFixed(1)).join(",")}`,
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
		const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-fetch-policy-run-"));
		const built = path.join(temp_dir, "fetch_policy_test.wasm");
		try {
			support.build_opt_in_wasm(built);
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
	} else {
		await run_wasm(fs.readFileSync(wasm_path));
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
