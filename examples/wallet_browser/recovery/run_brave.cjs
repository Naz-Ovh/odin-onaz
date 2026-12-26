// Opt-in real Brave MV3 restart test for onaz wallet_browser +
// async_tx_recovery. Requires --opt-in. Uses a fresh temporary profile and a
// loopback fixture that holds eth_sendRawTransaction open until the browser is
// terminated. No build artifact or profile is kept in the repository.
// Usage: node examples/wallet_browser/recovery/run_brave.cjs --opt-in [--wasm file.wasm] [--keep-temp]
"use strict";

const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { spawn, spawnSync, execFileSync } = require("child_process");

const HERE = __dirname;
const REPO = path.resolve(__dirname, "..", "..", "..");
const RPC_HOST_JS = path.join(REPO, "lib", "chain", "evm", "rpc", "browser", "host.js");
const WALLET_HOST_JS = path.join(REPO, "lib", "chain", "wallet", "browser", "host.js");
const ORIGIN = "https://onaz-recovery.fixture";
const EXPECTED_HASH = "0xebb6cdb3083d24c0ff2779d888ed12e7ca9bf6a8c8a8d5c80f5e2127c19cdcbe";
const EXPECTED_RAW_TX = "0x02f86c827a692a847735940084ee6b28008252089470997970c51812dc3a010c7d01b50e0d17dc79c80180c001a076a2153cc6ff974c517d6d82a4223b5d53140888ea65361d3d5025af47cd8b30a0128bbb30d586c933b5d5e1e756dbc580310cbf483e06c6bc56d98288752c7992";
const EXPECTED_SENDER = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const EXPECTED_RECIPIENT = "0x70997970c51812dc3a010c7d01b50e0d17dc79c8";
const EXPECTED_RECEIPT_BLOCK_HASH = "0x" + "22".repeat(32);
const EXPECTED_RECEIPT_BLOCK_NUMBER = "0x10";
const DB_NAME = "onaz-tx-recovery-fixture";
const SLOT_PENDING = "pending.tx";
const REPORT_TIMEOUT_MS = 45000;
const MAX_REPORT_BODY_BYTES = 64 * 1024;
const MAX_RPC_BODY_BYTES = 64 * 1024;
const PHASE1_TOKEN_HEX = "100000000001";
const PHASE2_TOKEN_HEX = "200000000002";
const PHASE1_METHODS = [
	"eth_chainId",
	"eth_getTransactionCount",
	"eth_estimateGas",
	"eth_feeHistory",
	"eth_maxPriorityFeePerGas",
	"eth_chainId",
	"eth_sendRawTransaction",
];
const PHASE2_METHODS = ["eth_chainId", "eth_getTransactionReceipt"];

function expected_marker_hex() {
	const origin = Buffer.from(ORIGIN, "utf8");
	const origin_len = Buffer.alloc(2);
	origin_len.writeUInt16LE(origin.length, 0);
	const chain = Buffer.alloc(8);
	chain.writeBigUInt64LE(31337n, 0);
	const nonce = Buffer.alloc(8);
	nonce.writeBigUInt64LE(42n, 0);
	return Buffer.concat([
		Buffer.from("OZAT", "ascii"),
		Buffer.from([0x01, 0x00]),
		origin_len,
		Buffer.from(EXPECTED_HASH.slice(2), "hex"),
		Buffer.from(EXPECTED_SENDER.slice(2), "hex"),
		chain,
		nonce,
		origin,
	]).toString("hex");
}

const EXPECTED_MARKER_HEX = expected_marker_hex();

function usage() {
	console.error("usage: node examples/wallet_browser/recovery/run_brave.cjs --opt-in [--wasm file.wasm] [--keep-temp]");
}

