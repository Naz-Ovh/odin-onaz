// Test context around one instantiated fetch_policy_test WASM module.
"use strict";

const { STATUS, U, N, assert } = require("./support.cjs");

function make_call(exports) {
	return (name, ...args) => exports[name](...args, exports.default_context_ptr());
}

function make_advance_all(call) {
	return (now) => {
		let guard = 0;
		for (;;) {
			const status = call("fp_test_advance", U(now));
			if (status === STATUS.OK) {
				guard += 1;
				assert(guard < 128, "advance loop bounded");
				continue;
			}
			assert(status === STATUS.NONE, `advance status ${status}`);
			return;
		}
	};
}

function make_cleanup(call, logs) {
	return () => {
		call("fp_test_cleanup");
		assert(logs.failures.length === 0, `internal test failures: ${logs.failures.join("; ")}`);
		assert(logs.redundant_clears === 0, "cleanup saw no redundant timer clears");
		assert(call("fp_test_busy_slots") === 0, "cleanup leaves no busy slots");
		assert(call("fp_test_active_bindings") === 0, "cleanup leaves no bindings");
	};
}

function make_reset_logs(logs, harness, call) {
	return () => {
		logs.events.length = 0;
		logs.originals.length = 0;
		logs.deadlines.length = 0;
		logs.measures.length = 0;
		logs.failures.length = 0;
		logs.timer = null;
		logs.deadline_arms = 0;
		logs.deadline_clears = 0;
		logs.redundant_clears = 0;
		logs.sink_count = 0;
		harness.reset();
		call("fp_test_reset_logs");
	};
}

function make_init(call) {
	return (options = {}) => {
		const count = options.endpoints ?? 1;
		const primary = options.primary ?? 0;
		const chain_id = options.chain_id ?? 1;
		const base = options.base ?? 10;
		const cap = options.cap ?? 100;
		const jitter = options.jitter ?? 0;
		const slots = options.slots ?? 2;
		const bindings = options.bindings ?? slots;
		const deadline_cb = options.deadline_cb ? 1 : 0;
		const capacity = options.capacity ?? 4;
		const status = call(
			"fp_test_init",
			count,
			primary,
			U(chain_id),
			U(base),
			U(cap),
			U(jitter),
			slots,
			bindings,
			deadline_cb,
			capacity,
		);
		assert(status === STATUS.OK, `init status ${status}`);
	};
}

function make_submit(call, set_clock) {
	return (options = {}) => {
		const method = options.method ?? 0;
		const params = options.params ?? 0;
		const group = options.group ?? 0;
		const attempt = options.attempt ?? 0;
		const op = options.op ?? 0;
		const retries = options.retries ?? 0;
		const now = options.now ?? 0;
		set_clock(options.clock ?? now);
		const id = N(call(
			"fp_test_submit",
			method,
			params,
			U(group),
			U(attempt),
			U(op),
			retries,
			U(now),
		));
		return { id, err: call("fp_test_last_error_code") };
	};
}

function create_api(ctx, harness) {
	const { exports, logs } = ctx;
	const call = make_call(exports);
	const set_clock = (now) => call("fp_test_set_clock", U(now));
	const set_controls = (destroy_on_event, destroy_on_deadline) => {
		call("fp_test_set_controls", destroy_on_event ? 1 : 0, destroy_on_deadline ? 1 : 0);
	};
	const set_clock_action = (action) => call("fp_test_set_clock_action", action);
	const set_sink_mode = (mode) => call("fp_test_set_sink_mode", mode ? 1 : 0);
	const advance_all = make_advance_all(call);
	const cleanup = make_cleanup(call, logs);
	const reset_logs = make_reset_logs(logs, harness, call);
	const reset_case = () => {
		cleanup();
		reset_logs();
		set_clock(0);
	};
	const init = make_init(call);
	const init_direct = (count = 1, capacity = 4) => {
		const status = call("fp_test_init_direct", count, capacity);
		assert(status === 0, `init direct status ${status}`);
	};
	const try_second_policy = (use_copied = false) => {
		return call("fp_test_try_second_policy", use_copied ? 1 : 0);
	};
	const init_reuse_current = () => call("fp_test_init_reuse_current");
	const submit = make_submit(call, set_clock);
	return {
		logs,
		harness,
		call,
		set_clock,
		set_controls,
		set_clock_action,
		set_sink_mode,
		advance_all,
		cleanup,
		reset_logs,
		reset_case,
		init,
		init_direct,
		try_second_policy,
		init_reuse_current,
		submit,
	};
}

module.exports = { create_api };
