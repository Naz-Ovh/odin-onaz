// Opt-in js_wasm32 Node fixture for typed contract_function calls through the
// real Fetch and EIP-1193 provider adapters. Reuses example fixture server.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");
const {
	start_fixture_server,
	create_fixture_provider,
	HOST_JS_PATH,
} = require("../../../examples/evm_browser/fixture_server.cjs");
const {
	ERC20_FIXTURE_ADDRESS,
	ERC20_MALFORMED_ADDRESS,
	ERC20_REVERT_ADDRESS,
} = require("../../../examples/evm_browser/fixture_evm.cjs");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const owner = "0x" + "33".repeat(20);
const calldata = "0x70a08231" + "00".repeat(12) + "33".repeat(20);
const block = "0x10";
const VET = [
	"-vet", "-vet-style", "-vet-semicolon", "-vet-tabs", "-vet-using-param",
	"-vet-nil-deref", "-vet-uninitialized", "-vet-atomic-access", "-disallow-do",
	"-warnings-as-errors",
];

let passed = 0;
function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
	passed += 1;
}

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
			const full = path.join(dir, entry.name);
			if (entry.isDirectory()) {
				if (entry.name !== ".git" && entry.name !== "node_modules") {
					walk(full);
				}
			} else if (entry.name.endsWith("_test.odin")) {
				replace[path.resolve(full)] = "";
			}
		}
	}
	walk(path.join(REPO_ROOT, "lib"));
	fs.writeFileSync(file_path, JSON.stringify({ Replace: replace }));
}

function build_opt_in_wasm(wasm_path) {
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-contract-test-"));
	const overlay_path = path.join(temp_dir, "overlay.json");
	try {
		write_test_overlay(overlay_path);
		const args = [
			"build", TEST_DIR, `-collection:onaz=${path.join(REPO_ROOT, "lib")}`,
			"-target:js_wasm32", "-o:speed", `-overlay:${overlay_path}`, ...VET,
			`-out:${wasm_path}`,
		];
		const result = spawnSync("odin", args, { stdio: "inherit" });
		if (result.status !== 0) {
			throw new Error(`odin build failed with exit ${result.status}`);
		}
	} finally {
		try { fs.unlinkSync(overlay_path); } catch (_err) { /* Already gone. */ }
		try { fs.rmdirSync(temp_dir); } catch (_err) { /* Already gone. */ }
	}
}

