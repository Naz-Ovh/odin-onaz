// Local Fetch HTTP fixture, provider fixture, strict js_wasm32 builder, and
// independent ABI aggregate3 wire helpers for the opt-in multicall3 suite.
"use strict";

const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");

const CONTRACT = "0x" + "99".repeat(20);
const BLOCK = "0x2a";
const DATA_ONE = "0xdeadbeef";
const DATA_TWO = "0x70a08231" + "33".repeat(32);
const CALLS_MAIN = [
	{ target: "0x" + "11".repeat(20), allowFailure: true, data: DATA_ONE },
	{ target: "0x" + "22".repeat(20), allowFailure: true, data: DATA_TWO },
	{ target: "0x" + "33".repeat(20), allowFailure: false, data: "0x" },
];
const CALLS_DENY = [
	{ target: "0x" + "44".repeat(20), allowFailure: false, data: DATA_ONE },
];
const CALLS_TWO = [
	{ target: "0x" + "55".repeat(20), allowFailure: true, data: DATA_ONE },
	{ target: "0x" + "66".repeat(20), allowFailure: false, data: "0x" },
];
const FAILURE_HEX = "08c379a0deadbeef";
const FAILURE_DATA = "0x" + FAILURE_HEX;
const SUCCESS_WORD = "0x" + "00".repeat(30) + "1234";
const RESULTS_MAIN = [
	{ success: false, data: FAILURE_DATA },
	{ success: true, data: SUCCESS_WORD },
	{ success: true, data: "0x" },
];
const RESULTS_DENY = [{ success: false, data: FAILURE_DATA }];
const RESULTS_COUNT = [{ success: true, data: "0x" }];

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

function build_opt_in_wasm(wasm_path) {
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-multicall3-test-"));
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

function word(value) {
	const out = Buffer.alloc(32);
	let v = BigInt(value);
	for (let i = 31; i >= 0 && v > 0n; i -= 1) {
		out[i] = Number(v & 0xffn);
		v >>= 8n;
	}
	if (v > 0n) {
		throw new Error("word overflow");
	}
	return out;
}

function bytes_from_hex(hex) {
	if (hex === "0x") {
		return Buffer.alloc(0);
	}
	if (!hex.startsWith("0x") || hex.length % 2 !== 0) {
		throw new Error("invalid fixture hex");
	}
	return Buffer.from(hex.slice(2), "hex");
}

function padded_bytes(data) {
	const pad = (32 - (data.length % 32)) % 32;
	return Buffer.concat([data, Buffer.alloc(pad)]);
}

function encode_aggregate3_calls(calls) {
	const tuples = calls.map((call) => {
		const target = bytes_from_hex(call.target);
		if (target.length !== 20) {
			throw new Error("invalid target");
		}
		const data = bytes_from_hex(call.data);
		return Buffer.concat([
			Buffer.alloc(12),
			target,
			word(call.allowFailure ? 1n : 0n),
			word(96n),
			word(BigInt(data.length)),
			padded_bytes(data),
		]);
	});
	let offset = calls.length * 32;
	const offsets = [];
	for (const tuple of tuples) {
		offsets.push(offset);
		offset += tuple.length;
	}
	const out = [
		Buffer.from([0x82, 0xad, 0x56, 0xcb]),
		word(32n),
		word(BigInt(calls.length)),
		...offsets.map((value) => word(BigInt(value))),
		...tuples,
	];
	return "0x" + Buffer.concat(out).toString("hex");
}

function encode_aggregate3_results(results) {
	const tuples = results.map((result) => {
		const data = bytes_from_hex(result.data);
		return Buffer.concat([
			word(result.success ? 1n : 0n),
			word(64n),
			word(BigInt(data.length)),
			padded_bytes(data),
		]);
	});
	let offset = results.length * 32;
	const offsets = [];
	for (const tuple of tuples) {
		offsets.push(offset);
		offset += tuple.length;
	}
	const out = [
		word(32n),
		word(BigInt(results.length)),
		...offsets.map((value) => word(BigInt(value))),
		...tuples,
	];
	return "0x" + Buffer.concat(out).toString("hex");
}

const WIRE_MAIN = encode_aggregate3_calls(CALLS_MAIN);
const WIRE_DENY = encode_aggregate3_calls(CALLS_DENY);
const WIRE_TWO = encode_aggregate3_calls(CALLS_TWO);
const RESULT_WIRE_MAIN = encode_aggregate3_results(RESULTS_MAIN);
const RESULT_WIRE_DENY = encode_aggregate3_results(RESULTS_DENY);
const RESULT_WIRE_COUNT = encode_aggregate3_results(RESULTS_COUNT);

function is_broadcast(method) {
	return /^eth_send/.test(method) || /^eth_sign/.test(method) || /^personal_sign$/.test(method);
}

function create_fixture() {
	const state = {
		fetchResult: RESULT_WIRE_MAIN,
		providerResult: RESULT_WIRE_MAIN,
		fetchRequests: [],
		providerRequests: [],
		allMethods: [],
		broadcasts: [],
	};
	const server = http.createServer((req, res) => {
		if (req.method !== "POST" || req.url !== "/rpc") {
			res.writeHead(404);
			res.end();
			return;
		}
		const chunks = [];
		req.on("data", (chunk) => chunks.push(chunk));
		req.on("end", () => {
			const raw = Buffer.concat(chunks).toString("utf8");
			let body;
			try {
				body = JSON.parse(raw);
			} catch (_err) {
				res.writeHead(400, { "Content-Type": "application/json" });
				res.end(JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "parse error" } }));
				return;
			}
			state.fetchRequests.push({ raw, body });
			const method = typeof body.method === "string" ? body.method : "";
			state.allMethods.push(method);
			if (is_broadcast(method)) {
				state.broadcasts.push(method);
			}
			const response = method === "eth_call"
				? { jsonrpc: "2.0", id: body.id, result: state.fetchResult }
				: { jsonrpc: "2.0", id: body.id, error: { code: -32601, message: "unexpected method" } };
			res.writeHead(200, { "Content-Type": "application/json" });
			res.end(JSON.stringify(response));
		});
	});
	const provider = {
		request(args) {
			state.providerRequests.push({ method: args.method, params: args.params, args });
			state.allMethods.push(args.method);
			if (is_broadcast(args.method)) {
				state.broadcasts.push(args.method);
			}
			if (args.method !== "eth_call") {
				return Promise.reject({ code: -32601, message: "unexpected method" });
			}
			return Promise.resolve(state.providerResult);
		},
	};
	return {
		state,
		server,
		provider,
		start() {
			return new Promise((resolve, reject) => {
				server.once("error", reject);
				server.listen(0, "127.0.0.1", () => {
					const address = server.address();
					resolve(`http://127.0.0.1:${address.port}/rpc`);
				});
			});
		},
		close() {
			return new Promise((resolve) => server.close(() => resolve()));
		},
	};
}

