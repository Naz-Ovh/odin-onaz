// Builds the js_wasm32 Odin verifier module used only by the opt-in Brave
// passkey integration test. Output defaults to the OS temp directory.
// Usage: node examples/webauthn_browser/build_wasm.cjs [--check] [--strict] [--out path.wasm]
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");

const HERE = __dirname;
const REPO = path.resolve(HERE, "..", "..");
const EXPORT_LINK_FLAGS = [
	"--export-if-defined=default_context_ptr",
	"--export-if-defined=passkey_test_alloc",
	"--export-if-defined=passkey_test_free",
	"--export-if-defined=passkey_test_verify",
	"--export-if-defined=passkey_test_challenge_mismatch_code",
	"--export-if-defined=passkey_test_invalid_signature_code",
	"--export-if-defined=passkey_test_credential_mismatch_code",
].join(" ");
const EXPECTED_EXPORTS = [
	"_end",
	"_start",
	"default_context_ptr",
	"memory",
	"passkey_test_alloc",
	"passkey_test_free",
	"passkey_test_verify",
	"passkey_test_challenge_mismatch_code",
	"passkey_test_invalid_signature_code",
	"passkey_test_credential_mismatch_code",
].sort();

const args = process.argv.slice(2);
let out_path = path.join(os.tmpdir(), "onaz_passkey_verify.wasm");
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
walk(path.join(REPO, "lib"));

const overlay_path = path.join(os.tmpdir(), `onaz-passkey-test-overlay-${process.pid}.json`);
const odin_args = [
	check_only ? "check" : "build",
	HERE,
	`-collection:onaz=${path.join(REPO, "lib")}`,
	"-target:js_wasm32",
	"-show-timings",
	`-overlay:${overlay_path}`,
];
if (!check_only) {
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
		console.error(`passkey verifier wasm export check failed: ${err && err.message ? err.message : err}`);
		return false;
	}
	const matches = names.length === EXPECTED_EXPORTS.length &&
		names.every((name, i) => name === EXPECTED_EXPORTS[i]);
	if (!matches) {
		console.error(
			`passkey verifier wasm export mismatch:\n` +
			`  expected: ${EXPECTED_EXPORTS.join(", ")}\n` +
			`  actual:   ${names.join(", ")}`,
		);
	}
	return matches;
}

try {
	fs.writeFileSync(overlay_path, JSON.stringify({ Replace: replace }));
	const result = spawnSync("odin", odin_args, { stdio: "inherit" });
	process.exitCode = result.status === null ? 1 : result.status;
	if (result.status === 0 && !check_only && !verify_exports(out_path)) {
		process.exitCode = 1;
	}
} finally {
	try {
		fs.unlinkSync(overlay_path);
	} catch (_err) {
		// Temporary overlay already gone.
	}
}
