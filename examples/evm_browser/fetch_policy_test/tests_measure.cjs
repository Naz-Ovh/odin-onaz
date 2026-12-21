// Size, allocation-parity and direct-vs-policy latency measurements.
"use strict";

const { STATUS, REASON, ERR, U, N, assert, settle } = require("./support.cjs");

const settle_micro = async () => {
	for (let i = 0; i < 8; i += 1) {
		await Promise.resolve();
	}
};

async function measure_scenario(api, kind) {
	const { logs, harness, call, set_clock, submit, init, init_direct, reset_case, cleanup } = api;
	cleanup();
	api.reset_logs();
	assert(call("fp_test_measure_begin") === 1, "measure begin");
	if (kind.startsWith("direct")) {
		init_direct(1, 4);
		set_clock(0);
		const method = kind === "direct_failure" ? 2 : 0;
		const params = kind === "direct_failure" ? 2 : 0;
		const direct_id = N(call("fp_test_direct_begin", 0, method, params));
		assert(direct_id === 1, "direct begin");
		if (kind === "direct_success") {
			harness.calls[0].resolve_result("0x1");
			await settle();
			assert(logs.originals.length === 1, "direct success callback");
		} else {
			harness.calls[0].reject_network();
			await settle();
			assert(logs.originals.length === 1 && logs.originals[0].err_code === ERR.HTTP_FAILED, "direct failure callback");
		}
		call("fp_test_destroy_adapters");
	} else {
		init({ deadline_cb: false });
		set_clock(0);
		const method = kind === "policy_failure" ? 2 : 0;
		const params = kind === "policy_failure" ? 2 : 0;
		const policy_id = submit({ method, params, attempt: 0, op: 0, retries: 0, now: 0 });
		assert(policy_id.id === 1, "policy measure submit");
		if (kind === "policy_success") {
			harness.calls[0].resolve_result("0x1");
			await settle();
			assert(logs.events.length === 1 && logs.events[0].reason === REASON.COMPLETED, "policy success callback");
		} else {
			harness.calls[0].reject_network();
			await settle();
			assert(logs.events.length === 1 && logs.events[0].reason === REASON.FAILED, "policy failure callback");
		}
		call("fp_test_destroy_policy");
		call("fp_test_destroy_adapters");
	}
	assert(call("fp_test_measure_end") === 1, "measure end");
	assert(logs.measures.length === 1, "measure report count");
	const measured = logs.measures[0];
	assert(measured.current === 0 && measured.bad_frees === 0 && measured.live === 0, "measure scenario clean");
	return measured;
}

async function test_allocation_parity(api) {
	const direct_success = await measure_scenario(api, "direct_success");
	const policy_success = await measure_scenario(api, "policy_success");
	assert(
		direct_success.allocs === policy_success.allocs &&
		direct_success.bytes === policy_success.bytes &&
		direct_success.peak === policy_success.peak,
		`success allocation parity direct=${JSON.stringify(direct_success)} policy=${JSON.stringify(policy_success)}`,
	);
	const direct_failure = await measure_scenario(api, "direct_failure");
	const policy_failure = await measure_scenario(api, "policy_failure");
	assert(
		direct_failure.allocs === policy_failure.allocs &&
		direct_failure.bytes === policy_failure.bytes &&
		direct_failure.peak === policy_failure.peak,
		`failure allocation parity direct=${JSON.stringify(direct_failure)} policy=${JSON.stringify(policy_failure)}`,
	);
	api.cleanup();
	return { direct_success, policy_success, direct_failure, policy_failure };
}

