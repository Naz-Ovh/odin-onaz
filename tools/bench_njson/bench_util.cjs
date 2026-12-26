/* Shared setup, fixtures and process helpers for tools/bench_njson. */
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn, spawnSync } = require('node:child_process');

const ROOT = path.resolve(__dirname, '../..');
const BUILD_DIR = path.join(ROOT, 'build', 'bench_njson');
const DATA_DIR = path.join(BUILD_DIR, 'data');
const COUNT_DATA_DIR = path.join(DATA_DIR, 'count');
const COUNT_REPS = 1;
const BIN_DIR = path.join(BUILD_DIR, 'bin');
const TREE_DIR = path.join(BUILD_DIR, 'trees');
const RECORD_FILE = path.join(__dirname, 'record.json');
const TOOL_DIR = __dirname;
const ODIN = process.env.ODIN || 'odin';

const MIN_PAIRS = 11;
const MAX_PAIRS = Math.max(MIN_PAIRS, Number(process.env.BENCH_NJSON_MAX_PAIRS ?? 31));
const SAME_WIDTH_PCT = 0.50;
const LOAD_LIMIT = 1.5;
const WARMUP_PAIRS = 1;
const CPU = Number(process.env.BENCH_NJSON_CPU ?? 1);
const T_CRIT_995 = [
	0, 63.657, 9.925, 5.841, 4.604, 4.032, 3.707, 3.499, 3.355, 3.250,
	3.169, 3.106, 3.055, 3.012, 2.977, 2.947, 2.921, 2.898, 2.878, 2.861,
	2.845, 2.831, 2.819, 2.807, 2.797, 2.787, 2.779, 2.771, 2.763, 2.756, 2.750,
];

const PROFILES = [
	{ name: 'native', flags: ['-o:speed', '-microarch:native'] },
	{ name: 'release', flags: ['-o:speed', '-lto:thin', '-min-link-libs'] },
];

const RECORD_SIZES = [
	['twitter.json', 466906],
	['citm_catalog.json', 500299],
	['canada.json', 2090234],
	['gsoc-2018.json', 3070045],
	['book.json', 367],
	['bench_config.json', 125378],
];

const PUBLIC_DATA = [
	{
		name: 'twitter.json',
		url: 'https://raw.githubusercontent.com/cloudwego/sonic-rs/c143c0e7138ae0fe1d4e1ecb928d0d42c108880d/benchmarks/benches/testdata/twitter.json',
		sha256: '584c28f40d3e00dd6aed43b80cec9f8df9e5c2c9967320f9c41c881fd02c4392',
	},
	{
		name: 'citm_catalog.json',
		url: 'https://raw.githubusercontent.com/cloudwego/sonic-rs/c143c0e7138ae0fe1d4e1ecb928d0d42c108880d/benchmarks/benches/testdata/citm_catalog.json',
		sha256: '831f4a8f271d6650d49b87c3af6b6adaaea122e563dd85fa03dc62b03c3ab7ef',
	},
	{
		name: 'canada.json',
		url: 'https://raw.githubusercontent.com/cloudwego/sonic-rs/c143c0e7138ae0fe1d4e1ecb928d0d42c108880d/benchmarks/benches/testdata/canada.json',
		sha256: 'bd4f364718711da4bca3c40ee737ef7f0eef3d3f9303067269581be73d65546d',
	},
	{
		name: 'gsoc-2018.json',
		url: 'https://raw.githubusercontent.com/cloudwego/sonic-rs/c143c0e7138ae0fe1d4e1ecb928d0d42c108880d/benchmarks/benches/testdata/gsoc-2018.json',
		sha256: '594d927f032552e7771d248fe554d55ebdcd80e08ce809deef82221aa82892c7',
	},
	{
		name: 'book.json',
		url: 'https://raw.githubusercontent.com/cloudwego/sonic-rs/c143c0e7138ae0fe1d4e1ecb928d0d42c108880d/benchmarks/benches/testdata/book.json',
		sha256: '479bd84036f232d5c7297e97bf94e07cc308238f8448b5b81e34092cf757c29f',
	},
];

