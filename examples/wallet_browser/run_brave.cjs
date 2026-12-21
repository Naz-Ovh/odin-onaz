// Opt-in real Brave MV3 end-to-end test for examples/wallet_browser.
// Requires --opt-in. Builds the WASM sample into a temporary extension, runs
// phase 1 in a fresh temp profile, kills Brave, relaunches the same profile
// for phase 2, reports over loopback HTTP only, and always cleans up.
// Usage: node examples/wallet_browser/run_brave.cjs --opt-in [--wasm file.wasm]
"use strict";

const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { spawn, spawnSync, execFileSync } = require("child_process");

const ROOT = path.resolve(__dirname, "..", "..");
const HOST_JS = path.join(ROOT, "lib", "chain", "wallet", "browser", "host.js");
const REPORT_TIMEOUT_MS = 45000;
const TEST_PHRASE = "test test test test test test test test test test test junk";
const TEST_PASSWORD = "correct horse battery staple";
const TEST_KEY_HEX = "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";
const DB_MAIN = "onaz-wallet-browser-r3";
const DB_FAULT = "onaz-wallet-browser-r3-fault";
const SLOT_MAIN = "wallet.owal";

function usage() {
	console.error("usage: node examples/wallet_browser/run_brave.cjs --opt-in [--wasm file.wasm]");
}

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

function build_wasm(out_path) {
	const result = spawnSync(
		process.execPath,
		[path.join(__dirname, "build_wasm.cjs"), "--strict", "--out", out_path],
		{ stdio: "inherit" },
	);
	if (result.status !== 0) {
		throw new Error(`wallet_browser build failed (status ${result.status})`);
	}
}

function launch_brave(profile, ext) {
	return spawn("brave-browser", [
		"--headless=new",
		`--user-data-dir=${profile}`,
		`--load-extension=${ext}`,
		`--disable-extensions-except=${ext}`,
		"--no-first-run",
		"--no-default-browser-check",
		"--disable-background-networking",
		"--disable-component-update",
		"--disable-sync",
		"--disable-default-apps",
		"--disable-domain-reliability",
		"--disable-client-side-phishing-detection",
		"--safebrowsing-disable-auto-update",
		"--metrics-recording-only",
		"--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
		"about:blank",
	], { stdio: "ignore", detached: true });
}

function kill_brave(child) {
	return new Promise((resolve) => {
		if (!child?.pid || child.exitCode !== null || child.signalCode !== null) {
			resolve();
			return;
		}
		let settled = false;
		const finish = () => {
			if (settled) {
				return;
			}
			settled = true;
			clearTimeout(force_timer);
			resolve();
		};
		child.once("exit", finish);
		const force_timer = setTimeout(() => {
			try {
				process.kill(-child.pid, "SIGKILL");
			} catch (_err) {
				try {
					child.kill("SIGKILL");
				} catch (_kill_err) {
					// Process already gone.
				}
			}
			finish();
		}, 5000);
		try {
			process.kill(-child.pid, "SIGTERM");
		} catch (_err) {
			try {
				child.kill("SIGTERM");
			} catch (_kill_err) {
				finish();
			}
		}
	});
}

