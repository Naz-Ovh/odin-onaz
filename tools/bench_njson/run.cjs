/* CLI entry point for tools/bench_njson/run.cjs. */
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const {
	usage, parseArgs, loadRecord, printMachine, readLoad, readGovernor,
	ROOT, LOAD_LIMIT, MIN_PAIRS, MAX_PAIRS, SAME_WIDTH_PCT, PROFILES,
	RECORD_SIZES, GENERATED_FIXTURES, DATA_DIR, TOOL_DIR,
	ensurePublicData, resolveTree, buildBinary, initTaskset, sha256File, runAlloc,
} = require('./bench_util.cjs');
const {
	collectPairs, printProfileTable, runShifted, ensureStepHelper,
	listCountRows, collectInstructions,
} = require('./bench_metrics.cjs');

async function main() {
	const opts = parseArgs(process.argv.slice(2));
	if (opts.help) {
		usage();
		return 0;
	}
	initTaskset();

	const record = loadRecord();
	if (opts.competitors) {
		const { runCompetitors } = require('./competitors.cjs');
		return await runCompetitors(opts, { record, ensurePublicData, buildBinary, resolveTree, PROFILES });
	}

	const loadStart = printMachine();
	if (loadStart.avg > LOAD_LIMIT && !opts.allowNoisy) {
		console.log(`Refusing verdict: load average ${loadStart.text} > ${LOAD_LIMIT} (use --allow-noisy to override).`);
		return 2;
	}

	const beforeSpec = opts.before || record.reference_commit;
	const afterSpec = opts.after || null;
	console.log(`reference record commit: ${record.reference_commit}`);
	console.log(`before: ${beforeSpec}${opts.before ? '' : ' (record.json fixed reference)'}`);
	console.log(`after: ${afterSpec ? afterSpec : 'working tree'}`);

	const beforeSource = resolveTree(beforeSpec, ROOT);
	const afterSource = resolveTree(afterSpec, ROOT);
	console.log(`before tree: ${beforeSource.label}`);
	console.log(`after tree: ${afterSource.label}`);

	const dataStatus = await ensurePublicData();
	const binDirs = new Map();
	for (const profile of PROFILES) {
		binDirs.set(profile.name, {
			before: buildBinary(beforeSource.dir, profile, 'before', false),
			after: buildBinary(afterSource.dir, profile, 'after', false),
		});
	}

	// Write the synthetic fixtures with one newly built tool binary.
	const writer = binDirs.get('native').after;
	const writeRes = spawnSync(writer, [`--write-fixtures=${DATA_DIR}`], { encoding: 'utf8' });
	if (writeRes.status !== 0) {
		throw new Error(`fixture generation failed: ${(writeRes.stderr || '').trim()}`);
	}

	console.log('\nFixture checks against docs/benchmarks.md sizes:');
	const allStatus = new Map(dataStatus.map((s) => [s.name, s]));
	for (const [name, expected] of RECORD_SIZES) {
		if (name === 'bench_config.json') {
			const file = path.join(DATA_DIR, name);
			const size = fs.existsSync(file) ? fs.statSync(file).size : null;
			const ok = size === expected;
			console.log(`  ${name}: ${size === null ? 'missing' : size} (${ok ? 'matches' : 'MISMATCH'}, expected ${expected}, generated locally)`);
			continue;
		}
		const s = allStatus.get(name);
		if (!s || !s.ok) {
			console.log(`  ${name}: missing (${s ? s.action : 'unknown'})`);
		} else {
			const ok = s.bytes === expected;
			console.log(`  ${name}: ${s.bytes} (${ok ? 'matches' : 'MISMATCH'}, expected ${expected}, ${s.action})`);
		}
	}
	for (const name of GENERATED_FIXTURES) {
		if (name === 'bench_config.json') continue;
		const file = path.join(DATA_DIR, name);
		if (!fs.existsSync(file)) console.log(`  ${name}: MISSING generated fixture`);
	}

	const stepHelper = ensureStepHelper();
	if (!stepHelper.ok) {
		console.log(`instruction count: unavailable - exact instructions not measured (${stepHelper.reason})`);
	} else {
		console.log('instruction count: Linux ptrace single-step helper on small count fixtures (2n-n difference)');
	}
	console.log(
		`verdict rule: ${MIN_PAIRS} paired runs initially, up to ${MAX_PAIRS} when the 99% CI ` +
		`is too wide; "same" requires a CI containing 0 with total width <= ${SAME_WIDTH_PCT.toFixed(2)}%. ` +
		'Instructions are min(max) of 3 counts per binary; a rise is real only if after min > before max.',
	);

	const profilesResults = new Map();
	for (const profile of PROFILES) {
		const bins = binDirs.get(profile.name);
		const timing = collectPairs(bins.before, bins.after, null, true);
		const allocBefore = runAlloc(bins.before);
		const allocAfter = runAlloc(bins.after);
		profilesResults.set(profile.name, { timing, allocBefore, allocAfter });
	}

	let instructions = new Map();
	if (stepHelper.ok) {
		const countRows = listCountRows(binDirs.get('native').after);
		const stepHash = sha256File(path.join(TOOL_DIR, 'step.c')).slice(0, 16);
		instructions = await collectInstructions(
			stepHelper.bin, stepHash, countRows, beforeSource.dir, afterSource.dir,
		);
	}

	const finalByProfile = new Map();
	let anySlower = false;
	let anyNotProven = false;
	let anyAllocRise = false;

	for (const profile of PROFILES) {
		const result = profilesResults.get(profile.name);
		const timing = result.timing;
		const allocBefore = result.allocBefore;
		const allocAfter = result.allocAfter;
		const inst = instructions.get(profile.name);

		// Apply allocation and instruction checks to each row's status.
		for (const [name, stats] of timing.rows) {
			const notes = [];
			const timeVerdict = stats.verdict;
			stats.timeVerdict = timeVerdict;
			stats.allocRise = false;
			stats.instRise = false;
			stats.instText = '';
			let verdict = timeVerdict;
			if (!stats.before.length || !stats.after.length) {
				verdict = 'not proven';
				notes.push('missing samples');
			}
			const ab = allocBefore.get(name);
			const aa = allocAfter.get(name);
			if (!ab || !aa) {
				verdict = 'not proven';
				notes.push('missing alloc probe');
			} else if (aa.allocs > ab.allocs || aa.peak > ab.peak) {
				verdict = 'slower';
				stats.allocRise = true;
				anyAllocRise = true;
				notes.push(`alloc/peak rose ${ab.allocs}/${ab.peak} -> ${aa.allocs}/${aa.peak}`);
			}
			if (stepHelper.ok && inst && inst.get(name)) {
				const ip = inst.get(name);
				const b = ip.before;
				const a = ip.after;
				if (a.min > b.max) {
					const delta = a.min - b.min;
					const pct = b.min > 0 ? (delta / b.min) * 100 : 0;
					const text = `instructions min +${delta.toFixed(1)}/op (+${pct.toFixed(2)}%; before ${b.min.toFixed(0)}..${b.max.toFixed(0)}, after ${a.min.toFixed(0)}..${a.max.toFixed(0)})`;
					stats.instRise = true;
					stats.instText = text;
					if (timeVerdict === 'faster') {
						notes.push(`${text}; faster accepted only if shifted build also says faster`);
					} else if (timeVerdict === 'slower') {
						notes.push(text);
					} else {
						if (verdict !== 'slower') verdict = 'not proven';
						notes.push(`${text}, not explained by ${timeVerdict} timing verdict`);
					}
				} else if (a.min > b.min) {
					notes.push(`instructions min +${(a.min - b.min).toFixed(1)}/op within spread (before ${b.min.toFixed(0)}..${b.max.toFixed(0)}, after ${a.min.toFixed(0)}..${a.max.toFixed(0)})`);
				}
			}
			stats.verdict = verdict;
			stats.notes = notes;
		}

		// Time-slowed rows and instruction-rise faster rows need shifted-build confirmation.
		const toShift = [...timing.rows.entries()]
			.filter(([, s]) => s.timeVerdict === 'slower' ||
				(s.instRise && s.timeVerdict === 'faster' && !s.allocRise))
			.map(([name]) => name);
		if (toShift.length > 0) {
			const shiftData = runShifted(profile, beforeSource.dir, afterSource.dir);
			for (const name of toShift) {
				const original = timing.rows.get(name);
				const shift = shiftData.rows.get(name);
				if (!shift) {
					if (!original.allocRise) original.verdict = 'not proven';
					original.notes.push('shifted build produced no row');
					continue;
				}
				const sv = shift.verdict;
				if (original.timeVerdict === 'slower') {
					if (sv === 'slower') {
						original.notes.push(`confirmed slower (build B, ${shiftData.pairs} pairs)`);
					} else if (sv === 'same' || sv === 'faster') {
						if (original.instRise) {
							if (sv === 'faster') {
								if (!original.allocRise) original.verdict = 'faster';
								original.notes.push(`cleared as layout luck (build B: faster, ${shiftData.pairs} pairs); ${original.instText} explained by faster timing in both builds`);
							} else {
								if (!original.allocRise) original.verdict = 'not proven';
								original.notes.push(`cleared as layout luck (build B: same, ${shiftData.pairs} pairs); ${original.instText} not explained by same shifted timing`);
							}
						} else if (original.allocRise) {
							original.notes.push(`time cleared as layout luck (build B: ${sv}, ${shiftData.pairs} pairs); allocation rise remains`);
						} else {
							original.verdict = sv;
							original.notes.push(`cleared as layout luck (build B: ${sv}, ${shiftData.pairs} pairs)`);
						}
					} else {
						if (!original.allocRise) original.verdict = 'not proven';
						original.notes.push(`build B undecided after ${shiftData.pairs} pairs`);
					}
				} else if (original.instRise && original.timeVerdict === 'faster') {
					if (sv === 'faster') {
						original.verdict = 'faster';
						original.notes.push(`${original.instText} explained by faster timing in both builds`);
					} else {
						original.verdict = 'not proven';
						original.notes.push(`${original.instText}, not accepted: shifted build said ${sv} after ${shiftData.pairs} pairs`);
					}
				}
			}
		}

		finalByProfile.set(profile.name, { ...result, timing });
		printProfileTable(profile, timing, allocBefore, allocAfter, inst, stepHelper.ok);
	}

	// Print notes / summary and exit status.
	console.log('\nSummary:');
	const rowsAll = [];
	for (const profile of PROFILES) {
		const data = finalByProfile.get(profile.name).timing;
		for (const [name, stats] of data.rows) {
			const note = stats.notes && stats.notes.length ? ` (${stats.notes.join('; ')})` : '';
			rowsAll.push({ profile: profile.name, name, verdict: stats.verdict, note });
			if (stats.verdict === 'slower') anySlower = true;
			if (stats.verdict === 'not proven') anyNotProven = true;
		}
	}
	const counts = { faster: 0, same: 0, slower: 0, 'not proven': 0 };
	for (const r of rowsAll) counts[r.verdict] += 1;
	console.log(`rows: ${rowsAll.length}; faster=${counts.faster} same=${counts.same} slower=${counts.slower} not proven=${counts['not proven']}; alloc/peak rise=${anyAllocRise}`);
	for (const r of rowsAll) {
		if ((r.verdict !== 'same' && r.verdict !== 'faster') || r.note) {
			console.log(`  ${r.profile} ${r.name}: ${r.verdict}${r.note}`);
		}
	}

	const loadEnd = readLoad();
	console.log(`\nend load average: ${loadEnd.text}; CPU governor: ${readGovernor()}`);
	if (loadEnd.avg > LOAD_LIMIT && !opts.allowNoisy) {
		console.log(`Refusing verdict: load average ${loadEnd.text} > ${LOAD_LIMIT} at end (use --allow-noisy to override).`);
		return 2;
	}
	if (anySlower || anyAllocRise) return 1;
	if (anyNotProven) return 2;
	return 0;
}

main().then((code) => {
	process.exitCode = code;
}).catch((error) => {
	console.error(`bench_njson: ${error.message || error}`);
	process.exitCode = 2;
});
