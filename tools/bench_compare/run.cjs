#!/usr/bin/env node
// Fair Odin-Onaz vs Alloy (Rust) vs Ox (JS) comparison driver.
// Usage: node tools/bench_compare/run.cjs --onaz=<lib dir> [--rounds=9] [--prepare-base]
"use strict";

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

const TOOL = __dirname;
const ROOT = path.resolve(TOOL, "..", "..");
const BUILD = path.join(ROOT, "build", "compare");
const FIXTURES = path.join(TOOL, "fixtures.txt");

function parseArgs(argv) {
	const out = { onaz: null, rounds: 9, prepareBase: false, skipBuild: false };
	for (let i = 2; i < argv.length; i++) {
		const a = argv[i];
		if (a.startsWith("--onaz=")) out.onaz = a.slice(7);
		else if (a === "--onaz") out.onaz = argv[++i];
		else if (a.startsWith("--rounds=")) out.rounds = Number(a.slice(9));
		else if (a === "--rounds") out.rounds = Number(argv[++i]);
		else if (a === "--prepare-base") out.prepareBase = true;
		else if (a === "--skip-build") out.skipBuild = true;
		else if (a === "--help" || a === "-h") {
			console.log("usage: node tools/bench_compare/run.cjs --onaz=<lib dir> [--rounds=9] [--prepare-base] [--skip-build]");
			process.exit(0);
		} else {
			console.error("unknown argument: " + a);
			process.exit(2);
		}
	}
	if (!Number.isFinite(out.rounds) || out.rounds < 9 || !Number.isInteger(out.rounds)) {
		console.error("--rounds must be an integer >= 9");
		process.exit(2);
	}
	if (!out.onaz) {
		console.error("--onaz=<lib dir> is required (for example --onaz=build/compare/base/lib)");
		process.exit(2);
	}
	return out;
}

const args = parseArgs(process.argv);
const HOME_TMP = path.join(BUILD, "home");
const TMP_DIR = path.join(BUILD, "tmp");
for (const d of [BUILD, HOME_TMP, TMP_DIR]) fs.mkdirSync(d, { recursive: true });

function cleanEnv(extra = {}) {
	const env = {
		PATH: process.env.PATH || "/usr/bin:/bin",
		HOME: HOME_TMP,
		TMPDIR: TMP_DIR,
		LANG: "C",
		LC_ALL: "C",
	};
	// Rustup proxies locate the installed toolchain through RUSTUP_HOME; keep
	// it while CARGO_HOME stays isolated under build/compare.
	if (process.env.RUSTUP_HOME) env.RUSTUP_HOME = process.env.RUSTUP_HOME;
	else if (fs.existsSync(path.join(os.homedir(), ".rustup"))) env.RUSTUP_HOME = path.join(os.homedir(), ".rustup");
	return { ...env, ...extra };
}

function run(cmd, cargs, opts = {}) {
	const r = spawnSync(cmd, cargs, {
		cwd: opts.cwd || ROOT,
		env: opts.env || cleanEnv(),
		encoding: opts.encoding || "utf8",
		maxBuffer: 256 * 1024 * 1024,
		input: opts.input,
	});
	if (r.error) throw r.error;
	if (r.status !== 0) {
		const err = (r.stderr || "").toString();
		throw new Error(`${cmd} ${cargs.join(" ")} failed (${r.status}):\n${err.slice(0, 4000)}`);
	}
	return r.stdout;
}

function toolVersion(cmd, vargs) {
	try { return run(cmd, vargs).trim().split("\n")[0]; } catch { return "n/a"; }
}

function cpuModel() {
	try {
		const line = fs.readFileSync("/proc/cpuinfo", "utf8").split("\n").find((l) => l.startsWith("model name"));
		return line ? line.split(":")[1].trim() : os.cpus()[0]?.model || "unknown";
	} catch { return os.cpus()[0]?.model || "unknown"; }
}