function ensure_brave_available() {
	const result = spawnSync("brave-browser", ["--version"], { stdio: "ignore", timeout: 5000 });
	if (result.error) {
		if (result.error.code === "ENOENT") {
			throw new Error("brave-browser executable not found on PATH; install Brave or add it to PATH before running with --opt-in");
		}
		throw new Error(`brave-browser availability check failed: ${result.error.message}`);
	}
	if (result.status !== 0) {
		throw new Error(`brave-browser --version failed with status ${result.status}`);
	}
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
		[path.join(HERE, "build_wasm.cjs"), "--strict", "--out", out_path],
		{ stdio: "inherit" },
	);
	if (result.status !== 0) {
		throw new Error(`wallet recovery wasm build failed (status ${result.status})`);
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
		if (!child || child.exitCode !== null) {
			resolve();
			return;
		}
		let settled = false;
		const finish = () => {
			if (settled) return;
			settled = true;
			clearTimeout(force_timer);
			resolve();
		};
		child.once("exit", finish);
		const force_timer = setTimeout(() => {
			try { process.kill(-child.pid, "SIGKILL"); } catch (_err) {
				try { child.kill("SIGKILL"); } catch (_kill_err) {}
			}
			finish();
		}, 5000);
		try { process.kill(-child.pid, "SIGTERM"); } catch (_err) {
			try { child.kill("SIGTERM"); } catch (_kill_err) { finish(); }
		}
	});
}

function read_bounded_body(req, res, max_bytes, on_body, on_overflow) {
	let chunks = [];
	let total = 0;
	let settled = false;
	const reject = (message) => {
		if (settled) return;
		settled = true;
		chunks = [];
		if (!res.headersSent) {
			res.writeHead(413, { "content-type": "application/json", "connection": "close" });
			res.end(JSON.stringify({ error: message }));
		}
		on_overflow(message);
	};
	req.on("data", (chunk) => {
		if (settled) return;
		total += chunk.length;
		if (total > max_bytes) {
			reject(`request body exceeds ${max_bytes} bytes`);
			return;
		}
		chunks.push(chunk);
	});
	req.on("end", () => {
		if (settled) return;
		settled = true;
		on_body(Buffer.concat(chunks, total).toString("utf8"));
	});
	req.on("error", () => {
		if (settled) return;
		settled = true;
		on_overflow("request body stream error");
	});
}

