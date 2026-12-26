import { createRequire } from "node:module";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { loadFixtures, LOOP, VERIFY } from "./util.mjs";
import * as rows_types from "./rows_types.mjs";
import * as rows_abi from "./rows_abi.mjs";
import * as rows_rpc from "./rows_rpc.mjs";
import { Caches } from "ox";

const require = createRequire(import.meta.url);
const __dirname = path.dirname(fileURLToPath(import.meta.url));

const ROWS = [
	["keccak_32", 20000],
	["keccak_68", 20000],
	["keccak_4096", 500],
	["address_parse_lower", 50000],
	["address_parse_checksum", 5000],
	["address_checksum_write", 5000],
	["u256_dec_read", 50000],
	["u256_hex_read", 50000],
	["u256_dec_write", 20000],
	["u256_hex_write", 20000],
	["erc20_encode_static", 20000],
	["erc20_encode_generated", 20000],
	["erc20_encode_dynamic", 5000],
	["erc20_decode_static", 20000],
	["erc20_decode_direct", 20000],
	["erc20_decode_dynamic", 5000],
	["tuple_array_encode", 2000],
	["tuple_array_decode", 2000],
	["tx1559_encode", 5000],
	["tx1559_decode", 2000],
	["tx1559_hash", 2000],
	["tx7702_encode", 2000],
	["eip712_permit_hash", 1000],
	["eip712_mail_hash", 1000],
	["secp256k1_sign", 200],
	["secp256k1_recover", 100],
	["rpc_logs_1", 1000],
	["rpc_logs_1000", 10],
	["rpc_logs_4000", 3],
	["rpc_receipt", 500],
	["rpc_block", 500],
	["rpc_get_balance_request", 10000],
	["userop_v08_hash", 2000],
];

const ROW_FNS = {
	...rows_types,
	...rows_abi,
	...rows_rpc,
};

function parseArgs(argv) {
	const out = { verifyOnly: false, wasm: null, fixtures: null };
	const take = (i, prefix) => (argv[i].startsWith(prefix + "=") ? argv[i].slice(prefix.length + 1) : argv[++i]);
	for (let i = 2; i < argv.length; i++) {
		const a = argv[i];
		if (a === "--verify-only") out.verifyOnly = true;
		else if (a === "--wasm" || a.startsWith("--wasm=")) out.wasm = take(i, "--wasm");
		else if (a === "--fixtures" || a.startsWith("--fixtures=")) out.fixtures = take(i, "--fixtures");
	}
	if (!out.wasm) throw new Error("missing --wasm");
	if (!out.fixtures) throw new Error("missing --fixtures");
	return out;
}

function odinRoot() {
	if (process.env.ODIN_ROOT) return process.env.ODIN_ROOT;
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

let odinJsLoaded = false;
function ensureOdinJs() {
	if (odinJsLoaded) return;
	const root = odinRoot();
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(root, "core", "sys", "wasm", "js", "odin.js"));
	globalThis.fetch = async (filePath) => {
		const buf = fs.readFileSync(filePath);
		return {
			arrayBuffer: async () => buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength),
		};
	};
	odinJsLoaded = true;
}

async function runOdinWasm(wasmPath) {
	ensureOdinJs();
	await globalThis.window.odin.runWasm(wasmPath, null);
}

function verifyOx(f) {
	const checksums = {};
	for (const [id] of ROWS) {
		const fn = ROW_FNS["row_" + id];
		const h = fn(f, VERIFY, 1);
		checksums[id] = h.toString(16).padStart(16, "0");
	}
	return { impl: "ox", rows: checksums };
}

function measureOx(f) {
	const checksums = {};
	const results = {};
	for (const [id] of ROWS) {
		const fn = ROW_FNS["row_" + id];
		const h = fn(f, VERIFY, 1);
		checksums[id] = h.toString(16).padStart(16, "0");
	}
	for (const [id, iters] of ROWS) {
		const fn = ROW_FNS["row_" + id];
		const warm = Math.min(iters, iters >= 1000 ? 100 : iters >= 100 ? 10 : 1);
		if (warm > 0) fn(f, LOOP, warm);
		if (global.gc) global.gc();
		Caches.clear();
		const c0 = process.cpuUsage();
		const t0 = process.hrtime.bigint();
		const sink = fn(f, LOOP, iters);
		const t1 = process.hrtime.bigint();
		const cu = process.cpuUsage(c0);
		const ns = Number(t1 - t0) / iters;
		const cpu = (cu.user + cu.system) * 1000 / iters;
		results[id] = {
			checksum: checksums[id],
			ns,
			cpu_ns: cpu,
			allocs: null,
			bytes: null,
			peak: 0,
		};
		// Keep sink live until after timing.
		if (Number.isNaN(sink)) throw new Error("bad sink");
	}
	// Approximate per-op retention with heapUsed around one operation.
	for (const [id] of ROWS) {
		const fn = ROW_FNS["row_" + id];
		if (global.gc) global.gc();
		const before = process.memoryUsage().heapUsed;
		fn(f, LOOP, 1);
		const after = process.memoryUsage().heapUsed;
		results[id].peak = Math.max(0, after - before);
	}
	return { impl: "ox", rows: results };
}

async function main() {
	const args = parseArgs(process.argv);
	const f = loadFixtures(args.fixtures);
	let ox;
	if (args.verifyOnly) {
		ox = verifyOx(f);
	} else {
		ox = measureOx(f);
	}
	await runOdinWasm(args.wasm);
	console.log("@@NODE " + JSON.stringify({ ox }));
}

main().catch((err) => {
	console.error(err && err.stack ? err.stack : err);
	process.exit(1);
});
