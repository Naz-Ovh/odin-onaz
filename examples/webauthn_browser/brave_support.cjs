// Shared Brave/CDP/Odin-WASM support for the opt-in passkey integration
// fixtures. These helpers never start a browser or test on import.
"use strict";

const fs = require("fs");
const path = require("path");
const { spawn, spawnSync, execFileSync } = require("child_process");
const { webcrypto } = require("node:crypto");

const HERE = __dirname;
const REPO = path.resolve(HERE, "..", "..");
const ASSERTION_JS = path.join(REPO, "lib", "crypto", "webauthn", "browser", "passkey_assertion.js");
const PAGE_JS = path.join(HERE, "page.js");
const CDP_TIMEOUT_MS = 15000;
const TEST_TIMEOUT_MS = 60000;

function ensure_brave_available() {
	const result = spawnSync("brave-browser", ["--version"], { stdio: "ignore", timeout: 5000 });
	if (result.error) {
		if (result.error.code === "ENOENT") {
			throw new Error("brave-browser executable not found on PATH");
		}
		throw new Error(`brave-browser availability check failed: ${result.error.message}`);
	}
	if (result.status !== 0) {
		throw new Error(`brave-browser --version failed with status ${result.status}`);
	}
}

function delay(ms) {
	return new Promise((resolve) => setTimeout(resolve, ms));
}

function kill_brave(child) {
	return new Promise((resolve) => {
		if (!child || !child.pid || child.exitCode !== null || child.signalCode !== null) {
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
					// Already gone.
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

function launch_brave(profile, extra_args = []) {
	return spawn("brave-browser", [
		"--headless=new",
		`--user-data-dir=${profile}`,
		"--remote-debugging-port=0",
		"--remote-allow-origins=*",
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
		"--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1",
		...extra_args,
		"about:blank",
	], { stdio: "ignore", detached: true });
}

async function wait_devtools_port(profile, child, timeout_ms) {
	const port_file = path.join(profile, "DevToolsActivePort");
	const deadline = Date.now() + timeout_ms;
	for (;;) {
		if (child.exitCode !== null || child.signalCode !== null) {
			throw new Error("Brave exited before opening the DevTools endpoint");
		}
		try {
			const text = fs.readFileSync(port_file, "utf8");
			const port = Number(text.split("\n")[0].trim());
			if (Number.isSafeInteger(port) && port > 0 && port <= 65535) {
				return port;
			}
		} catch (_err) {
			// Port file is written once the browser is ready.
		}
		if (Date.now() > deadline) {
			throw new Error("timeout waiting for Brave DevTools port");
		}
		await delay(25);
	}
}

async function wait_page_ws(port, timeout_ms) {
	const deadline = Date.now() + timeout_ms;
	for (;;) {
		try {
			const response = await fetch(`http://127.0.0.1:${port}/json/list`);
			const targets = await response.json();
			const page = targets.find((target) => target.type === "page" &&
				typeof target.webSocketDebuggerUrl === "string");
			if (page) {
				return page.webSocketDebuggerUrl;
			}
		} catch (_err) {
			// DevTools HTTP endpoint may need another moment.
		}
		if (Date.now() > deadline) {
			throw new Error("timeout waiting for Brave page target");
		}
		await delay(25);
	}
}

class Cdp {
	constructor(ws) {
		this.ws = ws;
		this.next_id = 1;
		this.pending = new Map();
		this.listeners = new Map();
		ws.addEventListener("message", (event) => this.on_message(event.data));
		ws.addEventListener("close", () => this.reject_all(new Error("CDP socket closed")));
		ws.addEventListener("error", () => this.reject_all(new Error("CDP socket error")));
	}

	reject_all(err) {
		for (const entry of this.pending.values()) {
			clearTimeout(entry.timer);
			entry.reject(err);
		}
		this.pending.clear();
	}

	on_message(data) {
		let message;
		try {
			message = JSON.parse(String(data));
		} catch (_err) {
			return;
		}
		if (typeof message.id === "number") {
			const entry = this.pending.get(message.id);
			if (!entry) {
				return;
			}
			this.pending.delete(message.id);
			clearTimeout(entry.timer);
			if (message.error) {
				entry.reject(new Error(`CDP ${entry.method}: ${message.error.message || "error"} ${message.error.data || ""}`));
			} else {
				entry.resolve(message.result || {});
			}
			return;
		}
		if (typeof message.method === "string") {
			const entries = this.listeners.get(message.method);
			if (!entries) {
				return;
			}
			this.listeners.delete(message.method);
			for (const entry of entries) {
				entry(message.params || {});
			}
		}
	}

	send(method, params = {}, timeout_ms = CDP_TIMEOUT_MS) {
		const id = this.next_id;
		this.next_id += 1;
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => {
				this.pending.delete(id);
				reject(new Error(`CDP timeout: ${method}`));
			}, timeout_ms);
			this.pending.set(id, { resolve, reject, timer, method });
			try {
				this.ws.send(JSON.stringify({ id, method, params }));
			} catch (err) {
				this.pending.delete(id);
				clearTimeout(timer);
				reject(err);
			}
		});
	}

	wait_event(method, timeout_ms = CDP_TIMEOUT_MS) {
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => {
				const entries = this.listeners.get(method);
				if (entries) {
					const next = entries.filter((entry) => entry !== wrapped);
					if (next.length > 0) {
						this.listeners.set(method, next);
					} else {
						this.listeners.delete(method);
					}
				}
				reject(new Error(`CDP event timeout: ${method}`));
			}, timeout_ms);
			const wrapped = (params) => {
				clearTimeout(timer);
				resolve(params);
			};
			const entries = this.listeners.get(method);
			if (entries) {
				entries.push(wrapped);
			} else {
				this.listeners.set(method, [wrapped]);
			}
		});
	}

	close() {
		this.reject_all(new Error("CDP closed by test"));
		try {
			this.ws.close();
		} catch (_err) {
			// Already closed.
		}
	}
}

