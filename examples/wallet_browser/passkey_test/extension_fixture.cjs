// Opt-in MV3 extension-page fixture for passkey registration and explicit
// extension-default RP assertion. Chromium derives the extension RP ID as the
// serialized extension origin (`chrome-extension://<id>`), isolated from web
// origins. Registration pins getPublicKey SPKI and rawId; no CDP credential
// retrieval or private key material is used. The manifest key and expected
// extension ID are pinned test values; no real credential is involved.
"use strict";

const fs = require("fs");
const path = require("path");
const { createHash, webcrypto } = require("node:crypto");

const {
	HERE,
	ASSERTION_JS,
	PAGE_JS,
	CDP_TIMEOUT_MS,
	delay,
	decode_b64url,
	authenticator_sign_count,
	b64url,
} = require("./brave_support.cjs");

const EXTENSION_PAGE_JS = path.join(HERE, "extension_page.js");
const EXTENSION_KEY = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEgFdZN/bQ+LNM2BJwbYiHzluqatNdJrxu/74UCnCcTBbKoIqMZZgjSjsQitNmQBgLPvh95rPAwQlAM5jql7bjpw==";
const EXPECTED_EXTENSION_ID = "gmkgobneojeaphkjemfopjkanmjdklgd";
const EXPECTED_EXTENSION_ORIGIN = `chrome-extension://${EXPECTED_EXTENSION_ID}`;
const EXPECTED_EXTENSION_RP_ID = EXPECTED_EXTENSION_ORIGIN;
const P256_SPKI_PREFIX = Buffer.from(
	"3059301306072a8648ce3d020106082a8648ce3d030107034200",
	"hex",
);
const REGISTRATION_CHECKS = [
	"typePublicKey", "clientDataType", "challengeMatch", "originMatch",
	"crossOriginOk", "credentialIdPresent", "attestationPresent",
	"publicKeyPresent",
];
const ASSERTION_CHECKS = [
	"credentialIdMatch", "clientDataType", "challengeMatch", "originMatch",
	"crossOriginOk", "rpIdHashMatch", "upSet", "uvSet", "signatureValid",
];

function extension_id_from_key(key) {
	const der = Buffer.from(key, "base64");
	if (der.length === 0) {
		throw new Error("empty extension manifest key");
	}
	const digest = createHash("sha256").update(der).digest();
	let id = "";
	for (let i = 0; i < 16; i += 1) {
		id += String.fromCharCode(97 + (digest[i] >> 4));
		id += String.fromCharCode(97 + (digest[i] & 0x0f));
	}
	return id;
}

function prepare_extension(extension_dir) {
	if (extension_id_from_key(EXTENSION_KEY) !== EXPECTED_EXTENSION_ID) {
		throw new Error("pinned extension manifest key does not match expected extension ID");
	}
	fs.mkdirSync(extension_dir, { recursive: true });
	const manifest = {
		manifest_version: 3,
		name: "onaz passkey extension fixture",
		version: "0.0.1",
		key: EXTENSION_KEY,
	};
	const page_html = [
		"<!doctype html>",
		"<meta charset=\"utf-8\">",
		"<title>onaz passkey extension test</title>",
		"<script src=\"passkey_assertion.js\"></script>",
		"<script src=\"page.js\"></script>",
		"<script src=\"extension_page.js\"></script>",
	].join("\n");
	fs.writeFileSync(
		path.join(extension_dir, "manifest.json"),
		`${JSON.stringify(manifest, null, 2)}\n`,
	);
	fs.writeFileSync(path.join(extension_dir, "page.html"), `${page_html}\n`);
	fs.copyFileSync(ASSERTION_JS, path.join(extension_dir, "passkey_assertion.js"));
	fs.copyFileSync(PAGE_JS, path.join(extension_dir, "page.js"));
	fs.copyFileSync(EXTENSION_PAGE_JS, path.join(extension_dir, "extension_page.js"));
}

async function open_extension_page(cdp, url, timeout_ms) {
	const deadline = Date.now() + timeout_ms;
	let last_error = "";
	while (Date.now() < deadline) {
		try {
			const navigation = await cdp.send("Page.navigate", { url });
			if (navigation.errorText) {
				last_error = navigation.errorText;
			} else {
				for (let i = 0; i < 80 && Date.now() < deadline; i += 1) {
					const evaluated = await cdp.send("Runtime.evaluate", {
						expression: "JSON.stringify({" +
							"href: location.href," +
							"ready: document.readyState," +
							"hasFns: typeof window.__runExtensionRegistration === 'function' && " +
							"typeof window.__runExtensionAssertion === 'function'" +
							"})",
						returnByValue: true,
					});
					if (!evaluated.exceptionDetails && evaluated.result &&
						typeof evaluated.result.value === "string") {
						const state = JSON.parse(evaluated.result.value);
						if (state.href === url && state.ready === "complete" && state.hasFns === true) {
							return;
						}
					}
					await delay(25);
				}
			}
		} catch (err) {
			last_error = err && err.message ? err.message : String(err);
		}
		await delay(100);
	}
	throw new Error(`timeout opening extension page${last_error ? `: ${last_error}` : ""}`);
}