async function instantiate(wasm_bytes, fixture, provider, captured) {
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const host = require(HOST_JS_PATH);
	const native_fetch = globalThis.fetch.bind(globalThis);
	const capture_fetch = async (url, init) => {
		const raw = init && init.body ? Buffer.from(init.body).toString("utf8") : "";
		let body = null;
		try { body = JSON.parse(raw); } catch (_err) { /* Record raw only. */ }
		captured.push({ url, raw, body });
		return native_fetch(url, init);
	};
	const bridge_imports = host.create_imports(wmi, {
		provider,
		fetch: capture_fetch,
	});
	const encoder = new TextEncoder();
	let pending_done = null;
	const done_waiter = () => new Promise((resolve, reject) => {
		if (pending_done) {
			reject(new Error("overlapping case completion"));
			return;
		}
		const timer = setTimeout(() => {
			pending_done = null;
			reject(new Error("contract test case timed out"));
		}, 5000);
		pending_done = (value) => {
			clearTimeout(timer);
			pending_done = null;
			resolve(value);
		};
	});
	const imports = {
		...base_imports,
		...bridge_imports,
		evm_contract_test: {
			ct_config_url(ptr, cap) {
				const bytes = encoder.encode(fixture.fetchUrl);
				if (bytes.length > Number(cap)) {
					return -1;
				}
				new Uint8Array(wmi.memory.buffer, Number(ptr) >>> 0, bytes.length).set(bytes);
				return bytes.length;
			},
			ct_case_done(case_id, status, error_code, result_count) {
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
		done_waiter,
		call(name, ...args) {
			return exports[name](...args, exports.default_context_ptr());
		},
	};
}

function assert_fetch_wire(record, target, label) {
	assert(record && record.body, label + ": captured fetch request");
	assert(record.raw === JSON.stringify(record.body), label + ": canonical fetch JSON");
	const want = {
		jsonrpc: "2.0",
		id: record.body.id,
		method: "eth_call",
		params: [{ to: target, data: calldata }, block],
	};
	assert(JSON.stringify(record.body) === JSON.stringify(want), label + ": exact fetch call wire");
	assert(calldata.startsWith("0x70a08231") && calldata.length === 74, label + ": selector parity vector");
}

function assert_provider_wire(record, target, label) {
	assert(record, label + ": captured provider request");
	assert(record.method === "eth_call", label + ": provider method eth_call");
	const want = [{ to: target, data: calldata }, block];
	assert(JSON.stringify(record.params) === JSON.stringify(want), label + ": exact provider call wire");
}

async function run_case(ctx, case_id) {
	const done = ctx.done_waiter();
	const rc = Number(ctx.call("ct_test_start", case_id));
	assert(rc === 0, `case ${case_id}: started`);
	const completion = await done;
	assert(completion.case_id === case_id, `case ${case_id}: completion id`);
	return completion;
}

async function run_wasm(wasm_bytes) {
	const fixture = await start_fixture_server();
	const provider = create_fixture_provider();
	const captured = [];
	try {
		const ctx = await instantiate(wasm_bytes, fixture, provider, captured);
		assert(Number(ctx.call("ct_test_init")) === 0, "typed contract spec and adapters initialized");

		// 1. Fetch typed success; query calldata destroyed after begin, result
		//    decoded from borrowed event result and retained as a typed U256.
		let http_start = fixture.stats.httpMethods.length;
		let provider_start = provider.calls.length;
		let fetch_start = captured.length;
		const fetch_ok = await run_case(ctx, 1);
		assert(fetch_ok.status === 0 && fetch_ok.result_count === 1, "fetch success decoded");
		assert(captured.length === fetch_start + 1, "fetch success one request");
		assert_fetch_wire(captured[fetch_start], ERC20_FIXTURE_ADDRESS, "fetch success");
		assert(fixture.stats.httpMethods.slice(http_start).join(",") === "eth_call", "fetch server saw eth_call");
		assert(provider.calls.length === provider_start, "fetch case made no provider request");
		assert(Number(ctx.call("ct_test_value_matches")) === 1, "borrowed result became retained typed U256");

		// 2. Provider typed success through the injected provider adapter.
		http_start = fixture.stats.httpMethods.length;
		provider_start = provider.calls.length;
		fetch_start = captured.length;
		const provider_ok = await run_case(ctx, 2);
		assert(provider_ok.status === 0 && provider_ok.result_count === 1, "provider success decoded");
		assert(captured.length === fetch_start, "provider case made no fetch request");
		assert(provider.calls.length === provider_start + 1, "provider success one request");
		assert_provider_wire(provider.calls[provider_start], ERC20_FIXTURE_ADDRESS, "provider success");
		assert(Number(ctx.call("ct_test_value_matches")) === 1, "provider typed U256 matches fixture");

		// 3. Fetch malformed result (fixture returns 0x1234 for eth_call).
		http_start = fixture.stats.httpMethods.length;
		provider_start = provider.calls.length;
		fetch_start = captured.length;
		const malformed = await run_case(ctx, 3);
		assert(malformed.status === 13 && malformed.error_code === -32603 && malformed.result_count === 0,
			"malformed result rejected as decode error");
		assert(captured.length === fetch_start + 1, "malformed fetch request captured");
		assert_fetch_wire(captured[fetch_start], ERC20_MALFORMED_ADDRESS, "fetch malformed");
		assert(provider.calls.length === provider_start, "malformed case made no provider request");
		assert(Number(ctx.call("ct_test_value_matches")) === -1, "malformed result retains no typed value");

		// 4. Provider revert with Error(string) data decoded to client.Revert.
		http_start = fixture.stats.httpMethods.length;
		provider_start = provider.calls.length;
		fetch_start = captured.length;
		const reverted = await run_case(ctx, 4);
		assert(reverted.status === 16 && reverted.result_count === 0,
			"provider revert decoded as typed client.Revert");
		assert(captured.length === fetch_start, "revert case made no fetch request");
		assert(provider.calls.length === provider_start + 1, "revert provider request captured");
		assert_provider_wire(provider.calls[provider_start], ERC20_REVERT_ADDRESS, "provider revert");
		assert(Number(ctx.call("ct_test_value_matches")) === -1, "revert retains no typed value");

		// 5. All traffic stayed read-only; no broadcast or signing method ran.
		const all_methods = [
			...fixture.stats.httpMethods,
			...provider.calls.map((call) => call.method),
		];
		assert(fixture.stats.httpMethods.length === 2, "exactly two fetch requests total");
		assert(provider.calls.length === 2, "exactly two provider requests total");
		assert(fixture.stats.sendRawParams.length === 0, "no raw transaction was submitted");
		assert(all_methods.every((method) => method === "eth_call"), "only eth_call methods used");
		assert(captured.every((item) => item.body && item.body.method === "eth_call"), "no fetch broadcast");
		assert(Number(ctx.call("ct_test_destroy")) === 0, "adapters destroyed");
	} finally {
		await fixture.close();
	}
	console.log(`contract_test: passed ${passed} assertions`);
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
	const odin = odin_root();
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(odin, "core", "sys", "wasm", "js", "odin.js"));
	if (wasm_path) {
		await run_wasm(fs.readFileSync(wasm_path));
		return;
	}
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-contract-run-"));
	const built = path.join(temp_dir, "contract_test.wasm");
	try {
		build_opt_in_wasm(built);
		await run_wasm(fs.readFileSync(built));
	} finally {
		try { fs.unlinkSync(built); } catch (_err) { /* Already gone. */ }
		try { fs.rmdirSync(temp_dir); } catch (_err) { /* Already gone. */ }
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