const GENERATED_FIXTURES = [
	'bench_config.json',
	'nested_config.json',
	'nested_config_reversed.json',
	'flat_records.json',
	'map_10k.json',
	'escaped_strings.json',
	'tiny_32.json',
	'tiny_128.json',
	'tiny_512.json',
	'tiny_1024.json',
];

function usage() {
	console.log(
		'usage: node tools/bench_njson/run.cjs [--before=<repo dir or git ref>] ' +
		'[--after=<repo dir or git ref>] [--onaz=<dir or git ref>] [--allow-noisy] [--competitors]',
	);
}

function parseArgs(argv) {
	const opts = { before: null, after: null, onaz: null, allowNoisy: false, competitors: false, help: false };
	for (const arg of argv) {
		if (arg === '--allow-noisy') opts.allowNoisy = true;
		else if (arg === '--competitors') opts.competitors = true;
		else if (arg === '--help' || arg === '-h') opts.help = true;
		else if (arg.startsWith('--before=')) opts.before = arg.slice('--before='.length);
		else if (arg.startsWith('--after=')) opts.after = arg.slice('--after='.length);
		else if (arg.startsWith('--onaz=')) opts.onaz = arg.slice('--onaz='.length);
		else throw new Error(`unknown argument: ${arg}`);
	}
	return opts;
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
			return fs.readFileSync(
				`/sys/devices/system/cpu/cpu${cpu}/cpufreq/scaling_governor`, 'utf8',
			).trim();
		} catch {
			// try the next CPU or report unavailable
		}
	}
	return 'unavailable';
}

function printMachine() {
	const load = readLoad();
	const governor = readGovernor();
	console.log(`load average: ${load.text}`);
	console.log(`CPU governor: ${governor}`);
	console.log(`pinned CPU: ${CPU}`);
	return load;
}

function loadRecord() {
	const record = JSON.parse(fs.readFileSync(RECORD_FILE, 'utf8'));
	if (typeof record.reference_commit !== 'string' || !/^[0-9a-f]{40}$/.test(record.reference_commit)) {
		throw new Error('record.json must name a full 40-character reference_commit');
	}
	return record;
}

function sha256(buffer) {
	return crypto.createHash('sha256').update(buffer).digest('hex');
}

function sha256File(file) {
	return sha256(fs.readFileSync(file));
}

function git(args) {
	const res = spawnSync('git', ['-C', ROOT, ...args], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
	if (res.status !== 0) {
		throw new Error(`git ${args.join(' ')} failed: ${(res.stderr || '').trim()}`);
	}
	return res.stdout;
}

async function ensurePublicData() {
	fs.mkdirSync(DATA_DIR, { recursive: true });
	const status = [];
	for (const item of PUBLIC_DATA) {
		const dest = path.join(DATA_DIR, item.name);
		let ok = false;
		let action = 'missing';
		if (fs.existsSync(dest) && sha256File(dest) === item.sha256) {
			ok = true;
			action = 'cached';
		} else {
			try {
				const response = await fetch(item.url);
				if (!response.ok) throw new Error(`HTTP ${response.status}`);
				const body = Buffer.from(await response.arrayBuffer());
				const got = sha256(body);
				if (got !== item.sha256) throw new Error(`sha256 mismatch: got ${got}`);
				const tmp = `${dest}.tmp-${process.pid}`;
				fs.writeFileSync(tmp, body);
				fs.renameSync(tmp, dest);
				ok = true;
				action = 'fetched';
			} catch (error) {
				action = `unavailable (${error.message})`;
			}
		}
		status.push({
			name: item.name,
			ok,
			action,
			bytes: ok ? fs.statSync(dest).size : null,
		});
	}
	return status;
}

function resolveTree(spec, fallbackDir) {
	if (!spec) return { dir: fallbackDir, label: 'working tree' };
	const abs = path.resolve(ROOT, spec);
	if (fs.existsSync(abs) && fs.statSync(abs).isDirectory()) {
		return { dir: abs, label: `directory ${abs}` };
	}
	let commit;
	try {
		commit = git(['rev-parse', '--verify', `${spec}^{commit}`]).trim();
	} catch {
		throw new Error(`--before/--after value is neither a directory nor a git ref: ${spec}`);
	}
	const dest = path.join(TREE_DIR, commit);
	const libDir = path.join(dest, 'lib');
	if (!fs.existsSync(libDir)) {
		fs.rmSync(dest, { recursive: true, force: true });
		fs.mkdirSync(dest, { recursive: true });
		const tarPath = path.join(TREE_DIR, `${commit}.tar`);
		git(['archive', '--format=tar', '-o', tarPath, commit, 'lib']);
		const extract = spawnSync('tar', ['-xf', tarPath, '-C', dest], { encoding: 'utf8' });
		fs.rmSync(tarPath, { force: true });
		if (extract.status !== 0) {
			throw new Error(`tar extract failed: ${(extract.stderr || '').trim()}`);
		}
	}
	return { dir: dest, label: `git ${spec} (${commit})`, commit };
}

function binName(profile, side, shifted) {
	const prefix = shifted ? 'shift-' : '';
	const sidePart = side === 'before' ? 'before_' : 'after__';
	return path.join(BIN_DIR, `${prefix}${profile.name}-${sidePart}.bin`);
}

function walkFiles(dir, out) {
	if (!fs.existsSync(dir)) return;
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) walkFiles(full, out);
		else if (entry.isFile()) out.push(full);
	}
}

