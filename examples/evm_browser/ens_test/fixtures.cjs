// Local Fetch HTTP fixture, strict js_wasm32 builder, and independent ABI
// resolve wire helpers for the opt-in async ENS suite.
"use strict";

const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");

const RESOLVER = "0x" + "88".repeat(20);
const RESOLVER_DEFAULT = "0xeeeeeeee14d718c2b47d9923deab1335e144eeee";
const VITALIK = "0xd8da6bf26964af9d7eed9e03e53415d37aa96045";
const OTHER = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const BLOCK = "0x2a";
const NODE_VITALIK = "ee6c4522aab0003e8d14cd40a6af439055fd2577951148c14b6cea9a53475835";
const INNER_RESOLVER = "0x394d8eb4a4fdf599384deab25f31d111d755c398";
const VITALIK_RESOLVE_RESULT = "0x0000000000000000000000000000000000000000000000000000000000000040000000000000000000000000394d8eb4a4fdf599384deab25f31d111d755c3980000000000000000000000000000000000000000000000000000000000000020000000000000000000000000d8da6bf26964af9d7eed9e03e53415d37aa96045";
const VITALIK_REVERSE_RESULT = "0x0000000000000000000000000000000000000000000000000000000000000060000000000000000000000000394d8eb4a4fdf599384deab25f31d111d755c398000000000000000000000000394d8eb4a4fdf599384deab25f31d111d755c398000000000000000000000000000000000000000000000000000000000000000b766974616c696b2e657468000000000000000000000000000000000000000000";
const VITALIK_REVERSE_CALL = "0x5d78a2170000000000000000000000000000000000000000000000000000000000000040000000000000000000000000000000000000000000000000000000000000003c0000000000000000000000000000000000000000000000000000000000000014d8da6bf26964af9d7eed9e03e53415d37aa96045000000000000000000000000";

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
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-ens-test-"));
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

function pad32(data) {
	const pad = (32 - (data.length % 32)) % 32;
	return Buffer.concat([data, Buffer.alloc(pad)]);
}

function dns_encode(name) {
	const parts = [];
	for (const label of name.split(".")) {
		const bytes = Buffer.from(label, "utf8");
		if (bytes.length === 0 || bytes.length > 255) {
			throw new Error("invalid fixture name");
		}
		parts.push(Buffer.from([bytes.length]), bytes);
	}
	parts.push(Buffer.from([0]));
	return Buffer.concat(parts);
}

function resolve_call(name, inner) {
	const dns = dns_encode(name);
	const dns_tail = Buffer.concat([word(BigInt(dns.length)), pad32(dns)]);
	const inner_tail = Buffer.concat([word(BigInt(inner.length)), pad32(inner)]);
	const first_offset = 64n;
	const second_offset = 64n + BigInt(dns_tail.length);
	return Buffer.concat([
		Buffer.from([0x90, 0x61, 0xb9, 0x23]),
		word(first_offset),
		word(second_offset),
		dns_tail,
		inner_tail,
	]);
}

function addr_inner(address) {
	const bytes = bytes_from_hex(address);
	if (bytes.length !== 20) {
		throw new Error("invalid address");
	}
	return Buffer.concat([Buffer.alloc(12), bytes]);
}

function addr_call(node) {
	const node_bytes = bytes_from_hex("0x" + node);
	return Buffer.concat([Buffer.from([0x3b, 0x3b, 0x57, 0xde]), node_bytes]);
}

function text_call(node, key) {
	const node_bytes = bytes_from_hex("0x" + node);
	const key_bytes = Buffer.from(key, "utf8");
	return Buffer.concat([
		Buffer.from([0x59, 0xd1, 0xd4, 0x3c]),
		node_bytes,
		word(64n),
		word(BigInt(key_bytes.length)),
		pad32(key_bytes),
	]);
}

function resolve_result(inner, resolver) {
	const resolver_bytes = bytes_from_hex(resolver);
	if (resolver_bytes.length !== 20) {
		throw new Error("invalid resolver");
	}
	return "0x" + Buffer.concat([
		word(64n),
		Buffer.concat([Buffer.alloc(12), resolver_bytes]),
		word(BigInt(inner.length)),
		pad32(inner),
	]).toString("hex");
}

function string_result(value) {
	const bytes = Buffer.from(value, "utf8");
	const inner = Buffer.concat([word(32n), word(BigInt(bytes.length)), pad32(bytes)]);
	return "0x" + inner.toString("hex");
}

const VITALIK_RESOLVE_CALL = "0x" + resolve_call(
	"vitalik.eth",
	addr_call(NODE_VITALIK),
).toString("hex");
const TEXT_RESOLVE_CALL = "0x" + resolve_call(
	"vitalik.eth",
	text_call(NODE_VITALIK, "com.twitter"),
).toString("hex");
const TEXT_RESOLVE_RESULT = resolve_result(
	bytes_from_hex(string_result("hello")),
	INNER_RESOLVER,
);
const MISMATCH_RESOLVE_RESULT = resolve_result(
	addr_inner(OTHER),
	INNER_RESOLVER,
);

function create_fixture() {
	const state = {
		responses: [],
		fetchRequests: [],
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
			if (/^eth_send/.test(method) || /^eth_sign/.test(method) || method === "personal_sign") {
				state.broadcasts.push(method);
			}
			const item = state.responses.length > 0 ? state.responses.shift() : null;
			let response;
			if (method !== "eth_call") {
				response = { jsonrpc: "2.0", id: body.id, error: { code: -32601, message: "unexpected method" } };
			} else if (item && Object.prototype.hasOwnProperty.call(item, "error")) {
				response = { jsonrpc: "2.0", id: body.id, error: item.error };
			} else if (item && typeof item.result === "string") {
				response = { jsonrpc: "2.0", id: body.id, result: item.result };
			} else {
				response = { jsonrpc: "2.0", id: body.id, error: { code: -32603, message: "missing fixture response" } };
			}
			res.writeHead(200, { "Content-Type": "application/json" });
			res.end(JSON.stringify(response));
		});
	});
	return {
		state,
		server,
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
	const bridge_imports = host.create_imports(wmi, {});
	const encoder = new TextEncoder();
	let pending_done = null;
	const done_waiter = () => new Promise((resolve, reject) => {
		if (pending_done) {
			reject(new Error("overlapping case completion"));
			return;
		}
		const timeout = setTimeout(() => {
			pending_done = null;
			reject(new Error("ens case timed out"));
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
		evm_ens_test: {
			ens_config_url(ptr, cap) {
				const bytes = encoder.encode(url);
				if (bytes.length > Number(cap)) {
					return -1;
				}
				new Uint8Array(wmi.memory.buffer, Number(ptr) >>> 0, bytes.length).set(bytes);
				return bytes.length;
			},
			ens_case_done(case_id, status, error_code) {
				if (pending_done) {
					pending_done({
						case_id: Number(case_id),
						status: Number(status),
						error_code: Number(error_code),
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
	RESOLVER,
	RESOLVER_DEFAULT,
	VITALIK,
	OTHER,
	BLOCK,
	VITALIK_RESOLVE_CALL,
	TEXT_RESOLVE_CALL,
	VITALIK_RESOLVE_RESULT,
	VITALIK_REVERSE_RESULT,
	VITALIK_REVERSE_CALL,
	TEXT_RESOLVE_RESULT,
	MISMATCH_RESOLVE_RESULT,
	odin_root,
	build_opt_in_wasm,
	create_fixture,
	instantiate,
};