function worker_source(rpc_url, report_url) {
	return `
"use strict";
globalThis.window = globalThis;
importScripts("odin.js", "rpc_host.js", "wallet_host.js");

const RPC_URL = ${JSON.stringify(rpc_url)};
const REPORT_URL = ${JSON.stringify(report_url)};
const DB_NAME = ${JSON.stringify(DB_NAME)};
const SLOT_PENDING = ${JSON.stringify(SLOT_PENDING)};
const ORIGIN = ${JSON.stringify(ORIGIN)};
const EXPECTED_HASH = ${JSON.stringify(EXPECTED_HASH)};
const EXPECTED_SENDER = ${JSON.stringify(EXPECTED_SENDER)};
const EXPECTED_MARKER_HEX = ${JSON.stringify(EXPECTED_MARKER_HEX)};
const PHASE1_TOKEN_HEX = ${JSON.stringify(PHASE1_TOKEN_HEX)};
const PHASE2_TOKEN_HEX = ${JSON.stringify(PHASE2_TOKEN_HEX)};
const raw_idb = indexedDB;
const encoder = new TextEncoder();

function checked_loopback_url(value, expected_path) {
	let parsed;
	try { parsed = new URL(value); } catch (_err) {
		throw new Error("recovery fixture URL is invalid");
	}
	if (parsed.protocol !== "http:" || parsed.hostname !== "127.0.0.1" ||
		parsed.port === "" || parsed.username !== "" || parsed.password !== "" ||
		parsed.pathname !== expected_path || parsed.search !== "" || parsed.hash !== "") {
		throw new Error("recovery fixture URLs must be loopback-only");
	}
	return parsed;
}

const rpc_url_parsed = checked_loopback_url(RPC_URL, "/rpc");
const report_url_parsed = checked_loopback_url(REPORT_URL, "/report");
if (rpc_url_parsed.port !== report_url_parsed.port) {
	throw new Error("recovery fixture URLs must share the loopback origin");
}
const LOOPBACK_ORIGIN = rpc_url_parsed.origin;
const native_fetch = globalThis.fetch.bind(globalThis);
const loopback_fetch = (url, init) => {
	let target;
	try {
		target = new URL(String(url), self.location.href);
	} catch (_err) {
		return Promise.reject(new Error("loopback fetch received invalid URL"));
	}
	if (target.origin !== LOOPBACK_ORIGIN) {
		return Promise.reject(new Error("loopback fetch refused non-loopback URL"));
	}
	return native_fetch(target.href, {
		...(init || {}),
		redirect: "error",
	});
};
let session_token = 0n;
let phase_token_hex = "";
let reported = false;

async function post_report(payload) {
	const response = await loopback_fetch(REPORT_URL, {
		method: "POST",
		headers: { "content-type": "application/json" },
		body: JSON.stringify(payload),
	});
	if (!response || !response.ok) {
		throw new Error("report post failed: " + (response ? response.status : "no response"));
	}
}

function inspect_raw_record(phase) {
	return new Promise((resolve) => {
		let req;
		try { req = raw_idb.open(DB_NAME, 1); } catch (err) {
			resolve({ ok: false, error: String(err) });
			return;
		}
		req.onerror = () => resolve({ ok: false, error: String(req.error || "open") });
		req.onblocked = () => resolve({ ok: false, error: "blocked" });
		req.onsuccess = () => {
			const db = req.result;
			let tx;
			try { tx = db.transaction("blobs", "readonly"); } catch (err) {
				try { db.close(); } catch (_close_err) {}
				resolve({ ok: false, error: String(err) });
				return;
			}
			let record;
			let get_error = null;
			const get_req = tx.objectStore("blobs").get(SLOT_PENDING);
			get_req.onerror = () => { get_error = get_req.error; };
			get_req.onsuccess = () => { record = get_req.result; };
			const finish = (value) => {
				try { db.close(); } catch (_close_err) {}
				resolve(value);
			};
			tx.oncomplete = () => {
				if (get_error || record === undefined || record === null) {
					finish({ ok: false, error: get_error ? String(get_error) : "missing" });
					return;
				}
				const bytes = record.bytes;
				let hex = "";
				let magic = "";
				let len = 0;
				if (bytes instanceof Uint8Array) {
					len = bytes.byteLength;
					magic = len >= 4 ? Array.from(bytes.slice(0, 4), (b) => b.toString(16).padStart(2, "0")).join("") : "";
					hex = Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
				}
				const expected_hex = phase === 1 ? EXPECTED_MARKER_HEX : "";
				finish({
					ok: record.version === 1 && Number.isSafeInteger(record.revision) &&
						bytes instanceof Uint8Array,
					version: record.version,
					revision: record.revision,
					len,
					magic,
					exact: bytes instanceof Uint8Array && hex === expected_hex,
				});
			};
			tx.onabort = () => finish({ ok: false, error: "aborted" });
		};
	});
}

async function report_done(ok, phase, completed, failed, error_code) {
	const rawRecord = await inspect_raw_record(Number(phase));
	await post_report({
		phase,
		ok: ok !== 0,
		completed: Number(completed),
		failed: Number(failed),
		error_code: Number(error_code),
		session_token_hex: phase_token_hex,
		rawRecord,
	});
}

const sample_imports = {
	sample_config_url(kind, ptr, cap) {
		if (kind !== 0) return 0;
		const bytes = encoder.encode(RPC_URL);
		if (bytes.length > cap) return -1;
		new Uint8Array(wmi.memory.buffer, Number(ptr) >>> 0, bytes.length).set(bytes);
		return bytes.length;
	},
	sample_session_token() {
		return session_token;
	},
	sample_signal_done(ok, phase, completed, failed, error_code) {
		if (reported) return;
		reported = true;
		void report_done(ok, phase, completed, failed, error_code).catch((err) => {
			void post_report({
				phase: Number(phase),
				ok: false,
				completed: 0,
				failed: 1,
				error_code: -1,
				error: String(err && err.stack || err),
			}).catch(() => {});
		});
	},
};

let wmi = null;
let started = false;
async function run() {
	if (started) return;
	started = true;
	try {
		const phase_response = await fetch(new URL("phase.txt", self.location.href).href, {
			cache: "no-store",
			redirect: "error",
		});
		if (!phase_response.ok) throw new Error("phase fixture fetch failed");
		const phase_text = (await phase_response.text()).trim();
		if (phase_text !== "1" && phase_text !== "2") throw new Error("invalid fixture phase");
		phase_token_hex = phase_text === "2" ? PHASE2_TOKEN_HEX : PHASE1_TOKEN_HEX;
		session_token = BigInt("0x" + phase_token_hex);
		const wasm_url = new URL("wallet_recovery.wasm", self.location.href).href;
		const response = await fetch(wasm_url);
		if (!response.ok) throw new Error("wasm fetch failed: " + response.status);
		const bytes = await response.arrayBuffer();
		wmi = new window.odin.WasmMemoryInterface();
		wmi.setIntSize(4);
		const imports = {
			...window.odin.setupDefaultImports(wmi, null, wmi.memory),
			...window.onazRpcHost.create_imports(wmi, { provider: null, fetch: loopback_fetch }),
			...window.onazWalletHost.create_imports(wmi, {}),
			recovery_sample: sample_imports,
		};
		const instantiated = await WebAssembly.instantiate(bytes, imports);
		const exports = instantiated.instance.exports;
		wmi.setExports(exports);
		wmi.setMemory(exports.memory);
		exports._start();
	} catch (err) {
		if (!reported) {
			reported = true;
			try {
				await post_report({
					phase: 0,
					ok: false,
					completed: 0,
					failed: 1,
					error_code: -1,
					error: String(err && err.stack || err),
				});
			} catch (_report_err) {}
		}
	}
}
void run();
if (typeof chrome !== "undefined" && chrome.runtime) {
	chrome.runtime.onStartup.addListener(() => { void run(); });
	chrome.runtime.onInstalled.addListener(() => { void run(); });
}
`;
}