function affinityCpu() {
	if (process.env.BENCH_CPU !== undefined) return Number(process.env.BENCH_CPU);
	if (process.platform !== "linux") return null;
	try {
		const out = run("taskset", ["-pc", String(process.pid)], { env: process.env });
		const part = out.split(":").pop().trim().split(",")[0];
		const first = part.split("-")[0];
		const n = Number(first);
		return Number.isInteger(n) ? n : null;
	} catch { return null; }
}

function pinPrefix(cpu) {
	if (cpu === null) return { cmd: null, args: [] };
	return { cmd: "taskset", args: ["-c", String(cpu)] };
}

function spawnPinned(cpu, cmd, cargs, opts = {}) {
	const pin = pinPrefix(cpu);
	if (pin.cmd) return run(pin.cmd, [...pin.args, cmd, ...cargs], opts);
	return run(cmd, cargs, opts);
}

function prepareBase() {
	const base = path.join(BUILD, "base");
	fs.rmSync(base, { recursive: true, force: true });
	fs.mkdirSync(base, { recursive: true });
	const archive = spawnSync("git", ["archive", "HEAD"], { cwd: ROOT, maxBuffer: 512 * 1024 * 1024 });
	if (archive.status !== 0) throw new Error("git archive HEAD failed");
	const untar = spawnSync("tar", ["-x", "-C", base], { input: archive.stdout, maxBuffer: 64 * 1024 * 1024 });
	if (untar.status !== 0) throw new Error("tar extraction failed");
	// Native secp256k1 archive and wasm object are generated, git-ignored build
	// artifacts. Reuse the pinned copy from the working tree so the base build
	// links the same libsecp256k1 v0.8.0 object.
	const srcLib = path.join(ROOT, "lib", "crypto", "secp256k1", "lib");
	const dstLib = path.join(base, "lib", "crypto", "secp256k1", "lib");
	if (fs.existsSync(srcLib)) {
		fs.mkdirSync(path.dirname(dstLib), { recursive: true });
		fs.cpSync(srcLib, dstLib, { recursive: true, force: true });
		console.log("note: copied generated secp256k1 lib artifacts from working tree into build/compare/base");
	}
}

function writeOverlay(onazDir) {
	const replace = {};
	function walk(dir) {
		for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
			const full = path.join(dir, e.name);
			if (e.isDirectory()) walk(full);
			else if (e.name.endsWith("_test.odin")) replace[path.resolve(full)] = "";
		}
	}
	walk(onazDir);
	const out = path.join(BUILD, "odin_overlay.json");
	fs.writeFileSync(out, JSON.stringify({ Replace: replace }));
	return out;
}

function odinBuild(onazDir, overlay, extra, outName) {
	const out = path.join(BUILD, outName);
	// Benchmarks always build fresh: no -internal-cached.
	run("odin", ["build", "tools/bench_compare/odin", "-collection:onaz=" + onazDir, ...extra, "-out:" + out]);
	return out;
}

function odinMinimalBuild(onazDir, overlay, extra, outName) {
	const out = path.join(BUILD, outName);
	run("odin", ["build", "tools/bench_compare/odin/minimal", "-collection:onaz=" + onazDir, ...extra, "-out:" + out]);
	return out;
}

function ensureOx() {
	const oxBuild = path.join(BUILD, "ox");
	fs.mkdirSync(oxBuild, { recursive: true });
	for (const f of ["package.json", "package-lock.json"]) {
		fs.copyFileSync(path.join(TOOL, "ox", f), path.join(oxBuild, f));
	}
	const lock = fs.readFileSync(path.join(TOOL, "ox", "package-lock.json"), "utf8");
	const marker = path.join(oxBuild, ".npm-lock-sha");
	const installed = fs.existsSync(path.join(oxBuild, "node_modules", "ox", "package.json"));
	const sameLock = fs.existsSync(marker) && fs.readFileSync(marker, "utf8") === lock;
	if (!installed || !sameLock) {
		fs.rmSync(path.join(oxBuild, "node_modules"), { recursive: true, force: true });
		run("npm", ["ci", "--ignore-scripts", "--no-audit", "--no-fund"], {
			cwd: oxBuild,
			env: cleanEnv({
				npm_config_cache: path.join(BUILD, "npm-cache"),
				npm_config_userconfig: "/dev/null",
				npm_config_user_agent: "bench-compare/1.0",
				npm_config_update_notifier: "false",
				npm_config_fund: "false",
				npm_config_audit: "false",
				CI: "true",
			}),
		});
		fs.writeFileSync(marker, lock);
	}
	fs.cpSync(path.join(TOOL, "ox", "bench"), path.join(oxBuild, "bench"), { recursive: true, force: true });
	return oxBuild;
}

