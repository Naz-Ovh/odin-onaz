// Runs the js_wasm32 sample in Node using Odin's core/sys/wasm/js/odin.js
// runtime, the checked-in rpc host bridge and local HTTP/WebSocket fixtures.
// Usage: node examples/evm_browser/run_node.cjs [--no-provider] [--with-client] [example_wasm.wasm]
"use strict";

const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");
const {
	start_fixture_server,
	create_fixture_provider,
	HOST_JS_PATH,
} = require("./fixture_server.cjs");
const host = require(HOST_JS_PATH);
const { FIXTURE_RAW_TX } = require("./fixture_evm.cjs");

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

async function main() {
	const args = process.argv.slice(2);
	const use_provider = !args.includes("--no-provider");
	const with_client = args.includes("--with-client");
	const wasm_arg = args.find((arg) => !arg.startsWith("--"));
	const wasm_path = path.resolve(wasm_arg || path.join(__dirname, "evm_browser.wasm"));
	if (!fs.existsSync(wasm_path)) {
		throw new Error(`missing wasm module: ${wasm_path} (build it first; see README.md)`);
	}
	const odin = odin_root();
	const loader_source = fs.readFileSync(path.join(__dirname, "loader.js"), "utf8");
	if (/window\.ethereum|globalThis\.ethereum/.test(loader_source)) {
		throw new Error("sample loader must not implicitly use a live injected provider");
	}
	if (!loader_source.includes("const tx_url = loopback ?")) {
		throw new Error("sample loader must restrict signed transaction URL to loopback");
	}

	globalThis.window = globalThis;
	globalThis.document = {
		getElementById: () => undefined,
		hidden: false,
		title: "",
	};
	require(path.join(odin, "core", "sys", "wasm", "js", "odin.js"));

	const wasm_bytes = fs.readFileSync(wasm_path);
	const fixture = await start_fixture_server({ wasmPath: wasm_path });
	if (with_client && !fixture.txUrl.startsWith("http://127.0.0.1:")) {
		throw new Error("signed transaction fixture URL must be a loopback origin");
	}
	const provider = use_provider ? create_fixture_provider() : null;

	try {
		const wmi = new window.odin.WasmMemoryInterface();
		wmi.setIntSize(4);
		const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
		const host_options = { provider };
		const bridge_imports = host.create_imports(wmi, host_options);

		let resolve_done;
		const done = new Promise((resolve) => {
			resolve_done = resolve;
		});
		const encoder = new TextEncoder();
		const urls = [
			fixture.fetchUrl,
			fixture.fetchBigUrl,
			fixture.fetch500Url,
			fixture.wsUrl,
		];
		if (with_client) {
			urls.push(fixture.txUrl);
		}
		const sample_imports = {
			sample_config_url(kind, ptr, cap) {
				const value = urls[kind];
				if (typeof value !== "string") {
					return 0;
				}
				if (kind === 4 && value.length > 0 && !host_options.fetch) {
					const native_fetch = globalThis.fetch.bind(globalThis);
					host_options.fetch = (url, init) => {
						if (url !== fixture.txUrl) {
							return native_fetch(url, init);
						}
						const guarded_init = init
							? { ...init, redirect: "error" }
							: { redirect: "error" };
						return native_fetch(url, guarded_init);
					};
				}
				const bytes = encoder.encode(value);
				if (bytes.length > cap) {
					return -1;
				}
				new Uint8Array(wmi.memory.buffer, ptr, bytes.length).set(bytes);
				return bytes.length;
			},
			sample_config_provider() {
				return use_provider ? 1 : 0;
			},
			sample_signal_done(ok, completed, failed) {
				resolve_done({ ok: ok !== 0, completed, failed });
			},
			sample_schedule_cancel_fetch(delay_ms) {
				setTimeout(() => {
					const ex = wmi.exports;
					if (ex && ex.onaz_evm_sample_cancel_fetch) {
						ex.onaz_evm_sample_cancel_fetch(ex.default_context_ptr());
					}
				}, delay_ms);
			},
			sample_schedule_cancel_ws(delay_ms) {
				setTimeout(() => {
					const ex = wmi.exports;
					if (ex && ex.onaz_evm_sample_cancel_ws) {
						ex.onaz_evm_sample_cancel_ws(ex.default_context_ptr());
					}
				}, delay_ms);
			},
		};

		const imports = {
			...base_imports,
			...bridge_imports,
			evm_sample: sample_imports,
		};
		const instantiated = await WebAssembly.instantiate(wasm_bytes, imports);
		const exports = instantiated.instance.exports;
		wmi.setExports(exports);
		wmi.setMemory(exports.memory);

		const wasm_memory_before = exports.memory ? exports.memory.buffer.byteLength : 0;
		const memory_before = process.memoryUsage();
		const cpu_before = process.cpuUsage();
		const wall_start = process.hrtime.bigint();
		let timer;
		const timeout = new Promise((_, reject) => {
			timer = setTimeout(() => reject(new Error("sample timed out")), 5000);
		});
		exports._start();
		let result;
		try {
			result = await Promise.race([done, timeout]);
		} finally {
			clearTimeout(timer);
			if (exports.onaz_evm_sample_shutdown) {
				exports.onaz_evm_sample_shutdown(exports.default_context_ptr());
			}
		}
		const wall_end = process.hrtime.bigint();
		const cpu_after = process.cpuUsage(cpu_before);
		const memory_after = process.memoryUsage();
		const wasm_memory_after = exports.memory ? exports.memory.buffer.byteLength : 0;

		if (!result.ok) {
			throw new Error(`sample failed: completed=${result.completed} failed=${result.failed}`);
		}
		const expected_completed = with_client
			? (use_provider ? 27 : 23)
			: (use_provider ? 22 : 18);
		if (result.completed !== expected_completed || result.failed !== 0) {
			throw new Error(`unexpected sample counts: completed=${result.completed} failed=${result.failed}`);
		}
		if (fixture.stats.httpRequests < 7) {
			throw new Error(`expected at least 7 HTTP requests, saw ${fixture.stats.httpRequests}`);
		}
		if (fixture.stats.httpAborted < 1) {
			throw new Error("fetch abort did not reach the fixture server");
		}
		if (fixture.stats.wsConnections < 8 || fixture.stats.wsMessages < 13) {
			throw new Error(
				`expected ws reconnect/malformed traffic, saw connections=${fixture.stats.wsConnections} ` +
				`messages=${fixture.stats.wsMessages}`,
			);
		}
		if (fixture.stats.wsServerCloses < 2) {
			throw new Error(`fixture close methods were not exercised: ${fixture.stats.wsServerCloses}`);
		}
		if (use_provider && provider.calls.length < 5) {
			throw new Error(`expected provider calls, saw ${provider.calls.length}`);
		}
		if (with_client) {
			const count_method = (method) =>
				fixture.stats.httpMethods.filter((name) => name === method).length;
			if (count_method("eth_call") < 2) {
				throw new Error(`expected typed ERC20 eth_call traffic, saw ${count_method("eth_call")}`);
			}
			if (count_method("eth_feeHistory") < 1) {
				throw new Error("expected signed EIP1559 eth_feeHistory traffic");
			}
			if (count_method("eth_getTransactionReceipt") < 2) {
				throw new Error(
					`expected receipt request and recheck, saw ${count_method("eth_getTransactionReceipt")}`,
				);
			}
			if (count_method("eth_sendRawTransaction") !== 1) {
				throw new Error(
					`expected exactly one eth_sendRawTransaction, saw ${count_method("eth_sendRawTransaction")}`,
				);
			}
			if (fixture.stats.sendRawParams.length !== 1 ||
				fixture.stats.sendRawParams[0].toLowerCase() !== FIXTURE_RAW_TX.toLowerCase()) {
				throw new Error("fixture observed unexpected signed transaction wire bytes");
			}
			if (use_provider && provider.calls.some((call) =>
				call.method === "eth_sendRawTransaction" || call.method === "eth_getTransactionReceipt")) {
				throw new Error("signed transaction lifecycle must stay on loopback fetch fixtures");
			}
		}
		if (wasm_memory_after < wasm_memory_before) {
			throw new Error("wasm memory shrank unexpectedly");
		}
		if (wasm_memory_after - wasm_memory_before > 16 * 1024 * 1024) {
			throw new Error(`wasm memory grew unexpectedly: ${wasm_memory_after - wasm_memory_before} bytes`);
		}

		const provider_calls = use_provider ? provider.calls.length : 0;
		const total_requests = fixture.stats.httpRequests + fixture.stats.wsMessages + provider_calls;
		const cpu_total_us = cpu_after.user + cpu_after.system;
		const wall_ms = Number(wall_end - wall_start) / 1e6;
		const cpu_user_ms = cpu_after.user / 1000;
		const cpu_system_ms = cpu_after.system / 1000;
		const cpu_total_ms = cpu_total_us / 1000;
		const cpu_us_per_request = total_requests > 0 ? cpu_total_us / total_requests : 0;
		const wasm_growth = wasm_memory_after - wasm_memory_before;

		console.log(
			`evm_browser: node runtime test passed ` +
			`(completed=${result.completed}, failed=${result.failed}, ` +
			`http=${fixture.stats.httpRequests}, http_aborted=${fixture.stats.httpAborted}, ` +
			`ws_connections=${fixture.stats.wsConnections}, ws_messages=${fixture.stats.wsMessages}, ` +
			`provider_calls=${provider_calls})`,
		);
		console.log(
			`evm_browser: baseline wall_ms=${wall_ms.toFixed(1)} ` +
			`cpu_user_ms=${cpu_user_ms.toFixed(1)} cpu_system_ms=${cpu_system_ms.toFixed(1)} ` +
			`cpu_total_ms=${cpu_total_ms.toFixed(1)} cpu_us_per_request=${cpu_us_per_request.toFixed(1)} ` +
			`requests=${total_requests} ` +
			`wasm_memory_before=${wasm_memory_before} wasm_memory_after=${wasm_memory_after} ` +
			`wasm_growth=${wasm_growth} ` +
			`process_rss_before=${memory_before.rss} process_rss_after=${memory_after.rss}`,
		);
	} finally {
		await fixture.close();
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
