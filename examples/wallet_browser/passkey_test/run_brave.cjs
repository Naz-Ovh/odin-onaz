// Opt-in real Brave WebAuthn integration test for the committed
// lib/chain/wallet/browser/passkey_assertion.js helper. It uses a fresh
// disposable profile, localhost only, a CDP virtual authenticator with a dummy
// P-256 credential and WebCrypto verification. No external sites or real users.
// Usage: node examples/wallet_browser/passkey_test/run_brave.cjs --opt-in
"use strict";

const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { spawn, spawnSync, execFileSync } = require("child_process");
const { webcrypto } = require("node:crypto");

const HERE = __dirname;
const REPO = path.resolve(HERE, "..", "..", "..");
const ASSERTION_JS = path.join(REPO, "lib", "chain", "wallet", "browser", "passkey_assertion.js");
const PAGE_JS = path.join(HERE, "page.js");
const CDP_TIMEOUT_MS = 15000;
const TEST_TIMEOUT_MS = 45000;
const RP_ID = "localhost";

function usage() {
	console.error("usage: node examples/wallet_browser/passkey_test/run_brave.cjs --opt-in");
}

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

function launch_brave(profile) {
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
				sign_count: result_bytes[4] |
					(result_bytes[5] << 8) |
					(result_bytes[6] << 16) |
					(result_bytes[7] << 24),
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

function start_fixture_server() {
	const index_html = [
		"<!doctype html>",
		"<meta charset=\"utf-8\">",
		"<title>onaz passkey assertion test</title>",
		"<script src=\"/passkey_assertion.js\"></script>",
		"<script src=\"/page.js\"></script>",
	].join("\n");
	const assertion_source = fs.readFileSync(ASSERTION_JS);
	const page_source = fs.readFileSync(PAGE_JS);
	const server = http.createServer((req, res) => {
		if (req.method !== "GET") {
			res.writeHead(405);
			res.end();
			return;
		}
		const pathname = new URL(req.url, "http://localhost").pathname;
		let body = null;
		let content_type = "text/plain; charset=utf-8";
		if (pathname === "/") {
			body = Buffer.from(index_html, "utf8");
			content_type = "text/html; charset=utf-8";
		} else if (pathname === "/passkey_assertion.js") {
			body = assertion_source;
			content_type = "text/javascript; charset=utf-8";
		} else if (pathname === "/page.js") {
			body = page_source;
			content_type = "text/javascript; charset=utf-8";
		}
		if (!body) {
			res.writeHead(404, { "content-type": "text/plain; charset=utf-8" });
			res.end("not found");
			return;
		}
		res.writeHead(200, {
			"content-type": content_type,
			"content-length": body.byteLength,
			"cache-control": "no-store",
			"x-content-type-options": "nosniff",
			"content-security-policy": "default-src 'none'; script-src 'self'",
		});
		res.end(body);
	});
	return new Promise((resolve, reject) => {
		server.once("error", reject);
		server.listen(0, "127.0.0.1", () => {
			resolve({ server, port: server.address().port });
		});
	});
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

function validate_report(report, expected_origin) {
	if (!report || report.ok !== true) {
		throw new Error(`passkey assertion failed: ${JSON.stringify(report)}`);
	}
	if (report.origin !== expected_origin) {
		throw new Error(`unexpected assertion origin: ${report.origin}`);
	}
	const required = [
		"credentialIdMatch", "clientDataType", "challengeMatch", "originMatch",
		"crossOriginOk", "rpIdHashMatch", "upSet", "uvSet", "signatureValid",
	];
	for (const key of required) {
		if (!report.checks || report.checks[key] !== true) {
			throw new Error(`passkey assertion check failed: ${key}`);
		}
	}
}

async function main() {
	const args = process.argv.slice(2);
	if (args.length !== 1 || args[0] !== "--opt-in") {
		usage();
		process.exit(2);
	}
	ensure_brave_available();
	const temp_root = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-passkey-brave-"));
	const profile = path.join(temp_root, "profile");
	fs.mkdirSync(profile, { recursive: true });
	let server = null;
	let child = null;
	let cdp = null;
	let exit_code = 1;
	const deadline = setTimeout(() => {
		if (child) {
			try {
				process.kill(-child.pid, "SIGKILL");
			} catch (_err) {
				// Already gone.
			}
		}
	}, TEST_TIMEOUT_MS);
	try {
		const fixture = await start_fixture_server();
		server = fixture.server;
		const page_url = `http://localhost:${fixture.port}/`;
		const expected_origin = `http://localhost:${fixture.port}`;
		const material = await make_dummy_material();
		const verifier_wasm = path.join(temp_root, "passkey_verify.wasm");
		build_verifier_wasm(verifier_wasm);
		const verifier = load_odin_verifier(verifier_wasm);
		child = launch_brave(profile);
		const devtools_port = await wait_devtools_port(profile, child, CDP_TIMEOUT_MS);
		const ws_url = await wait_page_ws(devtools_port, CDP_TIMEOUT_MS);
		cdp = await connect_cdp(ws_url);
		await cdp.send("Runtime.enable");
		await cdp.send("Page.enable");
		await cdp.send("WebAuthn.enable", { enableUI: false });
		const authenticator = await cdp.send("WebAuthn.addVirtualAuthenticator", {
			options: {
				protocol: "ctap2",
				transport: "usb",
				hasResidentKey: true,
				hasUserVerification: true,
				isUserVerified: true,
				automaticPresenceSimulation: true,
			},
		});
		await cdp.send("WebAuthn.addCredential", {
			authenticatorId: authenticator.authenticatorId,
			credential: {
				credentialId: b64(material.credential_id),
				isResidentCredential: true,
				rpId: RP_ID,
				privateKey: b64(material.pkcs8),
				userHandle: b64(material.user_handle),
				signCount: 0,
			},
		});
		const loaded = cdp.wait_event("Page.loadEventFired", CDP_TIMEOUT_MS);
		const navigation = await cdp.send("Page.navigate", { url: page_url });
		if (navigation.errorText) {
			throw new Error(`page navigation failed: ${navigation.errorText}`);
		}
		await loaded;
		const config = {
			challenge: b64url(material.challenge),
			credentialId: b64url(material.credential_id),
			rpId: RP_ID,
			expectedOrigin: expected_origin,
			publicJwk: material.public_jwk,
		};
		const evaluated = await cdp.send("Runtime.evaluate", {
			expression: `window.__runPasskeyTest(${JSON.stringify(config)})`,
			awaitPromise: true,
			returnByValue: true,
			userGesture: true,
		}, TEST_TIMEOUT_MS);
		if (evaluated.exceptionDetails) {
			throw new Error(`page exception: ${JSON.stringify(evaluated.exceptionDetails)}`);
		}
		const report = evaluated.result && evaluated.result.value;
		validate_report(report, expected_origin);
		if (!report.assertion || typeof report.assertion !== "object") {
			throw new Error("missing dummy assertion fields for Odin verifier");
		}
		const response = {
			credentialId: decode_b64url(report.assertion.credentialId),
			authenticatorData: decode_b64url(report.assertion.authenticatorData),
			clientDataJSON: decode_b64url(report.assertion.clientDataJSON),
			signature: decode_b64url(report.assertion.signature),
		};
		const trusted = {
			rpIdHash: new Uint8Array(await webcrypto.subtle.digest(
				"SHA-256",
				Buffer.from(RP_ID, "utf8"),
			)),
			origin: expected_origin,
			challenge: material.challenge,
			credentialId: material.credential_id,
			previousSignCount: 0,
			userVerificationRequired: true,
			counterStrict: false,
		};
		const registration = {
			publicKeyBytes: uncompressed_public_key(material.public_jwk),
		};
		const odin_success = verifier.verify({ trusted, registration, response });
		if (odin_success.error !== 0 || !odin_success.user_present ||
			!odin_success.user_verified || (odin_success.flags & 0x05) !== 0x05 ||
			odin_success.sign_count !== authenticator_sign_count(response.authenticatorData)) {
			throw new Error(`Odin verifier rejected valid assertion: ${JSON.stringify(odin_success)}`);
		}
		const wrong_challenge = trusted.challenge.slice();
		wrong_challenge[0] ^= 0xff;
		const mismatch = verifier.verify({
			trusted: { ...trusted, challenge: wrong_challenge },
			registration,
			response,
		});
		if (mismatch.error !== verifier.challengeMismatchCode()) {
			throw new Error(`Odin verifier challenge rejection mismatch: ${JSON.stringify(mismatch)}`);
		}
		const mutated_signature = response.signature.slice();
		mutated_signature[mutated_signature.length - 1] ^= 1;
		const mutated = verifier.verify({
			trusted,
			registration,
			response: { ...response, signature: mutated_signature },
		});
		if (mutated.error !== verifier.invalidSignatureCode()) {
			throw new Error(`Odin verifier signature rejection mismatch: ${JSON.stringify(mutated)}`);
		}
		const mutated_credential_id = response.credentialId.slice();
		mutated_credential_id[0] ^= 1;
		const wrong_id = verifier.verify({
			trusted,
			registration,
			response: { ...response, credentialId: mutated_credential_id },
		});
		if (wrong_id.error !== verifier.credentialMismatchCode()) {
			throw new Error(`Odin verifier credential ID rejection mismatch: ${JSON.stringify(wrong_id)}`);
		}
		console.log(JSON.stringify({
			ok: true,
			status: report.status,
			origin: report.origin,
			checks: report.checks,
			lengths: report.lengths,
			odin: {
				verified: true,
				userPresent: odin_success.user_present,
				userVerified: odin_success.user_verified,
				signCount: odin_success.sign_count,
				challengeRejected: true,
				mutatedSignatureRejected: true,
				mutatedCredentialIdRejected: true,
			},
			cleanup: true,
		}, null, 2));
		exit_code = 0;
	} finally {
		clearTimeout(deadline);
		if (cdp) {
			cdp.close();
		}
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
