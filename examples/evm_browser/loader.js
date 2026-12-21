// Browser sample loader: wires Odin's js_wasm32 runtime, the rpc host bridge
// and the sample's small evm_sample import module. No secrets are stored here.
"use strict";

(function () {
	function fixture_promise(behavior) {
		return new Promise((resolve, reject) => {
			const finish = () => {
				if (behavior.error) {
					const error = new Error(behavior.error.message);
					error.code = behavior.error.code;
					if (behavior.error.data !== undefined) {
						error.data = behavior.error.data;
					}
					reject(error);
					return;
				}
				resolve(behavior.result);
			};
			if (behavior.delay > 0) {
				setTimeout(finish, behavior.delay);
			} else {
				Promise.resolve().then(finish);
			}
		});
	}

	function create_fixture_provider() {
		return {
			request({ method }) {
				switch (method) {
				case "eth_chainId":
					return fixture_promise({ result: "0x7a69" });
				case "eth_blockNumber":
					return fixture_promise({ delay: 20, result: "0x10" });
				case "eth_getBalance":
					return fixture_promise({ delay: 160, result: "0xde0b6b3a7640000" });
				case "eth_fixture_slow":
					return fixture_promise({ delay: 120, result: "0x1" });
				case "eth_fixture_reject":
					return fixture_promise({
						error: { code: 4001, message: "User rejected", data: "0x" },
					});
				default:
					return fixture_promise({
						error: { code: -32601, message: "method not found" },
					});
				}
			},
		};
	}

	async function main() {
		const output = document.getElementById("output");
		const log = (text) => {
			console.log(text);
			if (output) {
				output.textContent += text + "\n";
			}
		};
		try {
			const params = new URLSearchParams(window.location.search);
			const http_base = `${window.location.protocol}//${window.location.host}`;
			const ws_base = `${window.location.protocol === "https:" ? "wss:" : "ws:"}//${window.location.host}`;
			// Signed lifecycle traffic never honours query URL overrides: it is
			// restricted to the same-origin loopback fixture path only.
			const loopback = (window.location.protocol === "http:" ||
				window.location.protocol === "https:") &&
				["127.0.0.1", "localhost", "::1", "[::1]"].includes(window.location.hostname);
			const tx_url = loopback ? `${http_base}/rpc` : "";
			const urls = [
				params.get("fetch") || `${http_base}/rpc`,
				params.get("fetchBig") || `${http_base}/rpc-big`,
				params.get("fetch500") || `${http_base}/rpc-status500`,
				params.get("ws") || `${ws_base}/ws`,
				tx_url,
			];
			// Local fixture provider only, explicitly opted in with
			// ?provider=fixture. Never auto-use an installed wallet provider.
			const provider_mode = params.get("provider") === "fixture";
			const injected = provider_mode ? create_fixture_provider() : null;
			const has_provider = provider_mode;
			const wasm_path = params.get("wasm") || "/evm_browser.wasm";

			const wmi = new window.odin.WasmMemoryInterface();
			wmi.setIntSize(4);
			const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
			const host_options = { provider: injected };
			const host_imports = window.onazRpcHost.create_imports(wmi, host_options);

			let resolve_done;
			const done = new Promise((resolve) => {
				resolve_done = resolve;
			});
			const encoder = new TextEncoder();
			const sample_imports = {
				sample_config_url(kind, ptr, cap) {
					const value = urls[kind];
					if (typeof value !== "string") {
						return 0;
					}
					if (kind === 4 && value.length > 0 && !host_options.fetch) {
						// Opt-in client activation: only the exact fixture tx URL gets
						// redirect:'error'; unrelated URLs pass through untouched.
						const native_fetch = typeof globalThis.fetch === "function"
							? globalThis.fetch.bind(globalThis)
							: null;
						host_options.fetch = (url, init) => {
							if (typeof native_fetch !== "function") {
								return Promise.reject(new TypeError("fetch is unavailable"));
							}
							if (url !== tx_url) {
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
					return has_provider ? 1 : 0;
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

			const response = await fetch(wasm_path);
			if (!response.ok) {
				throw new Error(`wasm fetch failed: ${response.status}`);
			}
			const bytes = await response.arrayBuffer();
			const imports = {
				...base_imports,
				...host_imports,
				evm_sample: sample_imports,
			};
			const instantiated = await WebAssembly.instantiate(bytes, imports);
			const exports = instantiated.instance.exports;
			wmi.setExports(exports);
			wmi.setMemory(exports.memory);

			let timer;
			const timeout = new Promise((_, reject) => {
				timer = setTimeout(() => reject(new Error("sample timed out")), 5000);
			});
			let shutdown_done = false;
			const shutdown = () => {
				if (shutdown_done) {
					return;
				}
				shutdown_done = true;
				if (exports.onaz_evm_sample_shutdown) {
					exports.onaz_evm_sample_shutdown(exports.default_context_ptr());
				}
			};
			exports._start();
			let result;
			try {
				result = await Promise.race([done, timeout]);
			} finally {
				clearTimeout(timer);
				shutdown();
			}
			log(`result: ok=${result.ok} completed=${result.completed} failed=${result.failed}`);
			if (!result.ok) {
				log("evm_browser: sample reported failures");
			}
		} catch (err) {
			log(`evm_browser error: ${err && err.message ? err.message : String(err)}`);
		}
	}

	window.addEventListener("DOMContentLoaded", main);
})();