function worker_source(report_url) {
	return `
"use strict";
globalThis.window = globalThis;
importScripts("odin.js", "host.js");

const REPORT_URL = ${JSON.stringify(report_url)};
const DB_MAIN = ${JSON.stringify(DB_MAIN)};
const DB_FAULT = ${JSON.stringify(DB_FAULT)};
const SLOT_MAIN = ${JSON.stringify(SLOT_MAIN)};
const TEST_PHRASE = ${JSON.stringify(TEST_PHRASE)};
const TEST_PASSWORD = ${JSON.stringify(TEST_PASSWORD)};
const TEST_KEY_HEX = ${JSON.stringify(TEST_KEY_HEX)};
const encoder = new TextEncoder();
const defer = typeof queueMicrotask === "function"
	? queueMicrotask
	: (fn) => Promise.resolve().then(fn);

let strict_seen = false;
let fault_tx_count = 0;
let fault_aborts = 0;
const raw_idb = indexedDB;

function wrap_db(db, name) {
	return new Proxy(db, {
		get(target, prop) {
			if (prop === "transaction") {
				return (...args) => {
					const tx = target.transaction(...args);
					const mode = args[1];
					const options = args[2];
					if (mode === "readwrite" && options && options.durability === "strict" &&
						tx.durability === "strict") {
						strict_seen = true;
					}
					if (name === DB_FAULT && mode === "readwrite") {
						fault_tx_count += 1;
						if (fault_tx_count === 2) {
							fault_aborts += 1;
							defer(() => {
								try {
									tx.abort();
								} catch (_err) {
									// Transaction already settled.
								}
							});
						}
					}
					return tx;
				};
			}
			const value = Reflect.get(target, prop, target);
			return typeof value === "function" ? value.bind(target) : value;
		},
		set(target, prop, value) {
			return Reflect.set(target, prop, value, target);
		},
	});
}

const test_idb = {
	open(name, version) {
		const req = version === undefined ? raw_idb.open(name) : raw_idb.open(name, version);
		return new Proxy(req, {
			get(target, prop) {
				const value = Reflect.get(target, prop, target);
				if (prop === "result" && value) {
					return wrap_db(value, name);
				}
				return typeof value === "function" ? value.bind(target) : value;
			},
			set(target, prop, value) {
				return Reflect.set(target, prop, value, target);
			},
		});
	},
};

function contains_bytes(haystack, needle) {
	if (!needle || needle.length === 0 || needle.length > haystack.length) {
		return false;
	}
	const last = haystack.length - needle.length;
	for (let i = 0; i <= last; i += 1) {
		let match = true;
		for (let j = 0; j < needle.length; j += 1) {
			if (haystack[i + j] !== needle[j]) {
				match = false;
				break;
			}
		}
		if (match) {
			return true;
		}
	}
	return false;
}

function inspect_raw_record() {
	return new Promise((resolve) => {
		let open_req;
		try {
			open_req = raw_idb.open(DB_MAIN, 1);
		} catch (err) {
			resolve({ ok: false, error: String(err) });
			return;
		}
		open_req.onerror = () => resolve({ ok: false, error: String(open_req.error || "open") });
		open_req.onblocked = () => resolve({ ok: false, error: "blocked" });
		open_req.onsuccess = () => {
			const db = open_req.result;
			let tx;
			try {
				tx = db.transaction("blobs", "readonly");
			} catch (err) {
				try { db.close(); } catch (_close_err) {}
				resolve({ ok: false, error: String(err) });
				return;
			}
			let record = undefined;
			let req_error = null;
			const req = tx.objectStore("blobs").get(SLOT_MAIN);
			req.onerror = () => { req_error = req.error; };
			req.onsuccess = () => { record = req.result; };
			const finish = (value) => {
				try { db.close(); } catch (_close_err) {}
				resolve(value);
			};
			tx.oncomplete = () => {
				if (req_error || record === undefined || record === null) {
					finish({ ok: false, error: req_error ? String(req_error) : "missing" });
					return;
				}
				const keys = Object.keys(record).sort();
				const keys_ok = keys.length === 3 && keys[0] === "bytes" &&
					keys[1] === "revision" && keys[2] === "version";
				const bytes = record.bytes;
				let secret_scan_ok = false;
				if (bytes instanceof Uint8Array) {
					const key_bytes = Uint8Array.from(TEST_KEY_HEX.match(/../g), (h) => parseInt(h, 16));
					secret_scan_ok = !contains_bytes(bytes, encoder.encode(TEST_PHRASE)) &&
						!contains_bytes(bytes, encoder.encode(TEST_PASSWORD)) &&
						!contains_bytes(bytes, key_bytes);
				}
				finish({
					ok: keys_ok && secret_scan_ok && record.version === 1 && record.revision === 1,
					keys_ok,
					secret_scan_ok,
					version: record.version,
					revision: record.revision,
					len: bytes instanceof Uint8Array ? bytes.byteLength : 0,
				});
			};
			tx.onabort = () => finish({ ok: false, error: "aborted" });
		};
	});
}

async function post_report(payload) {
	await fetch(REPORT_URL, {
		redirect: "error",
		method: "POST",
		headers: { "content-type": "application/json" },
		body: JSON.stringify(payload),
	});
}

let started = false;
async function run() {
	if (started) {
		return;
	}
	started = true;
	let finished = false;
	const done = new Promise((resolve) => { run.resolve = resolve; });
	try {
		const wasm_url = new URL("wallet_browser.wasm", self.location.href).href;
		const response = await fetch(wasm_url);
		if (!response.ok) {
			throw new Error("wasm fetch failed: " + response.status);
		}
		const bytes = await response.arrayBuffer();
		const wmi = new window.odin.WasmMemoryInterface();
		wmi.setIntSize(4);
		const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
		const wallet_imports = window.onazWalletHost.create_imports(wmi, { indexedDB: test_idb });
		const sample_imports = {
			sample_signal_done(ok, phase, completed, failed, error_code) {
				if (finished) {
					return;
				}
				finished = true;
				run.resolve({
					ok: ok !== 0,
					phase,
					completed,
					failed,
					error_code,
				});
			},
		};
		const imports = { ...base_imports, ...wallet_imports, wallet_sample: sample_imports };
		const instantiated = await WebAssembly.instantiate(bytes, imports);
		const exports = instantiated.instance.exports;
		wmi.setExports(exports);
		wmi.setMemory(exports.memory);
		exports._start();
		const result = await done;
		const record = await inspect_raw_record();
		await post_report({
			...result,
			strictDurability: strict_seen,
			faultAborts: fault_aborts,
			rawRecord: record,
		});
	} catch (err) {
		try {
			await post_report({
				ok: false,
				phase: 0,
				completed: 0,
				failed: 1,
				error_code: -1,
				error: String(err && err.stack || err),
				strictDurability: strict_seen,
				faultAborts: fault_aborts,
				rawRecord: { ok: false, error: "not inspected" },
			});
		} catch (_report_err) {
			// Runner timeout handles unreachable reports.
		}
	}
}
run();
if (typeof chrome !== "undefined" && chrome.runtime) {
	chrome.runtime.onStartup.addListener(() => { run(); });
	chrome.runtime.onInstalled.addListener(() => { run(); });
}
`;
}

