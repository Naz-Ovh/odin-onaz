// Runs a js_wasm32 build of ../example_wasm/main.odin in Node using Odin's
// core/sys/wasm/js/odin.js runtime. Usage:
//   node crypto/secp256k1/example_wasm/run_node.cjs /tmp/example_wasm.wasm
"use strict";

const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");

const wasmPath = process.argv[2];
if (!wasmPath) {
	console.error("usage: node run_node.cjs <example_wasm.wasm>");
	process.exit(1);
}

let odinRoot = process.env.ODIN_ROOT;
if (!odinRoot) {
	try {
		odinRoot = execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
	} catch {
		console.error("run_node.cjs: set ODIN_ROOT or put odin on PATH");
		process.exit(1);
	}
}

// odin.js is written for the browser; it only reads window/document lazily
// and registers window.odin when loaded.
globalThis.window = globalThis;
globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
require(path.join(odinRoot, "core", "sys", "wasm", "js", "odin.js"));

// odin.runWasm fetches the module path; serve it from disk in Node.
globalThis.fetch = async (filePath) => {
	const buf = fs.readFileSync(filePath);
	return {
		arrayBuffer: async () => buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength),
	};
};

window.odin.runWasm(wasmPath, null).catch((err) => {
	console.error(err);
	process.exit(1);
});
