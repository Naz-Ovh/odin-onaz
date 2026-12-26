// Shared strict-build helpers, exact Geth wire fixtures and fake host channels
// for the isolated browser eth_call simulation fixture suite.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");
const host = require(HOST_JS_PATH);

const ADDR_A = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const ADDR_B = "0x70997970c51812dc3a010c7d01b50e0d17dc79c8";
const H1 = "0x" + "11".repeat(32);
const H2 = "0x" + "22".repeat(32);
const H3 = "0x" + "33".repeat(32);
const H4 = "0x" + "44".repeat(32);
const H5 = "0x" + "55".repeat(32);

const EXPECTED_CASES = Object.freeze({
	0: [
		{ to: ADDR_B },
		"latest",
		{
			[ADDR_A]: {
				balance: "0xde0b6b3a7640000",
				nonce: "0x2a",
				code: "0x6000",
				state: { [H1]: H2 },
				movePrecompileToAddress: ADDR_B,
			},
			[ADDR_B]: {
				stateDiff: { [H3]: H4 },
			},
		},
		{
			number: "0x1e240",
			prevRandao: H5,
			time: "0x6553f100",
			gasLimit: "0x1c9c380",
			feeRecipient: ADDR_A,
			baseFeePerGas: "0x3b9aca00",
			blobBaseFee: "0x1",
		},
	],
	1: [
		{
			from: ADDR_A,
			to: ADDR_B,
			gas: "0x0",
			gasPrice: "0x0",
			value: "0x0",
			data: "0x",
			nonce: "0x0",
			chainId: "0x0",
			accessList: [],
		},
		"0x0",
		{},
		{},
	],
	2: [
		{
			to: ADDR_B,
			gas: "0x5208",
			maxFeePerGas: "0xa",
			maxPriorityFeePerGas: "0x2",
			value: "0x1",
			data: "0xa9059cbb",
			nonce: "0x2a",
			chainId: "0x1",
			accessList: [
				{ address: ADDR_B, storageKeys: [H1, H2] },
				{ address: ADDR_A, storageKeys: [] },
			],
		},
		"0x7b",
		null,
		{ number: "0x1" },
	],
	3: [
		{ to: ADDR_A },
		"latest",
		{
			[ADDR_A]: { code: "0x" },
			[ADDR_B]: { state: {} },
		},
	],
	4: [
		{ to: ADDR_A },
		"pending",
		{
			[ADDR_A]: { stateDiff: {} },
			[ADDR_B]: {},
		},
		{ time: "0x0" },
	],
	5: [
		{ to: ADDR_B },
		"latest",
	],
});

const VALIDATION_ERRORS = Object.freeze([
	{ case_id: 100, error: 2, label: "gasPrice conflicts with 1559 fees" },
	{ case_id: 101, error: 2, label: "priority fee without max fee" },
	{ case_id: 102, error: 2, label: "max fee below priority fee" },
	{ case_id: 103, error: 3, label: "nil block selector" },
	{ case_id: 104, error: 3, label: "invalid block tag enum" },
	{ case_id: 105, error: 3, label: "zero block gasLimit override" },
	{ case_id: 106, error: 4, label: "state and stateDiff together" },
	{ case_id: 107, error: 5, label: "duplicate state override account" },
	{ case_id: 108, error: 6, label: "duplicate state slot" },
	{ case_id: 109, error: 6, label: "duplicate stateDiff slot" },
	{ case_id: 110, error: 1, label: "nil destination builder" },
]);

const TYPED_VALIDATION_ERRORS = Object.freeze([
	{ case_id: 100, error: 28, label: "gasPrice conflicts with 1559 fees" },
	{ case_id: 101, error: 28, label: "priority fee without max fee" },
	{ case_id: 102, error: 28, label: "max fee below priority fee" },
	{ case_id: 103, error: 28, label: "nil block selector" },
	{ case_id: 104, error: 28, label: "invalid block tag enum" },
	{ case_id: 105, error: 28, label: "zero block gasLimit override" },
	{ case_id: 106, error: 21, label: "state and stateDiff together" },
	{ case_id: 107, error: 21, label: "duplicate state override account" },
	{ case_id: 108, error: 21, label: "duplicate state slot" },
	{ case_id: 109, error: 21, label: "duplicate stateDiff slot" },
]);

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
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-simulation-test-"));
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

function create_fake_fetch() {
	const calls = [];
	function fetch(url, init) {
		const body = decoder.decode(init.body);
		const parsed = JSON.parse(body);
		const record = {
			url,
			body,
			id: parsed.id,
			method: parsed.method,
			params: parsed.params,
		};
		calls.push(record);
		return new Promise((resolve, reject) => {
			record.resolve = resolve;
			record.reject = reject;
		});
	}
	return { calls, fetch };
}

function create_fake_provider() {
	const calls = [];
	const provider = {
		request(args) {
			const record = {
				method: args.method,
				params: args.params,
			};
			calls.push(record);
			return new Promise((resolve, reject) => {
				record.resolve = resolve;
				record.reject = reject;
			});
		},
	};
	return { calls, provider };
}

function response_ok(id, result) {
	const bytes = encoder.encode(JSON.stringify({
		jsonrpc: "2.0",
		id,
		result,
	}));
	return {
		ok: true,
		status: 200,
		body: null,
		async arrayBuffer() {
			return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
		},
	};
}

function response_error(id, error) {
	const bytes = encoder.encode(JSON.stringify({
		jsonrpc: "2.0",
		id,
		error,
	}));
	return {
		ok: true,
		status: 200,
		body: null,
		async arrayBuffer() {
			return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
		},
	};
}

function install_runtime() {
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(odin_root(), "core", "sys", "wasm", "js", "odin.js"));
}

function read_bytes(wmi, ptr, len) {
	if (!len || !ptr) {
		return new Uint8Array(0);
	}
	return new Uint8Array(wmi.memory.buffer, ptr >>> 0, len);
}

function instantiate(wasm_bytes, fetch_harness, provider_harness) {
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const host_imports = host.create_imports(wmi, {
		fetch: fetch_harness.fetch,
		provider: provider_harness.provider,
	});
	const logs = { events: [], failures: [] };
	const test_imports = {
		report_event(
			channel,
			id,
			result_ptr,
			result_len,
			err_present,
			err_kind,
			err_code,
			message_ptr,
			message_len,
			data_ptr,
			data_len,
		) {
			logs.events.push({
				channel: Number(channel),
				id: Number(id),
				result: decoder.decode(read_bytes(wmi, result_ptr, Number(result_len))),
				err_present: Number(err_present) !== 0,
				err_kind: Number(err_kind),
				err_code: Number(err_code),
				message: decoder.decode(read_bytes(wmi, message_ptr, Number(message_len))),
				data: decoder.decode(read_bytes(wmi, data_ptr, Number(data_len))),
			});
		},
		report_fail(ptr, len) {
			logs.failures.push(decoder.decode(read_bytes(wmi, ptr, Number(len))));
		},
	};
	const imports = {
		...base_imports,
		...host_imports,
		sim_browser_test: test_imports,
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
	ADDR_A,
	ADDR_B,
	EXPECTED_CASES,
	VALIDATION_ERRORS,
	TYPED_VALIDATION_ERRORS,
	build_opt_in_wasm,
	create_fake_fetch,
	create_fake_provider,
	response_ok,
	response_error,
	install_runtime,
	instantiate,
	settle,
};
