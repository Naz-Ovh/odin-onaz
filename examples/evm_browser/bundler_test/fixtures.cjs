// Local Fetch/provider fixture, strict js_wasm32 builder and independent wire
// constants for the opt-in ERC-4337 bundler browser suite.
"use strict";

const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");

const V07_ENTRY = "0x0000000071727de22e5e9d8baf0edac6f37da032";
const V08_ENTRY = "0x4337084d9e255ff0702461cf8895ce9e3b5ff108";
const SENDER = "0x1111111111111111111111111111111111111111";
const PAYMASTER = "0x2222222222222222222222222222222222222222";
const SENDER_7702 = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const DELEGATE = "0x5fbdb2315678afecb367f032d93f642f64180aa3";

const HASH_V07 = "0xe595fd46b5d04360325cc38a750aa10f32a3a745f04a31c7950c180e478276c5";
const HASH_V08 = "0xc1b7007fc850dfc47be005a72f1f383176cf13a6bba9cfd0f3de73e881d9f317";
const HASH_7702 = "0x2e8ed91c9dcb9c2235a13d7cd5d9d983bf8ade245b3902c9feed69a5e52bb69a";

const OP_V07 = {
	sender: SENDER,
	nonce: "0x2a",
	callData: "0xdeadbeef",
	callGasLimit: "0x30d40",
	verificationGasLimit: "0x186a0",
	preVerificationGas: "0x5208",
	maxFeePerGas: "0x77359400",
	maxPriorityFeePerGas: "0x3b9aca00",
	signature: "0x0102030405",
};

const OP_V08 = {
	sender: SENDER,
	nonce: "0x2a",
	callData: "0xdeadbeef",
	callGasLimit: "0x30d40",
	verificationGasLimit: "0x186a0",
	preVerificationGas: "0x5208",
	maxFeePerGas: "0x77359400",
	maxPriorityFeePerGas: "0x3b9aca00",
	paymaster: PAYMASTER,
	paymasterVerificationGasLimit: "0x7530",
	paymasterPostOpGasLimit: "0x9c40",
	paymasterData: "0xcafe",
	signature: "0x0102030405",
};

const OP_7702 = {
	sender: SENDER_7702,
	nonce: "0x2a",
	factory: "0x7702",
	factoryData: "0xb1ab1a",
	callData: "0xdeadbeef",
	callGasLimit: "0x30d40",
	verificationGasLimit: "0x186a0",
	preVerificationGas: "0x5208",
	maxFeePerGas: "0x77359400",
	maxPriorityFeePerGas: "0x3b9aca00",
	signature: "0x0102030405",
	eip7702Auth: {
		chainId: "0x539",
		address: DELEGATE,
		nonce: "0x2",
		yParity: "0x0",
		r: "0x8812962756107260d0c7934e0ea656ede2f953f2250a406d34be2605499134b4",
		s: "0x43a2f470a01de2b68f4e9b31d7bef91188f1ab81fb95c732958398b17c7af8f6",
	},
};

const VET = [
	"-vet",
	"-vet-style",
	"-vet-semicolon",
	"-vet-tabs",
	"-vet-using-param",
	"-vet-nil-deref",
	"-vet-uninitialized",
	"-vet-atomic-access",
	"-disallow-do",
	"-warnings-as-errors",
];

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

function write_test_overlay(file_path) {
	const replace = {};
	function walk(dir) {
		for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
			if (entry.name === ".git" || entry.name === "node_modules") {
				continue;
			}
			const full = path.join(dir, entry.name);
			if (entry.isDirectory()) {
				walk(full);
			} else if (entry.name.endsWith("_test.odin")) {
				replace[path.resolve(full)] = "";
			}
		}
	}
	walk(path.join(REPO_ROOT, "lib"));
	fs.writeFileSync(file_path, JSON.stringify({ Replace: replace }));
}

function build_opt_in_wasm(wasm_path) {
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-bundler-test-"));
	const overlay_path = path.join(temp_dir, "overlay.json");
	try {
		write_test_overlay(overlay_path);
		const args = [
			"build",
			TEST_DIR,
			`-collection:onaz=${path.join(REPO_ROOT, "lib")}`,
			"-target:js_wasm32",
			"-o:speed",
			`-overlay:${overlay_path}`,
			...VET,
			`-out:${wasm_path}`,
		];
		const result = spawnSync("odin", args, { stdio: "inherit" });
		if (result.status !== 0) {
			throw new Error(`odin build failed with exit ${result.status}`);
		}
	} finally {
		try {
			fs.unlinkSync(overlay_path);
		} catch (_err) {
			// Already gone.
		}
		try {
			fs.rmdirSync(temp_dir);
		} catch (_err) {
			// Already gone.
		}
	}
}

