// Isolated js_wasm32 Node suite for R8/R9/R10 browser/WASM fixtures.
// Builds a fresh module or loads --wasm, verifies exact exports, then runs
// deterministic in-WASM assertions under mem.Tracking_Allocator.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const HERE = __dirname;
const EXPECTED_EXPORTS = [
	"_end",
	"_start",
	"aa_test_assertions",
	"aa_test_bad_frees",
	"aa_test_leaks",
	"aa_test_run",
	"default_context_ptr",
	"memory",
].sort();

function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
}

function verify_exports(bytes) {
	const names = WebAssembly.Module.exports(new WebAssembly.Module(bytes))
		.map((entry) => entry.name).sort();
	assert(
		names.length === EXPECTED_EXPORTS.length &&
			names.every((name, i) => name === EXPECTED_EXPORTS[i]),
		`wasm exports mismatch: got ${names.join(", ")}`,
	);
}

function install_runtime() {
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	const odin_root = execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
	require(path.join(odin_root, "core", "sys", "wasm", "js", "odin.js"));
}

function run_module(bytes) {
	install_runtime();
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const instance = new WebAssembly.Instance(new WebAssembly.Module(bytes), imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	exports._start();
	const run = (name, ...args) => exports[name](...args, exports.default_context_ptr());
	const status = Number(run("aa_test_run"));
	const count = Number(run("aa_test_assertions"));
	const leaks = Number(run("aa_test_leaks"));
	const bad_frees = Number(run("aa_test_bad_frees"));
	assert(status === 0, `in-WASM assertions failed with status ${status}`);
	assert(count > 0, "assertion count must be positive");
	assert(leaks === 0, `leak count ${leaks}`);
	assert(bad_frees === 0, `bad free count ${bad_frees}`);
	return { count, leaks, bad_frees };
}

function main() {
	const args = process.argv.slice(2);
	let wasm_path = null;
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] === "--wasm" && i + 1 < args.length) {
			wasm_path = path.resolve(args[i + 1]);
			i += 1;
		} else if (!args[i].startsWith("--") && !wasm_path) {
			wasm_path = path.resolve(args[i]);
		}
	}
	if (wasm_path) {
		const bytes = fs.readFileSync(wasm_path);
		verify_exports(bytes);
		const result = run_module(bytes);
		console.log(`aa_test: passed ${result.count} assertions`);
		console.log(`aa_test wasm: ${bytes.byteLength} bytes`);
		return;
	}
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-aa-run-"));
	const built = path.join(temp_dir, "aa_test.wasm");
	try {
		const result = spawnSync(process.execPath, [
			path.join(HERE, "build_wasm.cjs"),
			"--strict",
			"--out",
			built,
		], { stdio: "inherit" });
		assert(result.status === 0, `build_wasm.cjs exited ${result.status}`);
		const bytes = fs.readFileSync(built);
		verify_exports(bytes);
		const outcome = run_module(bytes);
		console.log(`aa_test: passed ${outcome.count} assertions`);
		console.log(`aa_test wasm: ${bytes.byteLength} bytes`);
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
}

main();