function validate_report(report, phase) {
	if (!report || typeof report !== "object") {
		throw new Error(`phase ${phase}: missing report`);
	}
	if (report.phase !== phase) {
		throw new Error(`phase ${phase}: wrong phase ${report.phase}`);
	}
	if (report.ok !== true || report.failed !== 0 || report.error_code !== 0) {
		throw new Error(`phase ${phase}: failed ok=${report.ok} failed=${report.failed} ` +
			`error_code=${report.error_code} error=${report.error || ""}`);
	}
	const expected = phase === 1 ? 14 : 8;
	if (report.completed !== expected) {
		throw new Error(`phase ${phase}: expected ${expected} checks, got ${report.completed}`);
	}
	const record = report.rawRecord;
	if (!record || record.ok !== true || record.keys_ok !== true ||
		record.secret_scan_ok !== true || record.version !== 1 || record.revision !== 1) {
		throw new Error(`phase ${phase}: raw IndexedDB record check failed: ${JSON.stringify(record)}`);
	}
	if (phase === 1) {
		if (report.strictDurability !== true) {
			throw new Error("phase 1: strict durability was not observed");
		}
		if (report.faultAborts !== 1) {
			throw new Error(`phase 1: fault injection abort count ${report.faultAborts}`);
		}
	}
}