function validate_report(report, phase) {
	if (!report || typeof report !== "object") throw new Error(`phase ${phase}: missing report`);
	if (report.phase !== phase) throw new Error(`phase ${phase}: wrong phase ${report.phase}`);
	if (report.ok !== true || report.failed !== 0 || report.error_code !== 0) {
		throw new Error(`phase ${phase}: failed ok=${report.ok} failed=${report.failed} ` +
			`error_code=${report.error_code} error=${report.error || ""}`);
	}
	const want_completed = phase === 1 ? 9 : 16;
	if (report.completed !== want_completed) {
		throw new Error(`phase ${phase}: completed=${report.completed}, expected ${want_completed}`);
	}
	const want_token = phase === 1 ? PHASE1_TOKEN_HEX : PHASE2_TOKEN_HEX;
	if (report.session_token_hex !== want_token) {
		throw new Error(`phase ${phase}: token=${report.session_token_hex}, expected ${want_token}`);
	}
	const r = report.rawRecord;
	if (!r || r.ok !== true || r.version !== 1 || r.exact !== true) {
		throw new Error(`phase ${phase}: raw record metadata invalid`);
	}
	if (Object.prototype.hasOwnProperty.call(r, "hex")) {
		throw new Error(`phase ${phase}: report must not contain raw record bytes`);
	}
	if (phase === 1) {
		const want_len = 76 + Buffer.byteLength(ORIGIN);
		if (r.revision !== 1 || r.len !== want_len || r.magic !== "4f5a4154") {
			throw new Error(`phase 1: raw marker metadata invalid`);
		}
	} else if (phase === 2) {
		if (r.revision !== 2 || r.len !== 0 || r.magic !== "") {
			throw new Error("phase 2: tombstone metadata invalid");
		}
	}
}