function receipt_result(options) {
	const hash = options.hash;
	const entry = options.entry;
	const sender = options.sender;
	const success = options.success;
	const txStatus = options.txStatus || "0x1";
	return {
		userOpHash: hash,
		entryPoint: entry,
		sender,
		nonce: options.nonce || "0x2a",
		actualGasCost: "0x1",
		actualGasUsed: "0x5208",
		success,
		logs: [],
		receipt: {
			transactionHash: "0x" + "5c".repeat(32),
			transactionIndex: "0x0",
			blockHash: "0x" + "88".repeat(32),
			blockNumber: "0x10",
			from: sender,
			to: entry,
			cumulativeGasUsed: "0x5208",
			gasUsed: "0x5208",
			effectiveGasPrice: "0x3b9aca00",
			status: txStatus,
			type: "0x2",
			logs: [],
		},
	};
}

function make_reply(record, res) {
	let settled = false;
	function finish(status, headers, text) {
		if (settled) {
			return;
		}
		settled = true;
		record.settled = true;
		if (res.writableEnded || res.destroyed) {
			return;
		}
		res.writeHead(status, headers);
		res.end(text);
	}
	return {
		result(value) {
			finish(200, { "Content-Type": "application/json" }, JSON.stringify({
				jsonrpc: "2.0",
				id: record.body.id,
				result: value,
			}));
		},
		error(code, message, data) {
			const error = { code, message };
			if (data !== undefined) {
				error.data = data;
			}
			finish(200, { "Content-Type": "application/json" }, JSON.stringify({
				jsonrpc: "2.0",
				id: record.body.id,
				error,
			}));
		},
		raw_json(text) {
			finish(200, { "Content-Type": "application/json" }, text);
		},
		http(status, text) {
			finish(status, { "Content-Type": "text/plain" }, text);
		},
		destroy() {
			if (settled) {
				return;
			}
			settled = true;
			record.settled = true;
			res.destroy();
		},
	};
}

function handle_request(state, open_responses, req, res) {
	if (req.method !== "POST" || (req.url !== "/rpc" && req.url !== "/provider")) {
		res.writeHead(404);
		res.end();
		return;
	}
	open_responses.add(res);
	const chunks = [];
	req.on("data", (chunk) => chunks.push(chunk));
	req.on("end", () => {
		const raw = Buffer.concat(chunks).toString("utf8");
		let body;
		try {
			body = JSON.parse(raw);
		} catch (_err) {
			res.writeHead(400, { "Content-Type": "application/json" });
			res.end(JSON.stringify({
				jsonrpc: "2.0",
				id: null,
				error: { code: -32700, message: "parse error" },
			}));
			return;
		}
		const record = {
			index: state.calls.length,
			channel: req.url === "/provider" ? "provider" : "fetch",
			raw,
			body,
			method: typeof body.method === "string" ? body.method : "",
			params: body.params,
			settled: false,
			aborted: false,
			reply: null,
		};
		record.reply = make_reply(record, res);
		res.on("close", () => {
			open_responses.delete(res);
			if (!record.settled) {
				record.aborted = true;
			}
		});
		state.calls.push(record);
		if (!state.handler) {
			record.reply.error(-32603, "missing fixture handler");
			return;
		}
		try {
			state.handler(record, record.reply);
		} catch (err) {
			record.reply.error(-32603, "fixture handler error: " + String(err && err.message));
		}
	});
}

function create_provider(state, base) {
	async function proxy_provider(args) {
		const body = {
			jsonrpc: "2.0",
			id: state.next_provider_id,
			method: args.method,
		};
		state.next_provider_id += 1;
		if (Object.prototype.hasOwnProperty.call(args, "params")) {
			body.params = args.params;
		}
		const response = await fetch(base.url + "/provider", {
			method: "POST",
			headers: { "Content-Type": "application/json", "Accept": "application/json" },
			body: JSON.stringify(body),
		});
		const text = await response.text();
		let parsed;
		try {
			parsed = JSON.parse(text);
		} catch (_err) {
			throw new Error("provider proxy invalid JSON");
		}
		if (parsed && parsed.error) {
			const err = new Error(
				typeof parsed.error.message === "string" && parsed.error.message.length > 0
					? parsed.error.message
					: "Provider error",
			);
			err.code = Number.isSafeInteger(parsed.error.code) ? parsed.error.code : -32603;
			if (parsed.error.data !== undefined) {
				err.data = parsed.error.data;
			}
			throw err;
		}
		return parsed ? parsed.result : undefined;
	}
	return {
		request(args) {
			state.providerCalls.push({
				method: args.method,
				params: args.params,
			});
			if (state.providerHandler) {
				try {
					return Promise.resolve(state.providerHandler(args));
				} catch (err) {
					return Promise.reject(err);
				}
			}
			return proxy_provider(args);
		},
	};
}