function load_host() {
	return require(HOST_JS_PATH);
}

function instantiate(wasm_bytes, fixture, url) {
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const host = load_host();
	const bridge_imports = host.create_imports(wmi, { provider: fixture.provider });
	const encoder = new TextEncoder();
	let pending_done = null;
	const done_waiter = () => new Promise((resolve, reject) => {
		if (pending_done) {
			reject(new Error("overlapping case completion"));
			return;
		}
		const timeout = setTimeout(() => {
			pending_done = null;
			reject(new Error("multicall3 case timed out"));
		}, 5000);
		pending_done = (value) => {
			clearTimeout(timeout);
			pending_done = null;
			resolve(value);
		};
	});
	const imports = {
		...base_imports,
		...bridge_imports,
		evm_m3_test: {
			m3_config_url(ptr, cap) {
				const bytes = encoder.encode(url);
				if (bytes.length > Number(cap)) {
					return -1;
				}
				new Uint8Array(wmi.memory.buffer, Number(ptr) >>> 0, bytes.length).set(bytes);
				return bytes.length;
			},
			m3_case_done(case_id, status, error_code, result_count) {
				if (pending_done) {
					pending_done({
						case_id: Number(case_id),
						status: Number(status),
						error_code: Number(error_code),
						result_count: Number(result_count),
					});
				}
			},
		},
	};
	const instance = new WebAssembly.Instance(new WebAssembly.Module(wasm_bytes), imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	exports._start();
	return {
		wmi,
		exports,
		done_waiter,
		call(name, ...args) {
			return exports[name](...args, exports.default_context_ptr());
		},
	};
}

module.exports = {
	CONTRACT,
	BLOCK,
	FAILURE_HEX,
	SUCCESS_WORD,
	CALLS_MAIN,
	CALLS_DENY,
	CALLS_TWO,
	WIRE_MAIN,
	WIRE_DENY,
	WIRE_TWO,
	RESULT_WIRE_MAIN,
	RESULT_WIRE_DENY,
	RESULT_WIRE_COUNT,
	RESULTS_MAIN,
	odin_root,
	build_opt_in_wasm,
	create_fixture,
	instantiate,
};
