// Builds the recovery extension example for js_wasm32 in release mode.
// Output goes to the OS temp directory by default so no build artifact is
// checked into the repository.
// Usage: node examples/wallet_browser/recovery/build_wasm.cjs [--check] [--strict] [--out path.wasm]
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");

const EXAMPLE_DIR = __dirname;
const REPO_ROOT = path.resolve(__dirname, "..", "..", "..");
const WASM_EXPORTS = [
	"_end",
	"_start",
	"default_context_ptr",
	"memory",
	"onaz_rpc_browser_alloc",
	"onaz_rpc_browser_deliver",
	"onaz_rpc_browser_free",
	"onaz_wallet_browser_alloc",
	"onaz_wallet_browser_deliver",
	"onaz_wallet_browser_free",
];
const EXPORT_LINK_FLAGS = [
	"--export-if-defined=default_context_ptr",
	"--export-if-defined=onaz_rpc_browser_alloc",
	"--export-if-defined=onaz_rpc_browser_free",
	"--export-if-defined=onaz_rpc_browser_deliver",
	"--export-if-defined=onaz_wallet_browser_alloc",
	"--export-if-defined=onaz_wallet_browser_free",
	"--export-if-defined=onaz_wallet_browser_deliver",
].join(" ");
const args = process.argv.slice(2);
let out_path = path.join(os.tmpdir(), "onaz_wallet_recovery.wasm");
let strict = false;
let check_only = false;
for (let i = 0; i < args.length; i += 1) {
	if (args[i] === "--out" && i + 1 < args.length) {
		out_path = path.resolve(args[i + 1]);
		i += 1;
	} else if (args[i].startsWith("--out:")) {
		out_path = path.resolve(args[i].slice("--out:".length));
	} else if (args[i] === "--strict") {
		strict = true;
	} else if (args[i] === "--check") {
		check_only = true;
	} else {
		console.error(`build_wasm.cjs: unknown argument: ${args[i]}`);
		process.exit(2);
	}
}

const replace = {};
function walk(dir) {
	let entries;
	try {
		entries = fs.readdirSync(dir, { withFileTypes: true });
	} catch (_err) {
		return;
	}
	for (const entry of entries) {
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

const overlay_path = path.join(os.tmpdir(), `onaz-wallet-recovery-overlay-${process.pid}.json`);
const odin_args = [
	check_only ? "check" : "build",
	EXAMPLE_DIR,
	`-collection:onaz=${path.join(REPO_ROOT, "lib")}`,
	"-target:js_wasm32",
	"-show-timings",
	`-overlay:${overlay_path}`,
];
if (!check_only) {
	// js_wasm32 LTO drops Odin @(export) callbacks unless wasm-ld is told to
	// retain them explicitly; verify the exact export set after linking.
	odin_args.push(
		"-o:speed",
		"-lto:thin",
		"-min-link-libs",
		`-extra-linker-flags:${EXPORT_LINK_FLAGS}`,
		`-out:${out_path}`,
	);
}
if (strict) {
	odin_args.push(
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
	);
}

function verify_exports(file) {
	let names;
	try {
		const module = new WebAssembly.Module(fs.readFileSync(file));
		names = WebAssembly.Module.exports(module).map((entry) => entry.name).sort();
	} catch (err) {
		console.error(`wallet_recovery wasm export verification failed: ${err && err.message ? err.message : err}`);
		return false;
	}
	const expected = [...WASM_EXPORTS].sort();
	const matches = names.length === expected.length &&
		names.every((name, i) => name === expected[i]);
	if (!matches) {
		console.error(
			`wallet_recovery wasm export set mismatch:\n` +
			`  expected: ${expected.join(", ")}\n` +
			`  actual:   ${names.join(", ")}`,
		);
	}
	return matches;
}

try {
	fs.writeFileSync(overlay_path, JSON.stringify({ Replace: replace }));
	const result = spawnSync("odin", odin_args, { stdio: "inherit" });
	process.exitCode = result.status === null ? 1 : result.status;
	if (result.status === 0 && !check_only) {
		if (!verify_exports(out_path)) {
			process.exitCode = 1;
		} else {
			console.log(`wallet_recovery wasm: ${out_path}`);
		}
	}
} finally {
	try {
		fs.unlinkSync(overlay_path);
	} catch (_err) {
		// Temporary overlay already gone.
	}
}