function cargoEnv(targetName, rustflags) {
	const env = cleanEnv({
		CARGO_HOME: path.join(BUILD, "cargo-home"),
		CARGO_TARGET_DIR: path.join(BUILD, targetName),
		CARGO_HTTP_USER_AGENT: "bench-compare/1.0",
		CARGO_TERM_PROGRESS_WHEN: "never",
		CARGO_TERM_COLOR: "never",
	});
	if (rustflags) env.RUSTFLAGS = rustflags;
	return env;
}

function cargoBuild(targetName, features, rustflags, bins) {
	const cargs = [
		"build", "--locked", "--release",
		"--manifest-path", path.join(TOOL, "alloy", "Cargo.toml"),
		"--no-default-features", "--features", features,
	];
	for (const b of bins) cargs.push("--bin", b);
	run("cargo", cargs, { env: cargoEnv(targetName, rustflags) });
}

function stripWasm(inPath, outPath) {
	const buf = fs.readFileSync(inPath);
	if (buf.length < 8 || buf.readUInt32LE(0) !== 0x6d736100) throw new Error("not a wasm file: " + inPath);
	const chunks = [buf.subarray(0, 8)];
	let pos = 8;
	while (pos < buf.length) {
		const start = pos;
		const id = buf[pos++];
		let size = 0, shift = 0, b;
		do {
			b = buf[pos++];
			size |= (b & 0x7f) << shift;
			shift += 7;
		} while (b & 0x80);
		pos += size;
		if (id !== 0) chunks.push(buf.subarray(start, pos));
	}
	fs.writeFileSync(outPath, Buffer.concat(chunks));
	return fs.statSync(outPath).size;
}
function strippedCopy(inPath, outPath) {
	fs.copyFileSync(inPath, outPath);
	run("strip", ["--strip-all", outPath]);
	return fs.statSync(outPath).size;
}

function parseOdinRows(out) {
	const rows = {};
	for (const line of out.split("\n")) {
		if (line.startsWith("@@ODIN_ROW ")) {
			const r = JSON.parse(line.slice(11));
			rows[r.id] = r;
		}
	}
	return rows;
}

function parseAlloyRows(out) {
	for (const line of out.split("\n")) {
		if (line.startsWith("@@ALLOY ")) {
			return JSON.parse(line.slice(8)).rows;
		}
	}
	throw new Error("alloy produced no result line");
}

function parseNodeOut(out) {
	let ox = null;
	const wasm = parseOdinRows(out);
	for (const line of out.split("\n")) {
		if (line.startsWith("@@NODE ")) ox = JSON.parse(line.slice(7)).ox.rows;
	}
	if (!ox) throw new Error("node produced no @@NODE line");
	if (Object.keys(wasm).length === 0) throw new Error("node produced no @@ODIN_ROW lines");
	return { ox, wasm };
}

const STAT_ROWS = [
	"keccak_32", "keccak_68", "keccak_4096",
	"address_parse_lower", "address_parse_checksum", "address_checksum_write",
	"u256_dec_read", "u256_hex_read", "u256_dec_write", "u256_hex_write",
	"erc20_encode_static", "erc20_encode_generated", "erc20_encode_dynamic",
	"erc20_decode_static", "erc20_decode_direct", "erc20_decode_dynamic",
	"tuple_array_encode", "tuple_array_decode",
	"tx1559_encode", "tx1559_decode", "tx1559_hash", "tx7702_encode",
	"eip712_permit_hash", "eip712_mail_hash",
	"secp256k1_sign", "secp256k1_recover",
	"rpc_logs_1", "rpc_logs_1000", "rpc_logs_4000", "rpc_receipt", "rpc_block",
	"rpc_get_balance_request", "userop_v08_hash",
];