async function main() {
	const args = process.argv.slice(2);
	let opt_in = false;
	let wasm_arg = null;
	let keep_temp = false;
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] === "--opt-in") opt_in = true;
		else if (args[i] === "--keep-temp") keep_temp = true;
		else if (args[i] === "--wasm" && i + 1 < args.length) {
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
	ensure_brave_available();
	const temp_root = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-wallet-recovery-brave-"));
	const ext = path.join(temp_root, "ext");
	const profile = path.join(temp_root, "profile");
	let child = null;
	let server = null;
	let phase1 = null;
	let phase2 = null;
	let phase1_send = null;
	let phase1_send_resolve = null;
	const metrics = {
		sendRawCount: 0,
		sendRawMatches: 0,
		sendHoldOpen: false,
		sendResponsesCompleted: 0,
		receiptCount: 0,
		receiptHashOk: 0,
		reportCount: 0,
		reportBodyRejected: 0,
		rpcBodyRejected: 0,
		rpcLog: [],
	};
	let active_phase = 1;
	let report_resolve = null;
	let exit_code = 1;
	try {
		fs.mkdirSync(ext, { recursive: true });
		const wasm_path = path.join(ext, "wallet_recovery.wasm");
		if (wasm_arg) {
			if (!fs.existsSync(wasm_arg)) throw new Error(`missing wasm: ${wasm_arg}`);
			fs.copyFileSync(wasm_arg, wasm_path);
		} else {
			build_wasm(wasm_path);
		}
		const odin = odin_root();
		fs.copyFileSync(path.join(odin, "core", "sys", "wasm", "js", "odin.js"), path.join(ext, "odin.js"));
		fs.copyFileSync(RPC_HOST_JS, path.join(ext, "rpc_host.js"));
		fs.copyFileSync(WALLET_HOST_JS, path.join(ext, "wallet_host.js"));

		server = http.createServer((req, res) => {
			const url = (req.url || "/").split("?")[0];
			if (req.method === "POST" && url === "/report") {
				read_bounded_body(req, res, MAX_REPORT_BODY_BYTES, (body) => {
					res.writeHead(204);
					res.end();
					metrics.reportCount += 1;
					let parsed;
					try { parsed = JSON.parse(body); } catch (err) { parsed = { phase: 0, ok: false, error: String(err) }; }
					if (report_resolve) {
						const resolve = report_resolve;
						report_resolve = null;
						resolve(parsed);
					}
				}, (message) => {
					metrics.reportBodyRejected += 1;
					if (report_resolve) {
						const resolve = report_resolve;
						report_resolve = null;
						resolve({
							phase: 0,
							ok: false,
							completed: 0,
							failed: 1,
							error_code: -1,
							error: message,
							runner_error: message,
						});
					}
				});
				return;
			}
			if (req.method !== "POST" || url !== "/rpc") {
				res.writeHead(404);
				res.end();
				return;
			}
			read_bounded_body(req, res, MAX_RPC_BODY_BYTES, (body) => {
				let request;
				try { request = JSON.parse(body); } catch (_err) {
					res.writeHead(400, { "content-type": "application/json" });
					res.end(JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "parse error" } }));
					return;
				}
				const id = request && typeof request === "object" ? request.id : null;
				const method = request && typeof request === "object" ? request.method : "";
				const params = request && typeof request === "object" ? request.params : undefined;
				metrics.rpcLog.push({ phase: active_phase, method });
				const reply = (result) => {
					res.writeHead(200, { "content-type": "application/json", "cache-control": "no-store" });
					res.end(JSON.stringify({ jsonrpc: "2.0", id, result }));
				};
				const error = (code, message) => {
					res.writeHead(200, { "content-type": "application/json", "cache-control": "no-store" });
					res.end(JSON.stringify({ jsonrpc: "2.0", id, error: { code, message } }));
				};
				switch (method) {
				case "eth_chainId": reply("0x7a69"); return;
				case "eth_getTransactionCount": reply("0x2a"); return;
				case "eth_estimateGas": reply("0x5208"); return;
				case "eth_maxPriorityFeePerGas": reply("0x77359400"); return;
				case "eth_feeHistory":
					if (!Array.isArray(params) || params.length !== 3 ||
						params[0] !== "0x1" || params[1] !== "latest" ||
						!Array.isArray(params[2]) || params[2].length !== 1 || params[2][0] !== 50) {
						error(-32602, "expected one block and the median reward");
						return;
					}
					reply({
						oldestBlock: "0x10",
						baseFeePerGas: ["0x3b9aca00", "0x3b9aca00"],
						gasUsedRatio: [0.5],
						reward: [["0x59682f00"]],
					});
					return;
				case "eth_getTransactionReceipt": {
					metrics.receiptCount += 1;
					if (!Array.isArray(params) || params.length !== 1 ||
						typeof params[0] !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(params[0])) {
						error(-32602, "invalid params");
						return;
					}
					if (params[0].toLowerCase() !== EXPECTED_HASH.toLowerCase()) {
						error(-32602, "unexpected transaction hash");
						return;
					}
					metrics.receiptHashOk += 1;
					reply({
						blockHash: EXPECTED_RECEIPT_BLOCK_HASH,
						blockNumber: EXPECTED_RECEIPT_BLOCK_NUMBER,
						contractAddress: null,
						cumulativeGasUsed: "0x5208",
						effectiveGasPrice: "0xee6b2800",
						from: EXPECTED_SENDER,
						gasUsed: "0x5208",
						logs: [],
						logsBloom: "0x" + "00".repeat(256),
						status: "0x1",
						to: EXPECTED_RECIPIENT,
						transactionHash: EXPECTED_HASH,
						transactionIndex: "0x0",
						type: "0x2",
					});
					return;
				}
				case "eth_sendRawTransaction": {
					metrics.sendRawCount += 1;
					const raw = Array.isArray(params) && typeof params[0] === "string" ? params[0].toLowerCase() : "";
					const matches = raw === EXPECTED_RAW_TX.toLowerCase();
					if (matches) metrics.sendRawMatches += 1;
					// Hold this response open until the browser is killed; outcome stays unknown.
					metrics.sendHoldOpen = true;
					res.once("finish", () => { metrics.sendResponsesCompleted += 1; });
					if (phase1_send_resolve) {
						const resolve = phase1_send_resolve;
						phase1_send_resolve = null;
						resolve({ matches });
					}
					return;
				}
				default:
					error(-32601, "method not found");
					return;
				}
			}, (_message) => {
				metrics.rpcBodyRejected += 1;
			});
		});
		await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
		const port = server.address().port;
		const report_url = `http://127.0.0.1:${port}/report`;
		const rpc_url = `http://127.0.0.1:${port}/rpc`;
		fs.writeFileSync(path.join(ext, "manifest.json"), JSON.stringify({
			name: "Onaz tx recovery fixture",
			version: "1",
			manifest_version: 3,
			background: { service_worker: "worker.js" },
			host_permissions: ["http://127.0.0.1/*"],
			content_security_policy: {
				extension_pages: "script-src 'self' 'wasm-unsafe-eval'; object-src 'self'",
			},
		}));
		fs.writeFileSync(path.join(ext, "worker.js"), worker_source(rpc_url, report_url));

		const wait_report = (label, deadline_ms, child_process) => new Promise((resolve, reject) => {
			let settled = false;
			let timer = null;
			const finish = (fn, value) => {
				if (settled) return;
				settled = true;
				if (timer !== null) clearTimeout(timer);
				if (report_resolve === on_report) report_resolve = null;
				if (child_process) {
					child_process.removeListener("error", on_error);
					child_process.removeListener("exit", on_exit);
				}
				fn(value);
			};
			const on_report = (report) => {
				if (report && typeof report === "object" && typeof report.runner_error === "string") {
					finish(reject, new Error(`${label}: ${report.runner_error}`));
					return;
				}
				finish(resolve, report);
			};
			const on_error = (err) => finish(reject, new Error(
				`${label}: brave launch failed: ${err && err.message ? err.message : err}`));
			const on_exit = (code, signal) => finish(reject, new Error(
				`${label}: brave exited before report (code=${code}, signal=${signal})`));
			timer = setTimeout(() => finish(reject, new Error(`${label}: timeout after ${deadline_ms}ms`)), deadline_ms);
			report_resolve = on_report;
			if (child_process) {
				child_process.once("error", on_error);
				child_process.once("exit", on_exit);
			}
		});

		active_phase = 1;
		fs.writeFileSync(path.join(ext, "phase.txt"), "1");
		child = launch_brave(profile, ext);
		const report1_p = wait_report("phase1 report", REPORT_TIMEOUT_MS, child);
		phase1_send = new Promise((resolve) => { phase1_send_resolve = resolve; });
		let send_timer = null;
		const send_timeout = new Promise((_, reject) => {
			send_timer = setTimeout(() => reject(new Error("phase1 send timeout")), REPORT_TIMEOUT_MS);
		});
		try {
			const [r1, sent] = await Promise.all([report1_p, Promise.race([phase1_send, send_timeout])]);
			phase1 = r1;
			phase1.send = sent;
		} finally {
			clearTimeout(send_timer);
		}
		if (!phase1.send || phase1.send.matches !== true) {
			throw new Error("phase1: raw transaction did not match fixture vector");
		}
		validate_report(phase1, 1);
		const phase1_methods = metrics.rpcLog.filter((entry) => entry.phase === 1).map((entry) => entry.method);
		if (JSON.stringify(phase1_methods) !== JSON.stringify(PHASE1_METHODS)) {
			throw new Error(`phase1: unexpected RPC method order: ${JSON.stringify(phase1_methods)}`);
		}
		if (metrics.sendRawCount !== 1 || metrics.sendHoldOpen !== true ||
			metrics.sendResponsesCompleted !== 0) {
			throw new Error(`phase1: unexpected send accounting ${JSON.stringify(metrics)}`);
		}
		await kill_brave(child);
		child = null;

		active_phase = 2;
		fs.writeFileSync(path.join(ext, "phase.txt"), "2");
		child = launch_brave(profile, ext);
		phase2 = await wait_report("phase2 report", REPORT_TIMEOUT_MS, child);
		validate_report(phase2, 2);
		if (metrics.sendRawCount !== 1) {
			throw new Error(`no-auto-rebroadcast failed: sendRawCount=${metrics.sendRawCount}`);
		}
		const phase2_methods = metrics.rpcLog.filter((entry) => entry.phase === 2).map((entry) => entry.method);
		if (JSON.stringify(phase2_methods) !== JSON.stringify(PHASE2_METHODS)) {
			throw new Error(`phase2: chain check/receipt order wrong: ${JSON.stringify(phase2_methods)}`);
		}
		if (metrics.receiptCount !== 1 || metrics.receiptHashOk !== 1) {
			throw new Error(`phase2: receipt lookup accounting ${JSON.stringify(metrics)}`);
		}
		if (metrics.reportBodyRejected !== 0 || metrics.rpcBodyRejected !== 0) {
			throw new Error(`body limit rejection observed: ${JSON.stringify(metrics)}`);
		}
		await kill_brave(child);
		child = null;

		console.log(JSON.stringify({
			ok: true,
			phases: 2,
			origin: ORIGIN,
			phase1: {
				completed: phase1.completed,
				sessionTokenHex: phase1.session_token_hex,
				rawRecord: phase1.rawRecord,
				send: { matches: phase1.send.matches },
			},
			phase2: {
				completed: phase2.completed,
				sessionTokenHex: phase2.session_token_hex,
				rawRecord: phase2.rawRecord,
			},
			metrics,
			phase1Methods: metrics.rpcLog.filter((entry) => entry.phase === 1).map((entry) => entry.method),
			phase2Methods: metrics.rpcLog.filter((entry) => entry.phase === 2).map((entry) => entry.method),
			noAutoRebroadcast: metrics.sendRawCount === 1,
			heldSendResponseUntilBrowserKill: true,
			tempRoot: keep_temp ? temp_root : undefined,
			cleanup: !keep_temp,
		}, null, 2));
		exit_code = 0;
	} finally {
		if (child) await kill_brave(child);
		if (server) {
			if (typeof server.closeAllConnections === "function") server.closeAllConnections();
			await new Promise((resolve) => server.close(resolve));
		}
		if (!keep_temp) fs.rmSync(temp_root, { recursive: true, force: true });
	}
	process.exitCode = exit_code;
}

main().catch((err) => {
	console.error(err && err.stack ? err.stack : String(err));
	process.exit(1);
});
