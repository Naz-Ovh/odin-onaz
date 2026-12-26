// Strict opt-in js_wasm32 build helpers and harness for the browser
// EVM_WS_SUBSCRIPTIONS runtime suite over a loopback WebSocket fixture.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");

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

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

function install_runtime() {
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(odin_root(), "core", "sys", "wasm", "js", "odin.js"));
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
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-ws-subscription-test-"));
	const overlay_path = path.join(temp_dir, "overlay.json");
	try {
		write_test_overlay(overlay_path);
		const args = [
			"build",
			TEST_DIR,
			`-collection:onaz=${path.join(REPO_ROOT, "lib")}`,
			"-define:EVM_WS_SUBSCRIPTIONS=true",
			"-target:js_wasm32",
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

function create_signal() {
	const waiters = new Set();
	return {
		wait_for(predicate, timeout_ms, label) {
			if (predicate()) {
				return Promise.resolve();
			}
			return new Promise((resolve, reject) => {
				let timer = null;
				const check = () => {
					if (!predicate()) {
						return;
					}
					if (timer !== null) {
						clearTimeout(timer);
					}
					waiters.delete(check);
					resolve();
				};
				timer = setTimeout(() => {
					waiters.delete(check);
					reject(new Error(`timed out waiting for ${label}`));
				}, timeout_ms || 2000);
				waiters.add(check);
				check();
			});
		},
		notify() {
			for (const check of [...waiters]) {
				check();
			}
		},
	};
}

const decoder = new TextDecoder();

function read_bytes(wmi, ptr, len) {
	if (len <= 0 || ptr === 0) {
		return Buffer.alloc(0);
	}
	return Buffer.from(new Uint8Array(wmi.memory.buffer, ptr >>> 0, len));
}

function instantiate(wasm_bytes, ws_url) {
	const encoder = new TextEncoder();
	const signal = create_signal();
	const reports = {
		events: [],
		notifications: [],
		failures: [],
	};
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const host = require(HOST_JS_PATH);
	const bridge_imports = host.create_imports(wmi, {});
	const test_imports = {
		ws_sub_config_url(kind, ptr, cap) {
			if (Number(kind) !== 0) {
				return 0;
			}
			const bytes = encoder.encode(ws_url);
			if (bytes.length > Number(cap)) {
				return -1;
			}
			new Uint8Array(wmi.memory.buffer, Number(ptr) >>> 0, bytes.length).set(bytes);
			return bytes.length;
		},
		ws_sub_report_event(id, result_ptr, result_len, err_present, err_code) {
			reports.events.push({
				id: Number(id),
				result: decoder.decode(read_bytes(wmi, Number(result_ptr) >>> 0, Number(result_len))),
				err_present: Number(err_present) !== 0,
				err_code: Number(err_code),
			});
			signal.notify();
		},
		ws_sub_report_notification(
			seq,
			sub_ptr,
			sub_len,
			result_ptr,
			result_len,
			err_present,
			err_code,
		) {
			reports.notifications.push({
				seq: Number(seq),
				subscription_id: decoder.decode(read_bytes(wmi, Number(sub_ptr) >>> 0, Number(sub_len))),
				result: decoder.decode(read_bytes(wmi, Number(result_ptr) >>> 0, Number(result_len))),
				err_present: Number(err_present) !== 0,
				err_code: Number(err_code),
			});
			signal.notify();
		},
		ws_sub_report_fail(ptr, len) {
			reports.failures.push(decoder.decode(read_bytes(wmi, Number(ptr) >>> 0, Number(len))));
			signal.notify();
		},
	};
	const imports = {
		...base_imports,
		...bridge_imports,
		evm_ws_subscription_test: test_imports,
	};
	const instance = new WebAssembly.Instance(new WebAssembly.Module(wasm_bytes), imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	exports._start();
	return {
		wmi,
		exports,
		reports,
		signal,
		call(name, ...args) {
			return exports[name](...args, exports.default_context_ptr());
		},
	};
}

module.exports = {
	TEST_DIR,
	HOST_JS_PATH,
	VET,
	odin_root,
	install_runtime,
	build_opt_in_wasm,
	instantiate,
};
