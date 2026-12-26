// Shared opt-in provider event test build helpers, dummy providers and WASM
// harness. No production code imports this file.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");
const CODEC_JS_PATH = path.join(
	REPO_ROOT,
	"lib",
	"chain",
	"evm",
	"rpc",
	"browser",
	"provider_events_codec.js",
);
const PROVIDER_EVENTS_HOST_JS_PATH = path.join(
	REPO_ROOT,
	"lib",
	"chain",
	"evm",
	"rpc",
	"browser",
	"provider_events_host.js",
);

const ADDR_A = "0x" + "11".repeat(20);
const ADDR_B = "0x" + "ab".repeat(20);
const FAILURE_INVALID = 0;
const FAILURE_TOO_LARGE = 1;
const FAILURE_REENTRANT = 2;
const FAILURE_ALLOCATION = 3;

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

function build_opt_in_wasm(wasm_path, define_events = true) {
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-provider-events-test-"));
	const overlay_path = path.join(temp_dir, "overlay.json");
	try {
		write_test_overlay(overlay_path);
		const args = [
			"build",
			TEST_DIR,
			`-collection:onaz=${path.join(REPO_ROOT, "lib")}`,
			"-target:js_wasm32",
			`-overlay:${overlay_path}`,
			...VET,
			`-out:${wasm_path}`,
		];
		if (define_events) {
			args.splice(4, 0, "-define:EVM_PROVIDER_EVENTS=true");
		}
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

function create_dummy_provider(options = {}) {
	const stats = {
		onGets: 0,
		removeGets: 0,
		onCalls: [],
		removeCalls: [],
		requests: [],
	};
	const listeners = new Map([
		["connect", []],
		["disconnect", []],
		["accountsChanged", []],
		["chainChanged", []],
		["message", []],
	]);
	const provider = {
		stats,
		request(args) {
			stats.requests.push(args);
			return Promise.resolve("0x1");
		},
		emit(name, event) {
			const list = listeners.get(name);
			if (!list) {
				return 0;
			}
			const snapshot = list.slice();
			for (const fn of snapshot) {
				fn.call(provider, event);
			}
			return snapshot.length;
		},
		listenerCount(name) {
			const list = listeners.get(name);
			return list ? list.length : 0;
		},
		activeListenerCount() {
			let total = 0;
			for (const list of listeners.values()) {
				total += list.length;
			}
			return total;
		},
	};
	Object.defineProperty(provider, "on", {
		configurable: true,
		get() {
			stats.onGets += 1;
			return function on(name, listener) {
				stats.onCalls.push(name);
				if (options.onThrowsFor === name) {
					throw new Error("hostile on attach failure");
				}
				if (typeof listener !== "function") {
					throw new Error("listener not function");
				}
				if (!listeners.has(name)) {
					listeners.set(name, []);
				}
				listeners.get(name).push(listener);
				if (options.emitDuringAttach && options.emitDuringAttach.name === name) {
					const snapshot = listeners.get(name).slice();
					for (const fn of snapshot) {
						fn(options.emitDuringAttach.event);
					}
				}
				return provider;
			};
		},
	});
	Object.defineProperty(provider, "removeListener", {
		configurable: true,
		get() {
			stats.removeGets += 1;
			return function removeListener(name, listener) {
				remove_dummy_listener(provider, listeners, stats, options, name, listener);
				return provider;
			};
		},
	});
	return provider;
}

function remove_dummy_listener(provider, listeners, stats, options, name, listener) {
	stats.removeCalls.push(name);
	if (options.removeThrows) {
		throw new Error("hostile remove failure");
	}
	if (options.removeEmitsStale) {
		const event = options.removeEmitsStale.event || { chainId: "0x1" };
		try {
			listener.call(provider, event);
		} catch (_err) {
			// The listener must contain its own errors.
		}
	}
	if (!options.removeNoop) {
		const list = listeners.get(name);
		if (list) {
			const index = list.indexOf(listener);
			if (index >= 0) {
				list.splice(index, 1);
			}
		}
	}
}

function create_hostile_events_provider() {
	const base = create_dummy_provider();
	const hostile_lists = new Map();
	let mode = "normal";
	Object.defineProperty(base, "on", {
		configurable: true,
		get() {
			base.stats.onGets += 1;
			if (mode === "throw-on-getter") {
				throw new Error("hostile on getter");
			}
			return function on(name, listener) {
				base.stats.onCalls.push(name);
				if (mode === "throw-on-attach" && name === "chainChanged") {
					throw new Error("hostile attach throw");
				}
				const list = [];
				hostile_lists.set(name, list);
				list.push(listener);
				return base;
			};
		},
	});
	Object.defineProperty(base, "removeListener", {
		configurable: true,
		get() {
			base.stats.removeGets += 1;
			if (mode === "throw-on-remove-getter") {
				throw new Error("hostile remove getter");
			}
			return function removeListener(name, listener) {
				base.stats.removeCalls.push(name);
				if (mode === "throw-on-remove") {
					throw new Error("hostile remove throw");
				}
				const list = hostile_lists.get(name) || [];
				const index = list.indexOf(listener);
				if (index >= 0) {
					list.splice(index, 1);
				}
				return base;
			};
		},
	});
	base._setMode = (next) => {
		mode = next;
	};
	base.emit = (name, event) => {
		const list = (hostile_lists.get(name) || []).slice();
		for (const fn of list) {
			fn.call(base, event);
		}
		return list.length;
	};
	base.activeListenerCount = () => {
		let total = 0;
		for (const list of hostile_lists.values()) {
			total += list.length;
		}
		return total;
	};
	return base;
}

function emit_kind(provider, kind) {
	switch (Number(kind)) {
	case 0:
		provider.emit("connect", { chainId: "0x2a" });
		break;
	case 1:
		provider.emit("disconnect", { error: { code: 4900, message: "closed" } });
		break;
	case 2:
		provider.emit("accountsChanged", { accounts: [] });
		break;
	case 3:
		provider.emit("chainChanged", { chainId: "0x1" });
		break;
	case 4:
		provider.emit("message", { type: "nested", data: null });
		break;
	default:
		break;
	}
}

function load_host_modules() {
	return {
		host: require(HOST_JS_PATH),
		codec: require(CODEC_JS_PATH),
		provider_events_host: require(PROVIDER_EVENTS_HOST_JS_PATH),
	};
}

function instantiate(wasm_bytes, provider, options = {}) {
	const modules = options.modules || load_host_modules();
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const state = {
		wmi,
		provider,
		events: [],
		notes: [],
		failures: [],
		real_exports: null,
		exports: null,
		wasm_memory_initial: 0,
	};
	const decoder = new TextDecoder();
	const read_bytes = (ptr, len) => {
		if (!len) {
			return new Uint8Array(0);
		}
		return new Uint8Array(wmi.memory.buffer, ptr >>> 0, len);
	};
	const event_imports = {
		report_event(
			kind,
			chain_present,
			chain_id,
			error_code,
			accounts_ptr,
			accounts_count,
			type_ptr,
			type_len,
			data_ptr,
			data_len,
			failure_present,
			failure_code,
		) {
			const accounts = [];
			const account_count = Number(accounts_count);
			if (account_count > 0) {
				const bytes = read_bytes(accounts_ptr, account_count * 20);
				for (let i = 0; i < account_count; i += 1) {
					let hex = "0x";
					for (let j = 0; j < 20; j += 1) {
						hex += bytes[i * 20 + j].toString(16).padStart(2, "0");
					}
					accounts.push(hex);
				}
			}
			const chain_raw = typeof chain_id === "bigint" ? chain_id : BigInt(chain_id);
			state.events.push({
				kind: Number(kind),
				chain_present: Number(chain_present) !== 0,
				chain_id: BigInt.asUintN(64, chain_raw).toString(),
				error_code: Number(error_code),
				accounts,
				message_type: decoder.decode(read_bytes(type_ptr, Number(type_len))),
				message_data: decoder.decode(read_bytes(data_ptr, Number(data_len))),
				failure: Number(failure_present) !== 0 ? Number(failure_code) : null,
			});
		},
		report_note(note) {
			state.notes.push(Number(note));
		},
		report_fail(ptr, len) {
			state.failures.push(decoder.decode(read_bytes(ptr, Number(len))));
		},
		trigger_nested_emit(kind) {
			if (provider) {
				emit_kind(provider, kind);
			}
		},
	};
	const host_options = options.host_options ||
		(provider === undefined ? {} : { provider });
	const host_imports = modules.provider_events_host.create_imports(wmi, host_options);
	const imports = {
		...base_imports,
		...host_imports,
		evm_events_test: event_imports,
	};
	const instance = new WebAssembly.Instance(new WebAssembly.Module(wasm_bytes), imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	state.real_exports = exports;
	state.exports = exports;
	state.wasm_memory_initial = exports.memory ? exports.memory.buffer.byteLength : 0;
	exports._start();
	return { wmi, state, exports };
}

module.exports = {
	ADDR_A,
	ADDR_B,
	FAILURE_INVALID,
	FAILURE_TOO_LARGE,
	FAILURE_REENTRANT,
	FAILURE_ALLOCATION,
	HOST_JS_PATH,
	CODEC_JS_PATH,
	PROVIDER_EVENTS_HOST_JS_PATH,
	VET,
	odin_root,
	build_opt_in_wasm,
	create_dummy_provider,
	create_hostile_events_provider,
	emit_kind,
	load_host_modules,
	instantiate,
};