function create_fixture() {
	const state = {
		calls: [],
		handler: null,
		providerCalls: [],
		providerHandler: null,
		next_provider_id: 1,
	};
	const open_responses = new Set();
	const sockets = new Set();
	const base = { url: "" };
	const provider = create_provider(state, base);
	const server = http.createServer((req, res) => {
		handle_request(state, open_responses, req, res);
	});
	server.on("connection", (socket) => {
		sockets.add(socket);
		socket.on("close", () => sockets.delete(socket));
	});

	return {
		state,
		provider,
		server,
		start() {
			return new Promise((resolve, reject) => {
				server.once("error", reject);
				server.listen(0, "127.0.0.1", () => {
					const address = server.address();
					base.url = `http://127.0.0.1:${address.port}`;
					resolve(base.url + "/rpc");
				});
			});
		},
		reset() {
			state.calls.length = 0;
			state.handler = null;
			state.providerCalls.length = 0;
			state.providerHandler = null;
			state.next_provider_id = 1;
		},
		close() {
			for (const res of open_responses) {
				try {
					res.destroy();
				} catch (_err) {
					// Already closed.
				}
			}
			open_responses.clear();
			for (const socket of sockets) {
				try {
					socket.destroy();
				} catch (_err) {
					// Already closed.
				}
			}
			sockets.clear();
			if (typeof server.closeAllConnections === "function") {
				server.closeAllConnections();
			}
			return new Promise((resolve) => server.close(() => resolve()));
		},
	};
}

function instantiate(wasm_bytes, fixture, url) {
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const host = require(HOST_JS_PATH);
	const bridge_imports = host.create_imports(wmi, { provider: fixture.provider });
	const encoder = new TextEncoder();
	const runtime_state = { events: [], waiters: [] };

	function emit_event(kind, tag, status, a, b) {
		const event = {
			kind: Number(kind),
			tag: Number(tag),
			status: Number(status),
			a: Number(a),
			b: Number(b),
		};
		for (let i = 0; i < runtime_state.waiters.length; i += 1) {
			const waiter = runtime_state.waiters[i];
			let matched = false;
			try {
				matched = waiter.predicate(event);
			} catch (_err) {
				matched = false;
			}
			if (matched) {
				runtime_state.waiters.splice(i, 1);
				clearTimeout(waiter.timer);
				waiter.resolve(event);
				return;
			}
		}
		runtime_state.events.push(event);
	}

	const imports = {
		...base_imports,
		...bridge_imports,
		evm_bundler_test: {
			bt_config_url(ptr, cap) {
				const bytes = encoder.encode(url);
				if (bytes.length > Number(cap)) {
					return -1;
				}
				new Uint8Array(wmi.memory.buffer, Number(ptr) >>> 0, bytes.length).set(bytes);
				return bytes.length;
			},
			bt_event(kind, tag, status, a, b) {
				emit_event(kind, tag, status, a, b);
			},
		},
	};
	const instance = new WebAssembly.Instance(new WebAssembly.Module(wasm_bytes), imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	exports._start();
	const ctx = {
		wmi,
		exports,
		events: runtime_state.events,
		call(name, ...args) {
			return exports[name](...args, exports.default_context_ptr());
		},
		clear_events() {
			runtime_state.events.length = 0;
		},
		wait_event(predicate, timeout_ms = 4000) {
			const existing = runtime_state.events.findIndex(predicate);
			if (existing >= 0) {
				return Promise.resolve(runtime_state.events.splice(existing, 1)[0]);
			}
			return new Promise((resolve, reject) => {
				const waiter = {
					predicate,
					resolve,
					timer: null,
				};
				waiter.timer = setTimeout(() => {
					const index = runtime_state.waiters.indexOf(waiter);
					if (index >= 0) {
						runtime_state.waiters.splice(index, 1);
					}
					reject(new Error("timed out waiting for wasm event"));
				}, timeout_ms);
				runtime_state.waiters.push(waiter);
			});
		},
	};
	return ctx;
}

module.exports = {
	V07_ENTRY,
	V08_ENTRY,
	SENDER,
	PAYMASTER,
	SENDER_7702,
	DELEGATE,
	HASH_V07,
	HASH_V08,
	HASH_7702,
	OP_V07,
	OP_V08,
	OP_7702,
	odin_root,
	build_opt_in_wasm,
	receipt_result,
	create_fixture,
	instantiate,
};
