'use strict';

// Competitor mode for tools/bench_njson/run.cjs: njson against sonic-rs and yyjson.
// External sources/builds live only under build/bench_njson/competitors/.

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');
const { pairedCI, classify } = require('./bench_metrics.cjs');

const ROOT = path.resolve(__dirname, '../..');
const BUILD_DIR = path.join(ROOT, 'build', 'bench_njson');
const DATA_DIR = path.join(BUILD_DIR, 'data');
const COMP_DIR = path.join(BUILD_DIR, 'competitors');
const TEMPLATE_DIR = path.join(__dirname, 'competitors');
const BIN_DIR = path.join(COMP_DIR, 'bin');
const CPU = Number(process.env.BENCH_NJSON_CPU ?? 1);
const RUNS = 5;
const LOAD_LIMIT = 1.5;

const CORE_ROWS = [
	'dom_parse/twitter', 'dom_parse/citm_catalog', 'dom_parse/canada',
	'dom_parse/gsoc-2018', 'dom_parse/book', 'dom_parse/bench_config',
	'dom_write/twitter', 'dom_write/citm_catalog', 'dom_write/canada',
	'dom_write/gsoc-2018', 'dom_write/book', 'dom_write/bench_config',
	'skip_scan/twitter', 'get_field/nested_config', 'many_small_docs',
];
const USER_ROWS = [];
for (const s of ['bench_config', 'nested_config', 'flat_1000']) {
	USER_ROWS.push(`unmarshal/owned/${s}`);
}
for (const s of ['bench_config', 'nested_config', 'flat_1000']) {
	USER_ROWS.push(`unmarshal/owned_unchecked/${s}`);
}
for (const s of ['bench_config', 'nested_config', 'flat_1000']) {
	USER_ROWS.push(`unmarshal/borrowed/${s}`);
}
for (const s of ['bench_config', 'nested_config', 'flat_1000']) {
	USER_ROWS.push(`unmarshal/borrowed_unchecked/${s}`);
}
for (const s of ['bench_config', 'nested_config', 'flat_1000']) {
	USER_ROWS.push(`marshal/${s}`);
}
const ALL_ROWS = [...CORE_ROWS, ...USER_ROWS];

const YYJSON_VERSION = '0.13.0';
const SONIC_VERSION = '0.5.12';

function sha256(data) {
	return crypto.createHash('sha256').update(data).digest('hex');
}
function sha256File(file) {
	return sha256(fs.readFileSync(file));
}
function walkFiles(dir, out) {
	if (!fs.existsSync(dir)) return;
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) walkFiles(full, out);
		else if (entry.isFile()) out.push(full);
	}
}
function readLoad() {
	try {
		const parts = fs.readFileSync('/proc/loadavg', 'utf8').trim().split(/\s+/);
		return { avg: Number(parts[0]), text: parts.slice(0, 3).join(' ') };
	} catch {
		const load = require('node:os').loadavg();
		return { avg: load[0], text: load.slice(0, 3).map((v) => v.toFixed(2)).join(' ') };
	}
}
function readGovernor() {
	for (const cpu of [CPU, 0]) {
		try {
			return fs.readFileSync(`/sys/devices/system/cpu/cpu${cpu}/cpufreq/scaling_governor`, 'utf8').trim();
		} catch {
			// try the next CPU
		}
	}
	return 'unavailable';
}

function ensureDirs() {
	for (const dir of [COMP_DIR, BIN_DIR, path.join(COMP_DIR, 'src', 'odin'), path.join(COMP_DIR, 'sonic_bench', 'src')]) {
		fs.mkdirSync(dir, { recursive: true });
	}
}

function ensureYyjson() {
	const dir = path.join(COMP_DIR, `yyjson-${YYJSON_VERSION}`);
	if (fs.existsSync(path.join(dir, 'src', 'yyjson.c'))) return dir;
	const tar = path.join(COMP_DIR, `yyjson-${YYJSON_VERSION}.tar.gz`);
	if (!fs.existsSync(tar)) {
		const url = `https://github.com/ibireme/yyjson/archive/refs/tags/${YYJSON_VERSION}.tar.gz`;
		const res = spawnSync('curl', ['-fsSL', '-o', tar, url], { encoding: 'utf8' });
		if (res.status !== 0) throw new Error(`yyjson download failed: ${(res.stderr || '').trim()}`);
	}
	const res = spawnSync('tar', ['-xzf', tar, '-C', COMP_DIR], { encoding: 'utf8' });
	if (res.status !== 0) throw new Error(`yyjson extract failed: ${(res.stderr || '').trim()}`);
	if (!fs.existsSync(path.join(dir, 'src', 'yyjson.c'))) {
		throw new Error(`yyjson ${YYJSON_VERSION} source missing after extract`);
	}
	return dir;
}