async function evaluate_async(cdp, expression, timeout_ms) {
	const evaluated = await cdp.send("Runtime.evaluate", {
		expression,
		awaitPromise: true,
		returnByValue: true,
		userGesture: true,
	}, timeout_ms);
	if (evaluated.exceptionDetails) {
		throw new Error(`extension page exception: ${JSON.stringify(evaluated.exceptionDetails)}`);
	}
	const report = evaluated.result && evaluated.result.value;
	if (!report || typeof report !== "object") {
		throw new Error("missing extension page report");
	}
	return report;
}

function validate_report_checks(report, expected_origin, required_checks, label) {
	if (!report || report.ok !== true) {
		throw new Error(`${label} failed: ${JSON.stringify(report)}`);
	}
	if (report.origin !== expected_origin) {
		throw new Error(`unexpected ${label} origin: ${report.origin}`);
	}
	for (const key of required_checks) {
		if (!report.checks || report.checks[key] !== true) {
			throw new Error(`${label} check failed: ${key}`);
		}
	}
}

async function parse_registration_spki(spki_value) {
	if (typeof spki_value !== "string" || spki_value.length === 0) {
		throw new Error("registration response has no public key SPKI");
	}
	const spki = Buffer.from(decode_b64url(spki_value));
	const expected_length = P256_SPKI_PREFIX.length + 65;
	if (spki.length !== expected_length ||
		!spki.subarray(0, P256_SPKI_PREFIX.length).equals(P256_SPKI_PREFIX) ||
		spki[P256_SPKI_PREFIX.length] !== 0x04) {
		throw new Error("unexpected registration P-256 SPKI public key");
	}
	const point = spki.subarray(P256_SPKI_PREFIX.length);
	const x = Buffer.from(point.subarray(1, 33));
	const y = Buffer.from(point.subarray(33, 65));
	const public_jwk = {
		kty: "EC",
		crv: "P-256",
		x: x.toString("base64url"),
		y: y.toString("base64url"),
		ext: true,
	};
	try {
		await webcrypto.subtle.importKey(
			"jwk",
			public_jwk,
			{ name: "ECDSA", namedCurve: "P-256" },
			false,
			["verify"],
		);
	} catch (err) {
		throw new Error(`registration public key import failed: ${err.message || err}`);
	}
	return {
		public_key_bytes: new Uint8Array(point),
		public_jwk,
	};
}