function connect_cdp(url) {
	return new Promise((resolve, reject) => {
		const ws = new WebSocket(url);
		const timer = setTimeout(() => {
			try {
				ws.close();
			} catch (_err) {
				// Already closed.
			}
			reject(new Error("timeout connecting to Brave DevTools"));
		}, CDP_TIMEOUT_MS);
		ws.addEventListener("open", () => {
			clearTimeout(timer);
			resolve(new Cdp(ws));
		}, { once: true });
		ws.addEventListener("error", () => {
			clearTimeout(timer);
			reject(new Error("Brave DevTools WebSocket error"));
		}, { once: true });
	});
}

function build_verifier_wasm(out_path) {
	const result = spawnSync(process.execPath, [
		path.join(HERE, "build_wasm.cjs"),
		"--strict",
		"--out",
		out_path,
	], { stdio: "inherit" });
	if (result.status !== 0) {
		throw new Error(`passkey verifier build failed (status ${result.status})`);
	}
}

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

function load_odin_verifier(wasm_path) {
	globalThis.window = globalThis;
	globalThis.document = globalThis.document || {
		getElementById: () => undefined,
		hidden: false,
		title: "",
	};
	require(path.join(odin_root(), "core", "sys", "wasm", "js", "odin.js"));
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const module = new WebAssembly.Module(fs.readFileSync(wasm_path));
	const instance = new WebAssembly.Instance(module, base_imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	exports._start();
	const context_ptr = () => exports.default_context_ptr();
	const alloc = (bytes) => {
		if (bytes.length === 0) {
			return { ptr: 0, len: 0 };
		}
		const ptr = exports.passkey_test_alloc(bytes.length, context_ptr()) >>> 0;
		if (ptr === 0) {
			throw new Error("passkey_test_alloc failed");
		}
		new Uint8Array(wmi.memory.buffer, ptr, bytes.length).set(bytes);
		return { ptr, len: bytes.length };
	};
	const release = (buffer) => {
		if (buffer.ptr !== 0) {
			exports.passkey_test_free(buffer.ptr, buffer.len, context_ptr());
		}
	};
	const verify = ({ trusted, registration, response }) => {
		const buffers = [];
		try {
			const pub = alloc(registration.publicKeyBytes);
			const rp_hash = alloc(trusted.rpIdHash);
			const origin = alloc(Buffer.from(trusted.origin, "utf8"));
			const challenge = alloc(trusted.challenge);
			const expected_credential_id = alloc(trusted.credentialId);
			const assertion_credential_id = alloc(response.credentialId);
			const auth = alloc(response.authenticatorData);
			const client = alloc(response.clientDataJSON);
			const signature = alloc(response.signature);
			const out = alloc(new Uint8Array(8));
			buffers.push(
				pub, rp_hash, origin, challenge, expected_credential_id,
				assertion_credential_id, auth, client, signature, out,
			);
			const error = exports.passkey_test_verify(
				pub.ptr, pub.len,
				rp_hash.ptr, rp_hash.len,
				origin.ptr, origin.len,
				challenge.ptr, challenge.len,
				expected_credential_id.ptr, expected_credential_id.len,
				assertion_credential_id.ptr, assertion_credential_id.len,
				trusted.previousSignCount,
				trusted.userVerificationRequired ? 1 : 0,
				trusted.counterStrict ? 1 : 0,
				auth.ptr, auth.len,
				client.ptr, client.len,
				signature.ptr, signature.len,
				out.ptr,
				context_ptr(),
			);
			const result_bytes = new Uint8Array(8);
			result_bytes.set(new Uint8Array(wmi.memory.buffer, out.ptr, 8));
			return {
				error,
				flags: result_bytes[0],
				user_present: result_bytes[1] !== 0,
				user_verified: result_bytes[2] !== 0,
				sign_count: (result_bytes[4] |
					(result_bytes[5] << 8) |
					(result_bytes[6] << 16) |
					(result_bytes[7] << 24)) >>> 0,
			};
		} finally {
			for (const buffer of buffers.reverse()) {
				release(buffer);
			}
		}
	};
	return {
		verify,
		challengeMismatchCode: () => exports.passkey_test_challenge_mismatch_code(context_ptr()),
		invalidSignatureCode: () => exports.passkey_test_invalid_signature_code(context_ptr()),
		credentialMismatchCode: () => exports.passkey_test_credential_mismatch_code(context_ptr()),
	};
}

function decode_b64url(value) {
	return new Uint8Array(Buffer.from(value, "base64url"));
}

function uncompressed_public_key(public_jwk) {
	const x = Buffer.from(public_jwk.x, "base64url");
	const y = Buffer.from(public_jwk.y, "base64url");
	if (x.length !== 32 || y.length !== 32) {
		throw new Error("unexpected P-256 public key coordinates");
	}
	return new Uint8Array(Buffer.concat([Buffer.from([0x04]), x, y]));
}

function authenticator_sign_count(auth_data) {
	return ((auth_data[33] << 24) | (auth_data[34] << 16) |
		(auth_data[35] << 8) | auth_data[36]) >>> 0;
}

function b64url(bytes) {
	return Buffer.from(bytes).toString("base64url");
}

function b64(bytes) {
	return Buffer.from(bytes).toString("base64");
}

async function make_dummy_material() {
	const pair = await webcrypto.subtle.generateKey(
		{ name: "ECDSA", namedCurve: "P-256" },
		true,
		["sign", "verify"],
	);
	const pkcs8 = new Uint8Array(await webcrypto.subtle.exportKey("pkcs8", pair.privateKey));
	const public_jwk = await webcrypto.subtle.exportKey("jwk", pair.publicKey);
	const challenge = new Uint8Array(32);
	const credential_id = new Uint8Array(32);
	const user_handle = new Uint8Array(16);
	webcrypto.getRandomValues(challenge);
	webcrypto.getRandomValues(credential_id);
	webcrypto.getRandomValues(user_handle);
	return { pkcs8, public_jwk, challenge, credential_id, user_handle };
}

module.exports = {
	HERE,
	REPO,
	ASSERTION_JS,
	PAGE_JS,
	CDP_TIMEOUT_MS,
	TEST_TIMEOUT_MS,
	ensure_brave_available,
	delay,
	kill_brave,
	launch_brave,
	wait_devtools_port,
	wait_page_ws,
	Cdp,
	connect_cdp,
	build_verifier_wasm,
	odin_root,
	load_odin_verifier,
	decode_b64url,
	uncompressed_public_key,
	authenticator_sign_count,
	b64url,
	b64,
	make_dummy_material,
};
