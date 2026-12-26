// Shared opt-in test support: strict WASM build, fake fetch harness, Odin
// runtime setup, deterministic clock/host imports and small assertions.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");
const host = require(HOST_JS_PATH);

const VET = [
	"-vet",
	"-vet-style",
	"-vet-semicolon",
	"-vet-tabs",
	"-vet-using-param",
	"-vet-nil-deref",
	"-vet-uninitialized",
	"-vet-atomic-access",
	"-disallow-do",
	"-warnings-as-errors",
];

const STATUS = Object.freeze({
	NONE: 0,
	OK: 1,
	DISABLED: 2,
	INVALID: 3,
	FULL: 4,
	OVERFLOW: 5,
	STALE: 6,
	NOT_FOUND: 7,
	ENDPOINT_UNAVAILABLE: 8,
});

const REASON = Object.freeze({
	NONE: 0,
	COMPLETED: 1,
	CANCELLED: 2,
	ATTEMPT_TIMEOUT: 3,
	OPERATION_TIMEOUT: 4,
	TRANSIENT_FAILURE: 5,
	FAILED: 6,
	RETRIES_EXHAUSTED: 7,
	ENDPOINT_UNAVAILABLE: 8,
});

const ACTION = Object.freeze({
	NONE: 0,
	START_ATTEMPT: 1,
	RETRY_SCHEDULED: 2,
	TERMINAL: 3,
});

const ERR = Object.freeze({
	NONE: 0,
	HTTP_FAILED: 1,
	WS_FAILED: 2,
	HTTP_STATUS: 3,
	RESPONSE_TOO_LARGE: 4,
	CUSTOM_FAILED: 5,
	NOT_CONFIGURED: 6,
	QUEUE_FULL: 7,
	NOT_FOUND: 8,
	INVALID_JSON: 20,
	WRONG_TYPE: 21,
	OVERFLOW: 22,
});

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

function write_test_overlay(file_path) {
	const replace = {};
	function walk(dir) {
		for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
			if (entry.name === ".git" || entry.name === "node_modules") {
				continue;
			}
			const full = path.join(dir, entry.name);
			if (entry.isDirectory()) {
				walk(full);
			} else if (entry.name.endsWith("_test.odin")) {
				replace[path.resolve(full)] = "";
			}
		}
	}
	walk(path.join(REPO_ROOT, "lib"));
	fs.writeFileSync(file_path, JSON.stringify({ Replace: replace }));
}