async function run_extension_phase({ cdp, verifier }) {
	const extension_url = `${EXPECTED_EXTENSION_ORIGIN}/page.html`;
	await open_extension_page(cdp, extension_url, CDP_TIMEOUT_MS);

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
	const authenticator_id = authenticator.authenticatorId;
	if (typeof authenticator_id !== "string" || authenticator_id.length === 0) {
		throw new Error("missing extension virtual authenticator ID");
	}

	const registration_challenge = new Uint8Array(32);
	const registration_user_handle = new Uint8Array(16);
	webcrypto.getRandomValues(registration_challenge);
	webcrypto.getRandomValues(registration_user_handle);
	const registration_config = {
		challenge: b64url(registration_challenge),
		userHandle: b64url(registration_user_handle),
		expectedOrigin: EXPECTED_EXTENSION_ORIGIN,
	};
	const registration_report = await evaluate_async(
		cdp,
		`window.__runExtensionRegistration(${JSON.stringify(registration_config)})`,
		CDP_TIMEOUT_MS,
	);
	validate_report_checks(
		registration_report,
		EXPECTED_EXTENSION_ORIGIN,
		REGISTRATION_CHECKS,
		"extension registration",
	);

	if (typeof registration_report.credentialId !== "string" ||
		registration_report.credentialId.length === 0) {
		throw new Error("missing registration credential ID");
	}
	const credential_id_bytes = decode_b64url(registration_report.credentialId);
	if (credential_id_bytes.length === 0 || credential_id_bytes.length > 1024) {
		throw new Error("unexpected registration credential ID length");
	}
	const registration_key = await parse_registration_spki(registration_report.publicKeySpki);
	const previous_sign_count = 0;

	const assertion_challenge = new Uint8Array(32);
	webcrypto.getRandomValues(assertion_challenge);
	const expected_rp_id_hash = new Uint8Array(await webcrypto.subtle.digest(
		"SHA-256",
		Buffer.from(EXPECTED_EXTENSION_RP_ID, "utf8"),
	));
	const assertion_config = {
		challenge: b64url(assertion_challenge),
		credentialId: b64url(credential_id_bytes),
		expectedOrigin: EXPECTED_EXTENSION_ORIGIN,
		expectedRpIdHash: b64url(expected_rp_id_hash),
		publicJwk: registration_key.public_jwk,
	};
	const assertion_report = await evaluate_async(
		cdp,
		`window.__runExtensionAssertion(${JSON.stringify(assertion_config)})`,
		CDP_TIMEOUT_MS,
	);
	validate_report_checks(
		assertion_report,
		EXPECTED_EXTENSION_ORIGIN,
		ASSERTION_CHECKS,
		"extension assertion",
	);
	if (!assertion_report.assertion || typeof assertion_report.assertion !== "object") {
		throw new Error("missing extension assertion fields for Odin verifier");
	}
	const response = {
		credentialId: decode_b64url(assertion_report.assertion.credentialId),
		authenticatorData: decode_b64url(assertion_report.assertion.authenticatorData),
		clientDataJSON: decode_b64url(assertion_report.assertion.clientDataJSON),
		signature: decode_b64url(assertion_report.assertion.signature),
	};
	const trusted = {
		rpIdHash: expected_rp_id_hash,
		origin: EXPECTED_EXTENSION_ORIGIN,
		challenge: assertion_challenge,
		credentialId: credential_id_bytes,
		previousSignCount: previous_sign_count,
		userVerificationRequired: true,
		counterStrict: false,
	};
	const registration = {
		publicKeyBytes: registration_key.public_key_bytes,
	};
	const odin_success = verifier.verify({ trusted, registration, response });
	const assertion_sign_count = authenticator_sign_count(response.authenticatorData);
	if (odin_success.error !== 0 || !odin_success.user_present ||
		!odin_success.user_verified || (odin_success.flags & 0x05) !== 0x05 ||
		odin_success.sign_count !== assertion_sign_count) {
		throw new Error(`Odin verifier rejected valid extension assertion: ${JSON.stringify(odin_success)}`);
	}
	const wrong_challenge = trusted.challenge.slice();
	wrong_challenge[0] ^= 0xff;
	const mismatch = verifier.verify({
		trusted: { ...trusted, challenge: wrong_challenge },
		registration,
		response,
	});
	if (mismatch.error !== verifier.challengeMismatchCode()) {
		throw new Error(`Odin extension challenge rejection mismatch: ${JSON.stringify(mismatch)}`);
	}
	const mutated_signature = response.signature.slice();
	mutated_signature[mutated_signature.length - 1] ^= 1;
	const mutated = verifier.verify({
		trusted,
		registration,
		response: { ...response, signature: mutated_signature },
	});
	if (mutated.error !== verifier.invalidSignatureCode()) {
		throw new Error(`Odin extension signature rejection mismatch: ${JSON.stringify(mutated)}`);
	}
	const mutated_credential_id = response.credentialId.slice();
	mutated_credential_id[0] ^= 1;
	const wrong_id = verifier.verify({
		trusted,
		registration,
		response: { ...response, credentialId: mutated_credential_id },
	});
	if (wrong_id.error !== verifier.credentialMismatchCode()) {
		throw new Error(`Odin extension credential ID rejection mismatch: ${JSON.stringify(wrong_id)}`);
	}

	return {
		ok: true,
		origin: EXPECTED_EXTENSION_ORIGIN,
		extensionId: EXPECTED_EXTENSION_ID,
		rpIdMatchesPinned: true,
		rpIdHashPinned: true,
		registration: {
			originMatchesPinned: true,
			credentialIdPinned: true,
			publicKeySpkiValid: true,
			checks: registration_report.checks,
			lengths: registration_report.lengths,
		},
		status: assertion_report.status,
		checks: assertion_report.checks,
		lengths: assertion_report.lengths,
		odin: {
			verified: true,
			userPresent: odin_success.user_present,
			userVerified: odin_success.user_verified,
			signCount: odin_success.sign_count,
			challengeRejected: true,
			mutatedSignatureRejected: true,
			mutatedCredentialIdRejected: true,
		},
	};
}

module.exports = {
	EXTENSION_KEY,
	EXPECTED_EXTENSION_ID,
	EXPECTED_EXTENSION_ORIGIN,
	EXPECTED_EXTENSION_RP_ID,
	extension_id_from_key,
	prepare_extension,
	run_extension_phase,
};
