// Writes an Odin -overlay JSON that deletes every *_test.odin under lib/.
// Odin has no flag to skip test files, and tests import core:testing ->
// core:os, which is unsupported on js_wasm32. This mirrors the gate's
// test-exclusion overlay for standalone js_wasm32 builds of tools/bench_evm.
// Usage:
//   node tools/bench_evm/make_overlay.cjs /tmp/bench_evm_overlay.json
"use strict";

const fs = require("fs");
const path = require("path");

const outPath = process.argv[2];
if (!outPath) {
	console.error("usage: node make_overlay.cjs <overlay.json>");
	process.exit(1);
}

const replace = {};
function walk(dir) {
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		if (entry.name === ".git" || entry.name === "node_modules" || entry.name === ".svelte-kit") {
			continue;
		}
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) {
			walk(full);
		} else if (entry.isFile() && entry.name.endsWith("_test.odin")) {
			replace[path.resolve(full)] = "";
		}
	}
}
walk(path.resolve("lib"));
fs.writeFileSync(outPath, JSON.stringify({ Replace: replace }));