function build_opt_in_wasm(wasm_path) {
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-fetch-policy-test-"));
	const overlay_path = path.join(temp_dir, "overlay.json");
	try {
		write_test_overlay(overlay_path);
		const args = [
			"build",
			TEST_DIR,
			`-collection:onaz=${path.join(REPO_ROOT, "lib")}`,
			"-target:js_wasm32",
			"-o:speed",
			`-overlay:${overlay_path}`,
			...VET,
			`-out:${wasm_path}`,
		];
		const result = spawnSync("odin", args, { stdio: "inherit" });
		if (result.status !== 0) {
			throw new Error(`odin build failed with exit ${result.status}`);
		}
	} finally {
		try {
			fs.unlinkSync(overlay_path);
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

const encoder = new TextEncoder();
const decoder = new TextDecoder();
const U = (value) => BigInt(value);
const N = (value) => Number(value);

function json_response(id, result) {
	const text = JSON.stringify({ jsonrpc: "2.0", id: N(id), result });
	const bytes = encoder.encode(text);
	return {
		ok: true,
		status: 200,
		body: null,
		async arrayBuffer() {
			return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
		},
	};
}

function http_status_response() {
	return {
		ok: false,
		status: 500,
		body: null,
		async arrayBuffer() {
			return new ArrayBuffer(0);
		},
	};
}

function create_fetch_harness() {
	const state = { calls: [], hook: null };
	state.fetch = (url, init) => {
		const text = decoder.decode(init.body);
		const request = JSON.parse(text);
		const call_record = {
			index: state.calls.length,
			url,
			body: text,
			id: request.id,
			method: request.method,
			params: request.params,
			signal: init.signal,
			aborted: false,
			resolved: false,
			signal_abort_count: 0,
			resolve_result(result) {
				if (call_record.resolved) {
					return;
				}
				call_record.resolved = true;
				call_record._resolve(json_response(call_record.id, result));
			},
			resolve_http_status() {
				if (call_record.resolved) {
					return;
				}
				call_record.resolved = true;
				call_record._resolve(http_status_response());
			},
			reject_network() {
				if (call_record.resolved) {
					return;
				}
				call_record.resolved = true;
				call_record._reject(new Error("fake fetch network failure"));
			},
		};
		if (init.signal) {
			init.signal.addEventListener("abort", () => {
				call_record.aborted = true;
				call_record.signal_abort_count += 1;
			}, { once: true });
		}
		state.calls.push(call_record);
		if (state.hook) {
			state.hook(call_record);
		}
		return new Promise((resolve, reject) => {
			call_record._resolve = resolve;
			call_record._reject = reject;
		});
	};
	state.reset = () => {
		state.calls = [];
		state.hook = null;
	};
	return state;
}

function read_bytes(wmi, ptr, len) {
	if (!len || !ptr) {
		return new Uint8Array(0);
	}
	return new Uint8Array(wmi.memory.buffer, ptr >>> 0, len);
}

let passed = 0;
function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
	passed += 1;
}

function install_runtime() {
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(odin_root(), "core", "sys", "wasm", "js", "odin.js"));
}

function create_logs() {
	return {
		events: [],
		originals: [],
		deadlines: [],
		measures: [],
		sizes: null,
		failures: [],
		timer: null,
		deadline_arms: 0,
		deadline_clears: 0,
		redundant_clears: 0,
		sink_count: 0,
	};
}

function create_policy_imports(wmi, logs) {
	return {
		report_event(logical_id, group_id, attempt, retry_index, endpoint_index, transport_id, reason, result_ptr, result_len, err_code) {
			logs.events.push({
				logical_id: N(logical_id),
				group_id: N(group_id),
				attempt: N(attempt),
				retry_index: Number(retry_index),
				endpoint_index: Number(endpoint_index),
				transport_id: N(transport_id),
				reason: Number(reason),
				result: decoder.decode(read_bytes(wmi, result_ptr, Number(result_len))),
				err_code: Number(err_code),
			});
		},
		report_original(index, id, err_code) {
			logs.originals.push({ index: Number(index), id: N(id), err_code: Number(err_code) });
		},
		report_deadline(deadline, has_deadline) {
			const has = Number(has_deadline) !== 0;
			const value = N(deadline);
			logs.deadlines.push({ deadline: value, has_deadline: has });
			if (has) {
				logs.timer = value;
				logs.deadline_arms += 1;
			} else {
				if (logs.timer === null) {
					logs.redundant_clears += 1;
				}
				logs.timer = null;
				logs.deadline_clears += 1;
			}
		},
		report_measure(allocs, bytes, peak, current, bad_frees, live) {
			logs.measures.push({
				allocs: Number(allocs),
				bytes: Number(bytes),
				peak: Number(peak),
				current: Number(current),
				bad_frees: Number(bad_frees),
				live: Number(live),
			});
		},
		report_sizes(policy, endpoint, binding, options, event, request) {
			logs.sizes = {
				policy: Number(policy),
				endpoint: Number(endpoint),
				binding: Number(binding),
				options: Number(options),
				event: Number(event),
				request: Number(request),
			};
		},
		report_fail(ptr, len) {
			logs.failures.push(decoder.decode(read_bytes(wmi, ptr, Number(len))));
		},
		report_sink(tag) {
			if (Number(tag) === 0) {
				logs.sink_count += 1;
			}
		},
	};
}

function instantiate(wasm_bytes, harness) {
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const host_imports = host.create_imports(wmi, { fetch: harness.fetch });
	const logs = create_logs();
	const imports = {
		...base_imports,
		...host_imports,
		fetch_policy_test: create_policy_imports(wmi, logs),
	};
	const instance = new WebAssembly.Instance(new WebAssembly.Module(wasm_bytes), imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	exports._start();
	return { wmi, exports, logs };
}

const settle = () => new Promise((resolve) => setImmediate(resolve));

module.exports = {
	STATUS,
	REASON,
	ACTION,
	ERR,
	U,
	N,
	build_opt_in_wasm,
	create_fetch_harness,
	install_runtime,
	instantiate,
	assert,
	settle,
	get passed() {
		return passed;
	},
};