function buildCacheKey(srcDir, profile, side, shifted) {
	const hash = crypto.createHash('sha256');
	hash.update(`bench_njson build cache v1; profile=${profile.name}; flags=${profile.flags.join(' ')}; shifted=${shifted ? 1 : 0}; sideLength=${side.length}\n`);
	for (const name of ['main.odin', 'fixtures.odin']) {
		hash.update(name);
		hash.update(fs.readFileSync(path.join(TOOL_DIR, name)));
	}
	for (const sub of ['lib/encoding/njson', 'lib/encoding/codec']) {
		const files = [];
		walkFiles(path.join(srcDir, sub), files);
		files.sort();
		for (const file of files) {
			hash.update(path.relative(srcDir, file));
			hash.update(fs.readFileSync(file));
		}
	}
	return hash.digest('hex');
}

function buildBinary(srcDir, profile, side, shifted) {
	const out = binName(profile, side, shifted);
	fs.mkdirSync(BIN_DIR, { recursive: true });
	const cacheDir = path.join(BUILD_DIR, 'cache');
	fs.mkdirSync(cacheDir, { recursive: true });
	const cacheKey = buildCacheKey(srcDir, profile, side, shifted);
	const cached = path.join(cacheDir, `${cacheKey}.bin`);
	if (fs.existsSync(cached)) {
		fs.copyFileSync(cached, out);
		return out;
	}
	const toolDir = shifted ? prepareShiftedTool() : TOOL_DIR;
	const args = [
		'build', toolDir,
		`-collection:onaz=${path.join(srcDir, 'lib')}`,
		...profile.flags,
		`-out:${cached}.tmp-${process.pid}`,
	];
	if (shifted) args.push('-define:LAYOUT_SHIFT=1');
	// Benchmarks always build fresh: no -internal-cached.
	const res = spawnSync(ODIN, args, { cwd: ROOT, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
	if (res.status !== 0) {
		fs.rmSync(`${cached}.tmp-${process.pid}`, { force: true });
		throw new Error(`odin build ${profile.name} ${side}${shifted ? ' shifted' : ''} failed:\n${res.stdout}\n${res.stderr}`);
	}
	fs.renameSync(`${cached}.tmp-${process.pid}`, cached);
	fs.copyFileSync(cached, out);
	return out;
}

function prepareShiftedTool() {
	const dir = path.join(BUILD_DIR, 'shift_tool');
	fs.rmSync(dir, { recursive: true, force: true });
	fs.mkdirSync(dir, { recursive: true });
	for (const name of ['main.odin', 'fixtures.odin']) {
		fs.copyFileSync(path.join(TOOL_DIR, name), path.join(dir, name));
	}
	const lines = [
		'package main',
		'',
		'// Generated by run.cjs for the code-alignment confirmation build.',
		'@(export)',
		'layout_shift_anchor :: #force_no_inline proc(x: i32) -> i32 {',
		'\ty := x',
	];
	for (let i = 0; i < 800; i += 1) {
		lines.push(`\ty = y*3 + ${i + 1}`);
	}
	lines.push('\treturn y', '}', '');
	fs.writeFileSync(path.join(dir, 'a_layout_shift.odin'), lines.join('\n'));
	return dir;
}

function hasCommand(name, args = ['--version']) {
	const res = spawnSync(name, args, { encoding: 'utf8' });
	return res.status === 0;
}

let TASKSET_OK = false;
function initTaskset() {
	TASKSET_OK = process.platform === 'linux' && hasCommand('taskset');
}
function runProcess(binPath, extraArgs, captureOutput = true, dataDir = DATA_DIR) {
	const args = [`--data=${dataDir}`, ...extraArgs];
	if (TASKSET_OK) {
		return spawnSync('taskset', ['-c', String(CPU), binPath, ...args], {
			encoding: 'utf8',
			maxBuffer: captureOutput ? 32 * 1024 * 1024 : 0,
			stdio: captureOutput ? ['ignore', 'pipe', 'pipe'] : ['ignore', 'ignore', 'pipe'],
		});
	}
	return spawnSync(binPath, args, {
		encoding: 'utf8',
		maxBuffer: captureOutput ? 32 * 1024 * 1024 : 0,
		stdio: captureOutput ? ['ignore', 'pipe', 'pipe'] : ['ignore', 'ignore', 'pipe'],
	});
}

function parseLines(stdout, prefix) {
	const rows = new Map();
	for (const line of stdout.split(/\r?\n/)) {
		if (!line.startsWith(`${prefix}\t`)) continue;
		const parts = line.split('\t');
		if (prefix === 'RESULT') {
			rows.set(parts[1], { bytes: Number(parts[2]), ns: Number(parts[3]) });
		} else if (prefix === 'ALLOC') {
			rows.set(parts[1], { allocs: Number(parts[2]), peak: Number(parts[3]) });
		}
	}
	return rows;
}

function runTiming(binPath, row) {
	const args = [];
	if (row) args.push(`--row=${row}`);
	const res = runProcess(binPath, args);
	if (res.status !== 0) {
		throw new Error(`benchmark process failed (${binPath}): ${(res.stderr || '').trim()}`);
	}
	return parseLines(res.stdout, 'RESULT');
}

function runAlloc(binPath) {
	const res = runProcess(binPath, ['--alloc']);
	if (res.status !== 0) {
		throw new Error(`allocation probe failed (${binPath}): ${(res.stderr || '').trim()}`);
	}
	return parseLines(res.stdout, 'ALLOC');
}


module.exports = {
	fs,
	path,
	crypto,
	spawn,
	spawnSync,
	ROOT,
	BUILD_DIR,
	DATA_DIR,
	COUNT_DATA_DIR,
	COUNT_REPS,
	BIN_DIR,
	TREE_DIR,
	RECORD_FILE,
	TOOL_DIR,
	ODIN,
	MIN_PAIRS,
	MAX_PAIRS,
	SAME_WIDTH_PCT,
	LOAD_LIMIT,
	WARMUP_PAIRS,
	CPU,
	T_CRIT_995,
	PROFILES,
	RECORD_SIZES,
	PUBLIC_DATA,
	GENERATED_FIXTURES,
	usage,
	parseArgs,
	readLoad,
	readGovernor,
	printMachine,
	loadRecord,
	sha256,
	sha256File,
	git,
	ensurePublicData,
	resolveTree,
	binName,
	walkFiles,
	buildCacheKey,
	buildBinary,
	prepareShiftedTool,
	hasCommand,
	initTaskset,
	runProcess,
	parseLines,
	runTiming,
	runAlloc,
};