async function main() {
	const args = process.argv.slice(2);
	let opt_in = false;
	let wasm_arg = null;
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] === "--opt-in") {
			opt_in = true;
		} else if (args[i] === "--wasm" && i + 1 < args.length) {
			wasm_arg = path.resolve(args[i + 1]);
			i += 1;
		} else {
			usage();
			process.exit(2);
		}
	}
	if (!opt_in) {
		usage();
		process.exit(2);
	}
	if (!fs.existsSync(HOST_JS)) {
		throw new Error(`missing wallet browser host bridge: ${HOST_JS}`);
	}
	const temp_root = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-wallet-browser-"));
	const ext = path.join(temp_root, "ext");
	const profile = path.join(temp_root, "profile");
	let child = null;
	let server = null;
	let report_resolve = null;
	let exit_code = 1;
	try {
		fs.mkdirSync(ext, { recursive: true });
		const wasm_path = path.join(ext, "wallet_browser.wasm");
		if (wasm_arg) {
			if (!fs.existsSync(wasm_arg)) {
				throw new Error(`missing wasm module: ${wasm_arg}`);
			}
			fs.copyFileSync(wasm_arg, wasm_path);
		} else {
			build_wasm(wasm_path);
		}
		const odin = odin_root();
		fs.copyFileSync(path.join(odin, "core", "sys", "wasm", "js", "odin.js"), path.join(ext, "odin.js"));
		fs.copyFileSync(HOST_JS, path.join(ext, "host.js"));

		server = http.createServer((req, res) => {
			if (req.method !== "POST" || req.url !== "/report") {
				res.writeHead(404);
				res.end();
				return;
			}
			let body = "";
			let received = 0;
			const limit = 16384;
			req.on("data", (chunk) => {
				received += chunk.length;
				if (received <= limit) body += chunk;
			});
			req.on("end", () => {
				if (received > limit) {
					res.writeHead(413);
					res.end();
					return;
				}
				res.writeHead(204);
				res.end();
				if (!report_resolve) {
					return;
				}
				const resolve = report_resolve;
				report_resolve = null;
				let parsed;
				try {
					parsed = JSON.parse(body);
				} catch (err) {
					parsed = { ok: false, phase: 0, completed: 0, failed: 1, error_code: -1, error: String(err) };
				}
				resolve(parsed);
			});
		});
		await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
		const report_url = `http://127.0.0.1:${server.address().port}/report`;
		fs.writeFileSync(path.join(ext, "manifest.json"), JSON.stringify({
			name: "Onaz wallet browser local sample",
			version: "1",
			manifest_version: 3,
			background: { service_worker: "worker.js" },
			host_permissions: ["http://127.0.0.1/*"],
			content_security_policy: {
				extension_pages: "script-src 'self' 'wasm-unsafe-eval'; object-src 'self'",
			},
		}));
		fs.writeFileSync(path.join(ext, "worker.js"), worker_source(report_url));

		const wait_report = (deadline_ms) => new Promise((resolve, reject) => {
			const finish = () => {
				clearTimeout(timer);
				report_resolve = null;
				child.removeListener("exit", on_exit);
				child.removeListener("error", on_error);
			};
			const on_error = (err) => {
				finish();
				reject(err);
			};
			const on_exit = () => on_error(new Error("Brave exited before reporting"));
			const timer = setTimeout(() => {
				on_error(new Error(`timeout waiting for report after ${deadline_ms} ms`));
			}, deadline_ms);
			child.once("error", on_error);
			child.once("exit", on_exit);
			report_resolve = (report) => {
				finish();
				resolve(report);
			};
		});

		child = launch_brave(profile, ext);
		const phase1 = await wait_report(REPORT_TIMEOUT_MS);
		await kill_brave(child);
		child = null;
		validate_report(phase1, 1);

		child = launch_brave(profile, ext);
		const phase2 = await wait_report(REPORT_TIMEOUT_MS);
		await kill_brave(child);
		child = null;
		validate_report(phase2, 2);

		console.log(JSON.stringify({
			ok: true,
			phases: 2,
			phase1: {
				completed: phase1.completed,
				strictDurability: phase1.strictDurability,
				faultAborts: phase1.faultAborts,
				rawRecord: phase1.rawRecord,
			},
			phase2: {
				completed: phase2.completed,
				rawRecord: phase2.rawRecord,
			},
			cleanup: true,
		}, null, 2));
		exit_code = 0;
	} finally {
		if (child) {
			await kill_brave(child);
		}
		if (server) {
			await new Promise((resolve) => {
				server.close(resolve);
				server.closeAllConnections();
			});
		}
		fs.rmSync(temp_root, { recursive: true, force: true });
	}
	process.exitCode = exit_code;
}

main().catch((err) => {
	console.error(err && err.stack ? err.stack : String(err));
	process.exit(1);
});
