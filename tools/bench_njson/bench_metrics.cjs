/* Paired timing, allocation and ptrace instruction metrics for tools/bench_njson. */
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn, spawnSync } = require('node:child_process');
const U = require('./bench_util.cjs');
const INSTR_RUNS = 3;
const {
	ROOT, BUILD_DIR, DATA_DIR, COUNT_DATA_DIR, COUNT_REPS, BIN_DIR, TOOL_DIR,
	MIN_PAIRS, MAX_PAIRS, SAME_WIDTH_PCT, WARMUP_PAIRS, CPU, T_CRIT_995, PROFILES,
	initTaskset, hasCommand, buildCacheKey, buildBinary, binName, sha256File,
	walkFiles, runTiming, runAlloc, runProcess,
} = U;
function mean(values) {
	return values.reduce((a, b) => a + b, 0) / values.length;
}

function median(values) {
	const sorted = [...values].sort((a, b) => a - b);
	const mid = Math.floor(sorted.length / 2);
	return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

function pairedCI(before, after) {
	const n = Math.min(before.length, after.length);
	const diffs = [];
	for (let i = 0; i < n; i += 1) {
		if (!(before[i] > 0)) continue;
		diffs.push(((after[i] - before[i]) / before[i]) * 100);
	}
	if (diffs.length < 2) {
		return { n: diffs.length, mean: NaN, lo: -Infinity, hi: Infinity, width: Infinity };
	}
	const avg = mean(diffs);
	let sumSq = 0;
	for (const d of diffs) sumSq += (d - avg) ** 2;
	const sd = Math.sqrt(sumSq / (diffs.length - 1));
	const se = sd / Math.sqrt(diffs.length);
	const margin = T_CRIT_995[diffs.length - 1] * se;
	return {
		n: diffs.length,
		mean: avg,
		lo: avg - margin,
		hi: avg + margin,
		width: 2 * margin,
	};
}

function classify(ci) {
	if (!Number.isFinite(ci.lo) || !Number.isFinite(ci.hi)) return 'not proven';
	if (ci.hi < 0) return 'faster';
	if (ci.lo > 0) return 'slower';
	if (ci.width <= SAME_WIDTH_PCT) return 'same';
	return 'need more';
}

function collectPairs(binBefore, binAfter, rowFilter, allowExtra) {
	const beforeSamples = new Map();
	const afterSamples = new Map();
	let pairs = 0;
	let allRows = null;

	function runPair() {
		const order = pairs % 2 === 0 ? ['before', 'after'] : ['after', 'before'];
		for (const side of order) {
			const out = runTiming(side === 'before' ? binBefore : binAfter, rowFilter);
			const dest = side === 'before' ? beforeSamples : afterSamples;
			for (const [name, sample] of out) {
				if (!allRows) allRows = [];
				if (!dest.has(name)) dest.set(name, []);
				dest.get(name).push(sample.ns);
				if (!allRows.includes(name)) allRows.push(name);
			}
		}
		pairs += 1;
	}

	for (let i = 0; i < WARMUP_PAIRS; i += 1) runPair();
	// Warmup samples are kept out of the verdict.
	for (const map of [beforeSamples, afterSamples]) {
		for (const values of map.values()) values.length = 0;
	}
	allRows = null;
	const recordedPairs = () => pairs - WARMUP_PAIRS;
	while (true) {
		runPair();
		if (recordedPairs() < MIN_PAIRS) continue;
		if (!allowExtra) break;
		let needsMore = false;
		for (const name of allRows || []) {
			const ci = pairedCI(beforeSamples.get(name) || [], afterSamples.get(name) || []);
			if (classify(ci) === 'need more') {
				needsMore = true;
				break;
			}
		}
		if (!needsMore) break;
		if (recordedPairs() >= MAX_PAIRS) break;
	}
	const rows = new Map();
	let maxPairs = pairs - WARMUP_PAIRS;
	for (const name of allRows || []) {
		const before = beforeSamples.get(name) || [];
		const after = afterSamples.get(name) || [];
		const ci = pairedCI(before, after);
		let verdict = classify(ci);
		if (verdict === 'need more') verdict = 'not proven';
		rows.set(name, {
			before,
			after,
			beforeMin: before.length ? Math.min(...before) : NaN,
			afterMin: after.length ? Math.min(...after) : NaN,
			beforeMedian: before.length ? median(before) : NaN,
			afterMedian: after.length ? median(after) : NaN,
			ci,
			verdict,
		});
	}
	return { rows, pairs: maxPairs };
}

function ensureStepHelper() {
	if (process.platform !== 'linux') {
		return { ok: false, reason: 'Linux-only ptrace single-step helper' };
	}
	const src = path.join(TOOL_DIR, 'step.c');
	if (!fs.existsSync(src)) return { ok: false, reason: 'tools/bench_njson/step.c missing' };
	const hash = sha256File(src).slice(0, 16);
	const out = path.join(BIN_DIR, `step-${hash}`);
	if (fs.existsSync(out)) return { ok: true, bin: out };
	fs.mkdirSync(BIN_DIR, { recursive: true });
	const cc = process.env.CC || 'cc';
	const res = spawnSync(cc, ['-O2', '-o', out, src], { encoding: 'utf8' });
	if (res.status !== 0) {
		return { ok: false, reason: `cc failed: ${(res.stderr || res.stdout || '').trim()}` };
	}
	return { ok: true, bin: out };
}

function listCountRows(binPath) {
	const res = runProcess(binPath, ['--list-rows'], true, COUNT_DATA_DIR);
	if (res.status !== 0) {
		throw new Error(`count row listing failed: ${(res.stderr || '').trim()}`);
	}
	const rows = [];
	for (const line of res.stdout.split(/\r?\n/)) {
		if (!line.startsWith('ROW\t')) continue;
		const parts = line.split('\t');
		rows.push({ name: parts[1], bytes: Number(parts[2]) });
	}
	return rows;
}

function runStepPhases(stepBin, binPath, rowCount) {
	return new Promise((resolve, reject) => {
		const args = ['--phases', binPath, `--data=${COUNT_DATA_DIR}`, '--count'];
		const child = spawn(stepBin, args, { stdio: ['ignore', 'pipe', 'pipe'] });
		let stdout = '';
		let stderr = '';
		child.stdout.on('data', (chunk) => { stdout += chunk; });
		child.stderr.on('data', (chunk) => { stderr += chunk; });
		child.on('error', reject);
		child.on('close', (code) => {
			if (code !== 0) {
				reject(new Error(`step counter failed (${binPath}): ${stderr.trim()}`));
				return;
			}
			const counts = [];
			let exitCode = null;
			for (const line of stdout.split(/\r?\n/)) {
				const parts = line.trim().split(/\s+/);
				if (parts[0] === 'PHASE' && parts.length === 3) {
					const index = Number(parts[1]);
					const value = Number(parts[2]);
					if (index !== counts.length || !Number.isFinite(value)) {
						reject(new Error(`bad PHASE line from step: ${line}`));
						return;
					}
					counts.push(value);
				} else if (parts[0] === 'EXIT' && parts.length === 2) {
					exitCode = Number(parts[1]);
				}
			}
			if (exitCode !== 0) {
				reject(new Error(`stepped child exited with ${exitCode} (${binPath})`));
				return;
			}
			if (counts.length !== rowCount * 2) {
				reject(new Error(`step phases ${counts.length} != expected ${rowCount * 2} (${binPath})`));
				return;
			}
			resolve(counts);
		});
	});
}

function countFixtureFingerprint() {
	const hash = crypto.createHash('sha256');
	const files = [];
	walkFiles(COUNT_DATA_DIR, files);
	files.sort();
	for (const file of files) {
		hash.update(path.relative(COUNT_DATA_DIR, file));
		hash.update(fs.readFileSync(file));
	}
	return hash.digest('hex');
}

function instructionKey(srcDir, profile, binPath, countFp, stepHash) {
	const buildKey = buildCacheKey(srcDir, profile, 'before', false);
	const binHash = sha256File(binPath);
	const hash = crypto.createHash('sha256');
	hash.update(`${buildKey}|${binPath}|${binHash}|${countFp}|${stepHash}|reps=${COUNT_REPS}`);
	return hash.digest('hex');
}

async function loadInstructionRowPerOp(stepBin, cacheFile, binPath, countRows) {
	const names = countRows.map((r) => r.name);
	if (fs.existsSync(cacheFile)) {
		try {
			const cached = JSON.parse(fs.readFileSync(cacheFile, 'utf8'));
			if (Array.isArray(cached.names) && cached.names.length === names.length &&
				cached.names.every((n, i) => n === names[i]) && cached.runs &&
				names.every((n) => Array.isArray(cached.runs[n]) && cached.runs[n].length >= INSTR_RUNS &&
					cached.runs[n].every((v) => typeof v === 'number'))) {
				const out = new Map();
				for (const n of names) {
					const runs = cached.runs[n];
					out.set(n, { runs, min: Math.min(...runs), max: Math.max(...runs) });
				}
				return out;
			}
		} catch {
			// ignore corrupt cache and recount
		}
	}
	const perRowRuns = {};
	for (const n of names) perRowRuns[n] = [];
	for (let run = 0; run < INSTR_RUNS; run += 1) {
		const counts = await runStepPhases(stepBin, binPath, countRows.length);
		for (let i = 0; i < countRows.length; i += 1) {
			perRowRuns[names[i]].push((counts[2 * i + 1] - counts[2 * i]) / COUNT_REPS);
		}
	}
	const tmp = `${cacheFile}.tmp-${process.pid}`;
	fs.mkdirSync(path.dirname(cacheFile), { recursive: true });
	fs.writeFileSync(tmp, JSON.stringify({ names, runs: perRowRuns }));
	fs.renameSync(tmp, cacheFile);
	const out = new Map();
	for (const n of names) {
		const runs = perRowRuns[n];
		out.set(n, { runs, min: Math.min(...runs), max: Math.max(...runs) });
	}
	return out;
}

async function collectInstructions(stepBin, stepHash, countRows, srcBefore, srcAfter) {
	const countFp = countFixtureFingerprint();
	const cacheDir = path.join(BUILD_DIR, 'cache');
	const reads = [];
	for (const profile of PROFILES) {
		const specs = [
			{ side: 'before', srcDir: srcBefore, binPath: binName(profile, 'before', false) },
			{ side: 'after', srcDir: srcAfter, binPath: binName(profile, 'after', false) },
		];
		for (const spec of specs) {
			const key = instructionKey(spec.srcDir, profile, spec.binPath, countFp, stepHash);
			const cacheFile = path.join(cacheDir, `instr-${key}.json`);
			reads.push({
				profile: profile.name,
				side: spec.side,
				cacheFile,
				binPath: spec.binPath,
			});
		}
	}
	const pending = new Map();
	for (const read of reads) {
		if (!pending.has(read.cacheFile)) {
			pending.set(
				read.cacheFile,
				loadInstructionRowPerOp(stepBin, read.cacheFile, read.binPath, countRows),
			);
		}
	}
	await Promise.all(pending.values());
	const results = new Map();
	for (const read of reads) {
		const perOp = await pending.get(read.cacheFile);
		if (!results.has(read.profile)) results.set(read.profile, new Map());
		const profileMap = results.get(read.profile);
		for (const row of countRows) {
			if (!profileMap.has(row.name)) profileMap.set(row.name, {});
			profileMap.get(row.name)[read.side] = perOp.get(row.name);
		}
	}
	return results;
}

function fmtNumber(v, digits = 1) {
	if (!Number.isFinite(v)) return 'n/a';
	return v.toFixed(digits);
}

function printProfileTable(profile, data, allocBefore, allocAfter, inst, instOk) {
	console.log(`\n=== ${profile.name} (${profile.flags.join(' ')}) pairs=${data.pairs} ===`);
	const header = [
		'row'.padEnd(48),
		'verdict'.padEnd(10),
		'before min/med ns'.padStart(19),
		'after min/med ns'.padStart(19),
		'delta% CI width'.padStart(28),
		'alloc b/a'.padStart(11),
		'peak b/a'.padStart(18),
	];
	if (instOk) header.push('inst b/a min(max)'.padStart(24));
	console.log(header.join(' '));
	for (const [name, stats] of data.rows) {
		const ab = allocBefore.get(name);
		const aa = allocAfter.get(name);
		const allocText = ab && aa ? `${ab.allocs}/${aa.allocs}` : 'n/a';
		const peakText = ab && aa ? `${ab.peak}/${aa.peak}` : 'n/a';
		const ci = stats.ci;
		const ciText = Number.isFinite(ci.lo)
			? `${ci.mean >= 0 ? '+' : ''}${ci.mean.toFixed(2)}% [${ci.lo.toFixed(2)},${ci.hi.toFixed(2)}] w=${ci.width.toFixed(2)}%`
			: 'n/a';
		const cols = [
			name.padEnd(48),
			stats.verdict.padEnd(10),
			`${fmtNumber(stats.beforeMin)}/${fmtNumber(stats.beforeMedian)}`.padStart(19),
			`${fmtNumber(stats.afterMin)}/${fmtNumber(stats.afterMedian)}`.padStart(19),
			ciText.padStart(28),
			allocText.padStart(11),
			peakText.padStart(18),
		];
		if (instOk) {
			const ip = inst && inst.get(name);
			const fmt = (s) => `${s.min.toFixed(0)}(${s.max.toFixed(0)})`;
			cols.push((ip ? `${fmt(ip.before)}/${fmt(ip.after)}` : 'n/a').padStart(24));
		}
		console.log(cols.join(' '));
	}
}

function runShifted(profile, beforeDir, afterDir) {
	const beforeShift = buildBinary(beforeDir, profile, 'before', true);
	const afterShift = buildBinary(afterDir, profile, 'after', true);
	return collectPairs(beforeShift, afterShift, null, true);
}

module.exports = {
	mean, median, pairedCI, classify, collectPairs, ensureStepHelper,
	listCountRows, runStepPhases, countFixtureFingerprint, instructionKey,
	loadInstructionRowPerOp, collectInstructions, fmtNumber, printProfileTable,
	runShifted,
};
