// Builds examples/evm_browser for js_wasm32 with the repository's test-file
// overlay so imported library *_test.odin files stay out of the WASM module.
// Usage: node examples/evm_browser/build_wasm.cjs [--check] [--strict] [--with-client] [--out path.wasm]
// Default builds the lightweight sample (22/18 jobs). --with-client compiles
// api.odin and -define:EVMB_CLIENT=true for the additive 27/23 client checks.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");

const repo_root = path.resolve(__dirname, "..", "..");
const args = process.argv.slice(2);
let out_path = path.join(__dirname, "evm_browser.wasm");
let strict = false;
let check_only = false;
let with_client = false;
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
	} else if (args[i] === "--with-client") {
		with_client = true;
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
walk(path.join(repo_root, "lib"));
if (!with_client) {
	// Keep the default module free of client/signer imports and state.
	replace[path.resolve(__dirname, "api.odin")] = "";
}

const overlay_path = path.join(os.tmpdir(), `onaz-evm-browser-overlay-${process.pid}.json`);
const odin_args = [
	check_only ? "check" : "build",
	path.join(repo_root, "examples", "evm_browser"),
	`-collection:onaz=${path.join(repo_root, "lib")}`,
	"-target:js_wasm32",
	"-show-timings",
	`-overlay:${overlay_path}`,
];
if (!check_only) {
	odin_args.push(`-out:${out_path}`);
}
if (with_client) {
	odin_args.push("-define:EVMB_CLIENT=true");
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

try {
	fs.writeFileSync(overlay_path, JSON.stringify({ Replace: replace }));
	const result = spawnSync("odin", odin_args, { stdio: "inherit" });
	process.exitCode = result.status === null ? 1 : result.status;
} finally {
	try {
		fs.unlinkSync(overlay_path);
	} catch (_err) {
		// Temporary overlay already gone.
	}
}