function median(arr) {
	const a = arr.filter((x) => typeof x === "number" && Number.isFinite(x)).sort((x, y) => x - y);
	if (a.length === 0) return null;
	const m = Math.floor(a.length / 2);
	return a.length % 2 ? a[m] : (a[m - 1] + a[m]) / 2;
}

function fmtNum(v, digits = 1) {
	if (v === null || v === undefined) return "n/a";
	if (Math.abs(v) >= 100000) return v.toFixed(0);
	return v.toFixed(digits);
}

function main() {
	if (args.prepareBase) prepareBase();
	const onazDir = path.resolve(ROOT, args.onaz);
	if (!fs.existsSync(onazDir)) {
		console.error("onaz lib dir does not exist: " + onazDir);
		process.exit(2);
	}
	const load = os.loadavg();
	const cpu = affinityCpu();
	const meta = {
		date: new Date().toISOString(),
		cpu_model: cpuModel(),
		cpu_count: os.cpus().length,
		pinned_cpu: cpu,
		load1: load[0],
		loadavg: load,
		node: toolVersion("node", ["--version"]),
		npm: toolVersion("npm", ["--version"]),
		odin: toolVersion("odin", ["version"]),
		rustc: toolVersion("rustc", ["--version"]),
		cargo: toolVersion("cargo", ["--version"]),
		bun: toolVersion("bun", ["--version"]),
		alloy: "2.9.1",
		ox: "1.10.7",
		onaz: path.relative(ROOT, onazDir) || ".",
		rounds: args.rounds,
		backends: {
			odin: "libsecp256k1 v0.8.0 (C); Odin core:crypto/legacy/keccak",
			"alloy-default": "k256 crate; RustCrypto sha3 Keccak",
			"alloy-fast": "secp256k1 crate (libsecp256k1); asm-keccak (keccak-asm)",
			ox: "@noble/curves secp256k1; @noble/hashes keccak",
			wasm: "libsecp256k1 v0.8.0 wasm object; Odin keccak under V8",
		},
	};
	console.log(`host: ${meta.cpu_model} (${meta.cpu_count} logical CPUs), pinned CPU: ${cpu === null ? "not pinned" : cpu}`);
	console.log(`versions: odin ${meta.odin}; rustc ${meta.rustc}; node ${meta.node}; bun ${meta.bun}; alloy ${meta.alloy}; ox ${meta.ox}`);
	console.log(`loadavg: ${load.map((x) => x.toFixed(2)).join(" ")}`);
	if (load[0] > 1) console.log(`WARNING: load average ${load[0].toFixed(2)} is over 1; timings are noisy on this shared host.`);
	console.log("crypto backends: " + Object.entries(meta.backends).map(([k, v]) => `${k}: ${v}`).join("; "));

	const overlay = writeOverlay(onazDir);
	const oxBuild = ensureOx();
	let odinBin, odinNativeBin, odinWasm, odinVerifyWasm, odinMinNative, odinMinWasm;
	let bundlePath = path.join(BUILD, "ox-minimal.bundle.mjs");
	let alloyDefault, alloyFast, alloyNative, rustMinimal;
	if (!args.skipBuild) {
		console.log("building Odin native baseline, native-CPU, wasm timing/verify and minimal binaries...");
		const baseFlags = ["-o:speed", "-lto:thin", "-min-link-libs"];
		odinBin = odinBuild(onazDir, overlay, baseFlags, "odin-bench");
		odinNativeBin = odinBuild(onazDir, overlay, [...baseFlags, "-microarch:native"], "odin-bench-native");
		odinWasm = odinBuild(onazDir, overlay, [...baseFlags, "-target:js_wasm32", "-overlay:" + overlay], "odin-bench.wasm");
		odinVerifyWasm = odinBuild(onazDir, overlay, [...baseFlags, "-target:js_wasm32", "-overlay:" + overlay, "-define:VERIFY_ONLY=true"], "odin-verify.wasm");
		odinMinNative = odinMinimalBuild(onazDir, overlay, baseFlags, "odin-minimal");
		odinMinWasm = odinMinimalBuild(onazDir, overlay, [...baseFlags, "-target:js_wasm32", "-overlay:" + overlay], "odin-minimal.wasm");
		console.log("building Rust Alloy default (baseline + minimal), fast (baseline), and native-CPU baseline...");
		cargoBuild("alloy-target-default", "default_column", null, ["bench_compare_alloy", "minimal"]);
		cargoBuild("alloy-target-fast", "fast", null, ["bench_compare_alloy"]);
		cargoBuild("alloy-target-default-native", "default_column", "-C target-cpu=native", ["bench_compare_alloy"]);
		console.log("building Ox minimal bundle with bun...");
		run("bun", ["build", "bench/minimal.mjs", "--target=node", "--minify", "--outfile=" + bundlePath], { cwd: oxBuild });
	} else {
		odinBin = path.join(BUILD, "odin-bench");
		odinNativeBin = path.join(BUILD, "odin-bench-native");
		odinWasm = path.join(BUILD, "odin-bench.wasm");
		odinVerifyWasm = path.join(BUILD, "odin-verify.wasm");
		odinMinNative = path.join(BUILD, "odin-minimal");
		odinMinWasm = path.join(BUILD, "odin-minimal.wasm");
	}
	alloyDefault = path.join(BUILD, "alloy-target-default", "release", "bench_compare_alloy");
	alloyFast = path.join(BUILD, "alloy-target-fast", "release", "bench_compare_alloy");
	alloyNative = path.join(BUILD, "alloy-target-default-native", "release", "bench_compare_alloy");
	rustMinimal = path.join(BUILD, "alloy-target-default", "release", "minimal");

	// Verify all implementations agree on every offered row before timing.
	console.log("verifying identical results across implementations...");
	const odinVerify = parseOdinRows(spawnPinned(cpu, odinBin, ["--verify-only"]));
	const alloyDefaultVerify = parseAlloyRows(spawnPinned(cpu, alloyDefault, ["--verify-only"]));
	const alloyFastVerify = parseAlloyRows(spawnPinned(cpu, alloyFast, ["--verify-only"]));
	const nodeVerifyOut = spawnPinned(cpu, "node", [
		"--expose-gc", path.join(oxBuild, "bench", "run.mjs"), "--verify-only",
		"--wasm=" + odinVerifyWasm, "--fixtures=" + FIXTURES,
	]);
	const nodeVerify = parseNodeOut(nodeVerifyOut);
	const verifyImpls = {
		odin: odinVerify,
		"alloy-default": alloyDefaultVerify,
		"alloy-fast": alloyFastVerify,
		ox: nodeVerify.ox,
		wasm: nodeVerify.wasm,
	};
	let checked = 0;
	let mismatch = false;
	for (const id of STAT_ROWS) {
		const seen = new Map();
		for (const [impl, rows] of Object.entries(verifyImpls)) {
			const row = rows[id];
			if (!row || row.na) {
				if (!row && impl !== "ox") {
					console.error(`MISSING row ${id} in ${impl}`);
					mismatch = true;
				}
				continue;
			}
			const cs = typeof row === "string" ? row : row.checksum;
			if (!seen.has(cs)) seen.set(cs, []);
			seen.get(cs).push(impl);
		}
		checked += seen.size > 0 ? 1 : 0;
		if (seen.size > 1) {
			mismatch = true;
			console.error(`MISMATCH row ${id}:`);
			for (const [cs, impls] of seen) console.error(`  ${cs}: ${impls.join(", ")}`);
		}
	}
	if (mismatch) {
		console.error("verification failed; stopping before timing.");
		process.exit(1);
	}
	console.log(`verify ok: ${checked} rows matched across odin, alloy-default, alloy-fast, ox, wasm (alloy n/a: userop_v08_hash)`);

	const nodeBenchArgs = [
		"--expose-gc", path.join(oxBuild, "bench", "run.mjs"),
		"--wasm=" + odinWasm, "--fixtures=" + FIXTURES,
	];
	const targets = [
		{ name: "odin", fetch: () => ({ odin: parseOdinRows(spawnPinned(cpu, odinBin, [])) }) },
		{ name: "odin-native", fetch: () => ({ "odin-native": parseOdinRows(spawnPinned(cpu, odinNativeBin, [])) }) },
		{ name: "alloy-default", fetch: () => ({ "alloy-default": parseAlloyRows(spawnPinned(cpu, alloyDefault, [])) }) },
		{ name: "alloy-fast", fetch: () => ({ "alloy-fast": parseAlloyRows(spawnPinned(cpu, alloyFast, [])) }) },
		{ name: "alloy-default-native", fetch: () => ({ "alloy-default-native": parseAlloyRows(spawnPinned(cpu, alloyNative, [])) }) },
		{ name: "node", fetch: () => parseNodeOut(spawnPinned(cpu, "node", nodeBenchArgs)) },
	];
	const columns = ["odin", "alloy-default", "alloy-fast", "ox", "wasm", "odin-native", "alloy-default-native"];
	const samples = {};
	for (const c of columns) {
		samples[c] = {};
		for (const id of STAT_ROWS) samples[c][id] = { ns: [], cpu: [], allocs: [], bytes: [], peak: [] };
	}
	for (let round = 0; round < args.rounds; round++) {
		process.stderr.write(`round ${round + 1}/${args.rounds}\r`);
		for (let k = 0; k < targets.length; k++) {
			const t = targets[(round + k) % targets.length];
			const got = t.fetch();
			for (const [col, rows] of Object.entries(got)) {
				for (const id of STAT_ROWS) {
					const r = rows[id];
					if (!r || r.na) continue;
					samples[col][id].ns.push(r.ns);
					if (typeof r.cpu_ns === "number") samples[col][id].cpu.push(r.cpu_ns);
					if (typeof r.allocs === "number") samples[col][id].allocs.push(r.allocs);
					if (typeof r.bytes === "number") samples[col][id].bytes.push(r.bytes);
					if (typeof r.peak === "number") samples[col][id].peak.push(r.peak);
				}
			}
		}
	}
	process.stderr.write("\n");
	const stats = {};
	for (const c of columns) {
		stats[c] = {};
		for (const id of STAT_ROWS) {
			const s = samples[c][id];
			if (s.ns.length === 0) {
				stats[c][id] = { na: true };
				continue;
			}
			stats[c][id] = {
				nsMed: median(s.ns),
				nsMin: Math.min(...s.ns),
				cpuMed: median(s.cpu),
				allocsMed: median(s.allocs),
				bytesMed: median(s.bytes),
				peakMed: median(s.peak),
				n: s.ns.length,
			};
		}
	}

	function printTable(title, cols) {
		console.log(`\n${title}`);
		console.log("| Row | Impl | Time ns/op median [min] | CPU ns/op median | Allocs/op | Bytes/op | Peak bytes |");
		console.log("| --- | --- | ---: | ---: | ---: | ---: | ---: |");
		for (const id of STAT_ROWS) {
			for (const c of cols) {
				const v = stats[c][id];
				if (v.na) {
					console.log(`| ${id} | ${c} | n/a | n/a | n/a | n/a | n/a |`);
					continue;
				}
				const time = `${fmtNum(v.nsMed, 1)} [${fmtNum(v.nsMin, 1)}]`;
				const cpuS = fmtNum(v.cpuMed, 1);
				const allocS = c === "ox" ? "n/a (JS)" : fmtNum(v.allocsMed, 2);
				const bytesS = c === "ox" ? "n/a (JS)" : fmtNum(v.bytesMed, 1);
				const peakS = c === "ox" ? `~${fmtNum(v.peakMed, 0)} (heapUsed)` : fmtNum(v.peakMed, 0);
				console.log(`| ${id} | ${c} | ${time} | ${cpuS} | ${allocS} | ${bytesS} | ${peakS} |`);
			}
		}
	}

	printTable("Baseline CPU builds (median and minimum over " + args.rounds + " interleaved rounds; allocs/bytes per op)", ["odin", "alloy-default", "alloy-fast", "ox", "wasm"]);
	printTable("Native-CPU builds (separate from baseline)", ["odin-native", "alloy-default-native"]);

	const losses = [];
	for (const id of STAT_ROWS) {
		const o = stats.odin[id];
		if (!o || o.na) continue;
		let best = null;
		for (const c of ["alloy-default", "alloy-fast", "ox"]) {
			const v = stats[c][id];
			if (v.na || v.nsMed === null) continue;
			if (!best || v.nsMed < best.ns) best = { name: c, ns: v.nsMed };
		}
		if (best) losses.push({ row: id, ratio: o.nsMed / best.ns, odin: o.nsMed, best: best.name, bestNs: best.ns });
	}
	losses.sort((a, b) => b.ratio - a.ratio);
	console.log("\nRows where Odin native baseline is slower than the fastest competitor (ratio Odin / fastest, largest first):");
	for (const l of losses) {
		if (l.ratio <= 1) break;
		console.log(`- ${l.row}: ${l.ratio.toFixed(2)}x (odin ${fmtNum(l.odin, 1)} ns vs ${l.best} ${fmtNum(l.bestNs, 1)} ns)`);
	}
	const wasmLosses = [];
	for (const id of STAT_ROWS) {
		const w = stats.wasm[id], o = stats.ox[id];
		if (w.na || o.na) continue;
		if (w.nsMed > o.nsMed) wasmLosses.push({ row: id, ratio: w.nsMed / o.nsMed, wasm: w.nsMed, ox: o.nsMed });
	}
	wasmLosses.sort((a, b) => b.ratio - a.ratio);
	console.log("\nRows where Odin WASM is slower than Ox (browser comparison, ratio WASM / Ox):");
	for (const l of wasmLosses.slice(0, 12)) {
		console.log(`- ${l.row}: ${l.ratio.toFixed(2)}x (wasm ${fmtNum(l.wasm, 1)} ns vs ox ${fmtNum(l.ox, 1)} ns)`);
	}

	// Binary sizes of the minimal sign-and-encode-transfer program.
	console.log("\nMinimal \"sign and encode a transfer\" binary sizes (stripped):");
	const sizes = {};
	if (fs.existsSync(odinMinNative)) sizes["odin native stripped"] = strippedCopy(odinMinNative, path.join(BUILD, "odin-minimal.stripped"));
	if (fs.existsSync(odinMinWasm)) sizes["odin wasm stripped (custom sections removed)"] = stripWasm(odinMinWasm, path.join(BUILD, "odin-minimal.stripped.wasm"));
	if (fs.existsSync(rustMinimal)) sizes["Rust Alloy default native stripped"] = strippedCopy(rustMinimal, path.join(BUILD, "rust-minimal.stripped"));
	if (fs.existsSync(bundlePath)) sizes["Ox bundled JS (bun --minify)"] = fs.statSync(bundlePath).size;
	for (const [k, v] of Object.entries(sizes)) console.log(`- ${k}: ${v} bytes (${(v / 1024).toFixed(1)} KiB)`);

	fs.writeFileSync(path.join(BUILD, "results.json"), JSON.stringify({ meta, stats, losses, wasmLosses, sizes }, null, 2));
	console.log("\nsaved " + path.relative(ROOT, path.join(BUILD, "results.json")));
}

try {
	main();
} catch (err) {
	console.error(err && err.stack ? err.stack : err);
	process.exit(1);
}
