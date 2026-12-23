// Opt-in real Brave WebAuthn integration test for the committed
// lib/chain/wallet/browser/passkey_assertion.js helper. It uses a fresh
// disposable profile, localhost plus a temporary MV3 extension page, CDP
// virtual authenticators with dummy P-256 credentials and WebCrypto
// verification. No external sites or real users.
// Usage: node examples/wallet_browser/passkey_test/run_brave.cjs --opt-in
"use strict";

const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { webcrypto } = require("node:crypto");

const {
	ASSERTION_JS,
	PAGE_JS,
	TEST_TIMEOUT_MS,
	ensure_brave_available,
	kill_brave,
	launch_brave,
	wait_devtools_port,
	wait_page_ws,
	connect_cdp,
	build_verifier_wasm,
	load_odin_verifier,
	decode_b64url,
	uncompressed_public_key,
	authenticator_sign_count,
	b64url,
	b64,
	make_dummy_material,
} = require("./brave_support.cjs");
const {
	prepare_extension,
	run_extension_phase,
} = require("./extension_fixture.cjs");

const RP_ID = "localhost";

function usage() {
	console.error("usage: node examples/wallet_browser/passkey_test/run_brave.cjs --opt-in");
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

async function run_loopback_phase({ cdp, verifier, material, page_url, expected_origin }) {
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
	const loaded = cdp.wait_event("Page.loadEventFired");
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
	return {
		report,
		odin_success,
		authenticatorId: authenticator.authenticatorId,
	};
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
	const extension_dir = path.join(temp_root, "extension");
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
		prepare_extension(extension_dir);
		const fixture = await start_fixture_server();
		server = fixture.server;
		const page_url = `http://localhost:${fixture.port}/`;
		const expected_origin = `http://localhost:${fixture.port}`;
		const material = await make_dummy_material();
		const verifier_wasm = path.join(temp_root, "passkey_verify.wasm");
		build_verifier_wasm(verifier_wasm);
		const verifier = load_odin_verifier(verifier_wasm);
		child = launch_brave(profile, [
			`--load-extension=${extension_dir}`,
			`--disable-extensions-except=${extension_dir}`,
		]);
		const devtools_port = await wait_devtools_port(profile, child, TEST_TIMEOUT_MS);
		const ws_url = await wait_page_ws(devtools_port, TEST_TIMEOUT_MS);
		cdp = await connect_cdp(ws_url);
		await cdp.send("Runtime.enable");
		await cdp.send("Page.enable");
		const loopback = await run_loopback_phase({
			cdp,
			verifier,
			material,
			page_url,
			expected_origin,
		});
		await cdp.send("WebAuthn.removeVirtualAuthenticator", {
			authenticatorId: loopback.authenticatorId,
		});
		const extension = await run_extension_phase({ cdp, verifier });
		const report = loopback.report;
		const odin_success = loopback.odin_success;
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
			extension,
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