async function run_direct_latency(api, count, warmup) {
	const { logs, harness, call, set_clock, set_sink_mode, init_direct, reset_case } = api;
	reset_case();
	init_direct(1, 4);
	set_sink_mode(true);
	set_clock(0);
	const total = warmup + count;
	for (let i = 0; i < total; i += 1) {
		const id = N(call("fp_test_direct_begin", 0, 0, 0));
		harness.calls[harness.calls.length - 1].resolve_result("0x1");
		await settle_micro();
		if (id <= 0) {
			throw new Error("direct latency begin failed");
		}
	}
	assert(logs.sink_count === total, "direct latency matched sink count");
	logs.sink_count = 0;
	const start = process.hrtime.bigint();
	for (let i = 0; i < count; i += 1) {
		const id = N(call("fp_test_direct_begin", 0, 0, 0));
		harness.calls[harness.calls.length - 1].resolve_result("0x1");
		await settle_micro();
		if (id <= 0) {
			throw new Error("direct latency begin failed");
		}
	}
	const ns = Number(process.hrtime.bigint() - start);
	assert(logs.sink_count === count, "direct latency timed sink count");
	set_sink_mode(false);
	call("fp_test_destroy_adapters");
	return ns / count;
}

async function run_policy_latency(api, count, warmup) {
	const { logs, harness, call, set_clock, set_sink_mode, init, reset_case } = api;
	reset_case();
	init({ slots: 1, bindings: 1, capacity: 4, deadline_cb: false });
	set_sink_mode(true);
	set_clock(0);
	const total = warmup + count;
	for (let i = 0; i < total; i += 1) {
		const id = N(call("fp_test_submit", 0, 0, 0n, 0n, 0n, 0, 0n));
		harness.calls[harness.calls.length - 1].resolve_result("0x1");
		await settle_micro();
		if (id <= 0) {
			throw new Error("policy latency submit failed");
		}
	}
	assert(logs.sink_count === total, "policy latency matched sink count");
	logs.sink_count = 0;
	const start = process.hrtime.bigint();
	for (let i = 0; i < count; i += 1) {
		const id = N(call("fp_test_submit", 0, 0, 0n, 0n, 0n, 0, 0n));
		harness.calls[harness.calls.length - 1].resolve_result("0x1");
		await settle_micro();
		if (id <= 0) {
			throw new Error("policy latency submit failed");
		}
	}
	const ns = Number(process.hrtime.bigint() - start);
	assert(logs.sink_count === count, "policy latency timed sink count");
	set_sink_mode(false);
	api.cleanup();
	return ns / count;
}

function median(values) {
	const ordered = values.slice().sort((a, b) => a - b);
	return ordered[Math.floor(ordered.length / 2)];
}

async function test_latency(api) {
	// Release build (-o:speed), 1024 measured ops per run, 64 warmup ops per run.
	const count = 1024;
	const warmup = 64;
	const rounds = 5;
	const direct_runs = [];
	const policy_runs = [];
	const paired_overheads = [];
	for (let block = 0; block < rounds; block += 1) {
		const direct_block = [];
		const policy_block = [];
		for (const mode of ["A", "B", "B", "A"]) {
			if (mode === "A") {
				const ns_per_op = await run_direct_latency(api, count, warmup);
				direct_runs.push(ns_per_op);
				direct_block.push(ns_per_op);
			} else {
				const ns_per_op = await run_policy_latency(api, count, warmup);
				policy_runs.push(ns_per_op);
				policy_block.push(ns_per_op);
			}
		}
		const direct_avg = (direct_block[0] + direct_block[1]) / 2;
		const policy_avg = (policy_block[0] + policy_block[1]) / 2;
		paired_overheads.push(policy_avg - direct_avg);
	}
	const direct_median = median(direct_runs);
	const policy_median = median(policy_runs);
	return {
		count,
		warmup,
		rounds,
		ops_measured_each: count * rounds * 2,
		direct_runs,
		policy_runs,
		paired_overheads,
		direct_ns_per_op: direct_median,
		policy_ns_per_op: policy_median,
		overhead_ns_per_op: median(paired_overheads),
	};
}

function test_report_sizes(api) {
	api.reset_case();
	api.call("fp_test_report_sizes");
	assert(api.logs.sizes != null, "size report emitted");
	const sizes = { ...api.logs.sizes };
	assert(sizes.policy > 0 && sizes.binding > 0, "policy/binding sizes measured");
	api.cleanup();
	return sizes;
}

async function run_measure_tests(api) {
	const sizes = test_report_sizes(api);
	const parity = await test_allocation_parity(api);
	const latency = await test_latency(api);
	return { sizes, parity, latency };
}

module.exports = { run_measure_tests };