function writeSmallDocs() {
	const file = path.join(COMP_DIR, 'small_docs.jsonl');
	if (fs.existsSync(file)) return file;
	const lines = [];
	for (let i = 0; i < 1024; i += 1) {
		lines.push(`{"id":${i},"name":"item_${String(i).padStart(4, '0')}","ok":${i % 2 === 0 ? 'true' : 'false'}}`);
	}
	fs.writeFileSync(file, `${lines.join('\n')}\n`);
	return file;
}

function ensureOdinWorker(srcDir) {
	const src = path.join(COMP_DIR, 'src', 'odin', 'main.odin');
	const odinParts = ['odin_worker_part1.odin.tmpl', 'odin_worker_part2.odin.tmpl']
		.map((name) => fs.readFileSync(path.join(TEMPLATE_DIR, name), 'utf8'));
	fs.writeFileSync(src, odinParts.join(''));
	const hash = crypto.createHash('sha256');
	hash.update(fs.readFileSync(src));
	const files = [];
	for (const sub of ['lib/encoding/njson', 'lib/encoding/codec']) walkFiles(path.join(srcDir, sub), files);
	files.sort();
	for (const f of files) {
		hash.update(path.relative(srcDir, f));
		hash.update(fs.readFileSync(f));
	}
	const key = hash.digest('hex').slice(0, 16);
	const cacheDir = path.join(BUILD_DIR, 'cache');
	fs.mkdirSync(cacheDir, { recursive: true });
	const cached = path.join(cacheDir, `comp-odin-${key}.bin`);
	const out = path.join(BIN_DIR, 'njson-native');
	if (!fs.existsSync(cached)) {
		const tmp = `${cached}.tmp-${process.pid}`;
		// Benchmarks always build fresh: no -internal-cached.
		const res = spawnSync('odin', [
			'build', path.dirname(src),
			`-collection:onaz=${path.join(srcDir, 'lib')}`,
			'-o:speed', '-microarch:native',
			`-out:${tmp}`,
		], { cwd: ROOT, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
		if (res.status !== 0) {
			fs.rmSync(tmp, { force: true });
			throw new Error(`odin competitor worker build failed:\n${res.stdout}\n${res.stderr}`);
		}
		fs.renameSync(tmp, cached);
	}
	fs.copyFileSync(cached, out);
	return out;
}

function ensureSonicCrate(version) {
	const crate = path.join(COMP_DIR, 'sonic_bench');
	fs.mkdirSync(path.join(crate, 'src'), { recursive: true });
	const cargoToml = `[package]
name = "sonic_worker"
version = "0.1.0"
edition = "2021"

[dependencies]
sonic-rs = "=${version}"
serde = { version = "1", features = ["derive"] }

[profile.release]
opt-level = 3
lto = "fat"
codegen-units = 1
panic = "abort"
`;
	fs.writeFileSync(path.join(crate, 'Cargo.toml'), cargoToml);
	fs.copyFileSync(
		path.join(TEMPLATE_DIR, 'sonic_worker.rs.tmpl'),
		path.join(crate, 'src', 'main.rs'),
	);
	const cargoHome = path.join(COMP_DIR, 'cargo-home');
	fs.mkdirSync(cargoHome, { recursive: true });
	const env = { ...process.env, CARGO_HOME: cargoHome };
	for (const [name, flags] of [['native', '-C target-cpu=native'], ['portable', '']]) {
		const targetDir = path.join(COMP_DIR, `target-${name}`);
		const res = spawnSync('cargo', [
			'build', '--release', '--manifest-path', path.join(crate, 'Cargo.toml'),
			'--target-dir', targetDir,
		], {
			cwd: COMP_DIR,
			env: { ...env, RUSTFLAGS: flags },
			encoding: 'utf8',
			maxBuffer: 32 * 1024 * 1024,
		});
		if (res.status !== 0) {
			throw new Error(`cargo build sonic-rs ${name} failed:\n${res.stdout}\n${res.stderr}`);
		}
		fs.copyFileSync(
			path.join(targetDir, 'release', 'sonic_worker'),
			path.join(BIN_DIR, `sonic-${name}`),
		);
	}
	return {
		native: path.join(BIN_DIR, 'sonic-native'),
		portable: path.join(BIN_DIR, 'sonic-portable'),
	};
}

function ensureYyjsonWorker(yyjsonDir) {
	const src = path.join(COMP_DIR, 'src', 'yyjson_worker.c');
	fs.copyFileSync(path.join(TEMPLATE_DIR, 'yyjson_worker.c.tmpl'), src);
	const out = path.join(BIN_DIR, 'yyjson-native');
	const srcHash = sha256File(src).slice(0, 16);
	const stamp = path.join(COMP_DIR, `.yyjson-${srcHash}.stamp`);
	if (!fs.existsSync(out) || !fs.existsSync(stamp) || fs.readFileSync(stamp, 'utf8') !== `${YYJSON_VERSION}\n`) {
		const res = spawnSync('cc', [
			'-O3', '-march=native', '-DNDEBUG',
			'-I', path.join(yyjsonDir, 'src'),
			src, path.join(yyjsonDir, 'src', 'yyjson.c'),
			'-o', out,
		], { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 });
		if (res.status !== 0) throw new Error(`yyjson worker build failed:\n${res.stderr}`);
		fs.writeFileSync(stamp, `${YYJSON_VERSION}\n`);
	}
	return out;
}

function parseResultLines(stdout) {
	const rows = new Map();
	for (const line of stdout.split(/\r?\n/)) {
		if (!line.startsWith('RESULT\t')) continue;
		const parts = line.split('\t');
		rows.set(parts[1], {
			bytes: Number(parts[2]),
			ns: Number(parts[3]),
			peak: Number(parts[4]),
			faults: Number(parts[5]),
			check: parts[6] || '',
		});
	}
	return rows;
}

function runWorker(bin, smallFile, pin, extraArgs = []) {
	const args = [`--data=${DATA_DIR}`, `--small=${smallFile}`, ...extraArgs];
	const res = pin
		? spawnSync('taskset', ['-c', String(CPU), bin, ...args], { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 })
		: spawnSync(bin, args, { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
	if (res.status !== 0) {
		throw new Error(`competitor worker failed (${bin}): ${(res.stderr || '').trim()}`);
	}
	return parseResultLines(res.stdout);
}

function median(values) {
	const s = [...values].sort((a, b) => a - b);
	const mid = Math.floor(s.length / 2);
	return s.length % 2 ? s[mid] : (s[mid - 1] + s[mid]) / 2;
}

function fmtNs(v, digits = 1) {
	if (!Number.isFinite(v)) return 'n/a';
	return v.toFixed(digits);
}

function statsFor(values) {
	const min = Math.min(...values);
	const max = Math.max(...values);
	return { min, max, spread: max - min, median: median(values) };
}

function printRowTable(title, rows, samples, peaks, faults, checks, bytesByRow, impls) {
	console.log(`\n=== ${title} (min/median ns per op, spread=max-min, peak bytes, minor faults) ===`);
	console.log(
		`${'row'.padEnd(42)} ${'implementation'.padEnd(26)} ${'min ns'.padStart(10)} ` +
		`${'median ns'.padStart(10)} ${'spread'.padStart(10)} ${'MB/s'.padStart(8)} ` +
		`${'peak B'.padStart(10)} ${'flt'.padStart(5)}  check`,
	);
	for (const row of rows) {
		const bytes = bytesByRow.get(row);
		for (const impl of impls) {
			const values = samples.get(row)?.get(impl.key);
			const peak = peaks.get(row)?.get(impl.key);
			const fault = faults.get(row)?.get(impl.key);
			const check = checks.get(row)?.get(impl.key);
			const isyy = impl.key === 'yyjson' && row === 'get_field/nested_config';
			const label = (isyy ? 'yyjson (needs full parse)' : impl.label).padEnd(26);
			if (!values || values.length === 0) {
				console.log(`${row.padEnd(42)} ${label} ${'n/a'.padStart(10)} ${'n/a'.padStart(10)} ${'n/a'.padStart(10)} ${'n/a'.padStart(8)} ${'n/a'.padStart(10)} ${'n/a'.padStart(5)}  n/a`);
				continue;
			}
			const st = statsFor(values);
			const mbps = bytes && st.median > 0 ? (bytes * 1000) / st.median : NaN;
			console.log(
				`${row.padEnd(42)} ${label} ${fmtNs(st.min).padStart(10)} ${fmtNs(st.median).padStart(10)} ` +
				`${fmtNs(st.spread).padStart(10)} ${(Number.isFinite(mbps) ? mbps.toFixed(1) : 'n/a').padStart(8)} ` +
				`${String(peak).padStart(10)} ${String(fault).padStart(5)}  ${check || 'n/a'}`,
			);
		}
	}
}

// Compares the main heap njson column with every rival round by round (99% paired interval).
// A win must be proven against all rivals; one proven loss makes the row a loss.
function printVerdict(samples) {
	const groups = { loses: [], 'not proven': [], same: [], wins: [] };
	for (const row of ALL_ROWS) {
		const rowSamples = samples.get(row);
		if (!rowSamples || !rowSamples.has('njson')) continue;
		const rivals = ['sonic_native', 'sonic_portable', 'yyjson']
			.filter((key) => (rowSamples.get(key) || []).length > 0)
			.map((key) => {
				const ci = pairedCI(rowSamples.get(key), rowSamples.get('njson'));
				return { key, ci, verdict: classify(ci) };
			});
		if (!rivals.length) continue;
		let group = 'not proven';
		if (rivals.some((r) => r.verdict === 'slower')) group = 'loses';
		else if (rivals.every((r) => r.verdict === 'faster')) group = 'wins';
		else if (rivals.every((r) => r.verdict === 'faster' || r.verdict === 'same')) group = 'same';
		const worst = rivals.reduce((a, b) => (b.ci.mean > a.ci.mean ? b : a));
		groups[group].push({ row, worst });
	}
	console.log('\nnjson (heap) against its strongest rival per row, time difference with 99% interval:');
	for (const [group, rows] of Object.entries(groups)) {
		rows.sort((a, b) => b.worst.ci.mean - a.worst.ci.mean);
		for (const { row, worst } of rows) {
			const pct = (v) => `${v >= 0 ? '+' : ''}${v.toFixed(1)}%`;
			console.log(
				`  ${group.toUpperCase().padEnd(10)} ${row.padEnd(34)} ${pct(worst.ci.mean).padStart(8)} ` +
				`(${pct(worst.ci.lo)} to ${pct(worst.ci.hi)}) vs ${worst.key}`,
			);
		}
	}
	console.log(`Total: ${Object.entries(groups).map(([name, rows]) => `${name}=${rows.length}`).join(' ')}. "Not proven" is not a pass: repeat it on a quiet machine.`);
}

async function runCompetitors(opts, ctx) {
	const load = readLoad();
	console.log(`load average: ${load.text}`);
	console.log(`CPU governor: ${readGovernor()}`);
	console.log(`pinned CPU: ${CPU}`);
	if (load.avg > LOAD_LIMIT && !opts.allowNoisy) {
		console.log(`Refusing competitor run: load average ${load.text} > ${LOAD_LIMIT} (use --allow-noisy to override).`);
		return 2;
	}
	const record = ctx.record;
	const versions = record.competitors || {};
	if (versions.sonic_rs !== SONIC_VERSION || versions.yyjson !== YYJSON_VERSION) {
		throw new Error(
			`record.json competitors must pin sonic_rs=${SONIC_VERSION} and yyjson=${YYJSON_VERSION}`,
		);
	}
	console.log(`sonic-rs (crates.io, pinned): ${SONIC_VERSION}; yyjson (tag, pinned): ${YYJSON_VERSION}`);
	console.log('sources and build output: build/bench_njson/competitors/');

	ensureDirs();
	const njsonSource = ctx.resolveTree(opts.onaz || null, ROOT);
	console.log(`njson source: ${njsonSource.label}`);
	await ctx.ensurePublicData();
	const writer = ctx.buildBinary(njsonSource.dir, ctx.PROFILES[0], 'before', false);
	const writeRes = spawnSync(writer, [`--write-fixtures=${DATA_DIR}`], { encoding: 'utf8' });
	if (writeRes.status !== 0) throw new Error(`fixture generation failed: ${(writeRes.stderr || '').trim()}`);

	const smallFile = writeSmallDocs();
	const yyjsonDir = ensureYyjson();
	const njsonBin = ensureOdinWorker(njsonSource.dir);
	const sonicBins = await ensureSonicCrate(SONIC_VERSION);
	const yyjsonBin = ensureYyjsonWorker(yyjsonDir);
	const pin = process.platform === 'linux';
	const impls = [
		{ key: 'njson', label: 'njson (heap)', bin: njsonBin, args: ['--mode=heap'] },
		{ key: 'njson_arena', label: 'njson (arena)', bin: njsonBin, args: ['--mode=arena'] },
		{ key: 'sonic_native', label: 'sonic-rs native', bin: sonicBins.native },
		{ key: 'sonic_portable', label: 'sonic-rs portable', bin: sonicBins.portable },
		{ key: 'yyjson', label: 'yyjson (native)', bin: yyjsonBin },
	];

	const samples = new Map();
	const peaks = new Map();
	const faults = new Map();
	const checks = new Map();
	const bytesByRow = new Map();

	for (let round = 0; round < RUNS; round += 1) {
		const rotate = round % impls.length;
		const order = [];
		for (let i = 0; i < impls.length; i += 1) {
			const idx = (rotate + i) % impls.length;
			order.push(round % 2 === 0 ? impls[idx] : impls[impls.length - 1 - idx]);
		}
		for (const impl of order) {
			const results = runWorker(impl.bin, smallFile, pin, impl.args || []);
			for (const [row, data] of results) {
				if (!samples.has(row)) samples.set(row, new Map());
				if (!peaks.has(row)) peaks.set(row, new Map());
				if (!faults.has(row)) faults.set(row, new Map());
				if (!checks.has(row)) checks.set(row, new Map());
				const rowSamples = samples.get(row);
				if (!rowSamples.has(impl.key)) rowSamples.set(impl.key, []);
				rowSamples.get(impl.key).push(data.ns);
				const rowPeaks = peaks.get(row);
				if (!rowPeaks.has(impl.key)) rowPeaks.set(impl.key, 0);
				rowPeaks.set(impl.key, Math.max(rowPeaks.get(impl.key), data.peak));
				const rowFaults = faults.get(row);
				if (!rowFaults.has(impl.key)) rowFaults.set(impl.key, 0);
				rowFaults.set(impl.key, Math.max(rowFaults.get(impl.key), data.faults));
				checks.get(row).set(impl.key, data.check);
				bytesByRow.set(row, data.bytes);
			}
		}
	}

	// Validate that overlapping implementations produced equal checks.
	const checkErrors = [];
	for (const row of ALL_ROWS) {
		const rowChecks = checks.get(row);
		if (!rowChecks) continue;
		const values = new Set([...rowChecks.values()]);
		if (values.size > 1) {
			checkErrors.push(`${row}: ${[...rowChecks.entries()].map(([k, v]) => `${k}=${v}`).join(', ')}`);
		}
	}
	if (checkErrors.length) {
		console.log('\nRESULT CHECK MISMATCHES:');
		for (const e of checkErrors) console.log(`  ${e}`);
		return 1;
	}

	printVerdict(samples);

	printRowTable('CORE', CORE_ROWS, samples, peaks, faults, checks, bytesByRow, impls);
	printRowTable('USER API', USER_ROWS, samples, peaks, faults, checks, bytesByRow, impls);
	console.log(
		'\nNotes: sonic-rs native = RUSTFLAGS="-C target-cpu=native"; portable = empty RUSTFLAGS; ' +
		'both release opt-level=3, lto=fat, codegen-units=1. yyjson = cc -O3 -march=native -DNDEBUG. ' +
		'njson = -o:speed -microarch:native (main column heap with real frees; arena column mem.Arena over a pre-touched 64 MiB buffer, excluded from the verdict). DOM write timing reuses output buffers in all three; ' +
		'peak bytes are measured with fresh output allocation; flt is max minor faults around the warmed timed loop. Each get_field operation scans/parses its input; ' +
		'yyjson uses parse + pointer + free each call (marked needs full parse) and has no struct API. Rounds are rotated; ' +
		'verdicts use a 99% paired interval over the rounds; njson has no public struct destroy proc so the driver frees fields manually; *_unchecked skips UTF-8 validation in sonic-rs only.',
	);
	return checkErrors.length ? 1 : 0;
}

module.exports = { runCompetitors };
