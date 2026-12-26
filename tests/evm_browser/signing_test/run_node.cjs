// Isolated js_wasm32 Node suite for EIP-191/EIP-712, SIWE, Legacy/EIP-2930/
// EIP-7702 transaction signing, ERC token write calldata and unlocked wallet
// signing. Known answers come from native tests, EIP specifications, or
// independent OpenSSL/Node computations as noted in fixtures.cjs.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const F = require("./fixtures.cjs");

const EXPORTS = Object.freeze([
	"signing_test_personal_hello",
	"signing_test_personal_hello_world",
	"signing_test_validator_hash",
	"signing_test_eip712_manual",
	"signing_test_eip712_json_sign",
	"signing_test_eip191_sign",
	"signing_test_siwe_spec",
	"signing_test_siwe_parse_errors",
	"signing_test_siwe_sign",
	"signing_test_siwe_verify",
	"signing_test_legacy_eip155_vector",
	"signing_test_legacy_roundtrip",
	"signing_test_eip2930_kat",
	"signing_test_eip2930_roundtrip",
	"signing_test_eip7702_kat",
	"signing_test_eip7702_auth_kat",
	"signing_test_eip7702_roundtrip",
	"signing_test_erc20_writes",
	"signing_test_erc721_writes",
	"signing_test_erc1155_writes",
	"signing_test_wallet_sign_message",
	"signing_test_wallet_sign_transaction",
]);

let passed = 0;
function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
	passed += 1;
}

function expected_case_ids() {
	return new Set([
		...Object.keys(F.EXPECTED_HEX).map(Number),
		...Object.keys(F.EXPECTED_TEXT).map(Number),
		...Object.keys(F.SIGNATURE_DIGESTS).map(Number),
	]);
}

function run_suite(wasm_bytes) {
	F.install_runtime();
	const ctx = F.instantiate(wasm_bytes);

	for (const name of EXPORTS) {
		const code = Number(ctx.call(name));
		assert(code === 0, `${name} returned ${code}`);
	}

	const seen = new Set();
	for (const report of ctx.reports) {
		const id = report.case_id;
		assert(!seen.has(id), `case ${id} reported once`);
		seen.add(id);
		if (Object.prototype.hasOwnProperty.call(F.EXPECTED_HEX, id)) {
			const want = F.EXPECTED_HEX[id];
			assert(report.status === 0, `case ${id} status=${report.status}`);
			assert(report.value.toString("hex") === want, `case ${id} value mismatch`);
			continue;
		}
		if (Object.prototype.hasOwnProperty.call(F.EXPECTED_TEXT, id)) {
			const want = F.EXPECTED_TEXT[id];
			assert(report.status === 0, `case ${id} status=${report.status}`);
			assert(report.value.toString("utf8") === want, `case ${id} text mismatch`);
			continue;
		}
		if (Object.prototype.hasOwnProperty.call(F.SIGNATURE_DIGESTS, id)) {
			assert(report.status === 0, `case ${id} status=${report.status}`);
			assert(report.value.length === 65, `case ${id} signature length`);
			assert(
				F.verify_ecdsa(F.SIGNATURE_DIGESTS[id], report.value, F.ANVIL_PUBLIC),
				`case ${id} ECDSA signature/low-S/parity verification failed`,
			);
			continue;
		}
		assert(false, `unexpected reported case ${id}`);
	}

	const expected = expected_case_ids();
	assert(seen.size === expected.size, `reported ${seen.size} of ${expected.size} cases`);
	for (const id of expected) {
		assert(seen.has(id), `case ${id} reported`);
	}
	console.log(`signing_test: passed ${passed} assertions (${EXPORTS.length} exports)`);
}

function main() {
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
	if (wasm_path) {
		run_suite(fs.readFileSync(wasm_path));
		return;
	}
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-signing-run-"));
	const built = path.join(temp_dir, "signing_test.wasm");
	try {
		F.build_opt_in_wasm(built);
		run_suite(fs.readFileSync(built));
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

try {
	main();
} catch (err) {
	console.error(err);
	process.exit(1);
}
