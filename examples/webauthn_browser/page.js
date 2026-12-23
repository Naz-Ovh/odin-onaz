// Browser-side fixture: exercises the committed passkey_assertion.js through
// the real navigator.credentials API and verifies the returned assertion with
// WebCrypto. It returns boolean checks, lengths and dummy assertion fields for
// the separate Odin WASM verifier; no private key or secret is returned.
"use strict";

function passkey_b64url_to_bytes(value) {
	if (typeof value !== "string") {
		throw new Error("base64url value must be a string");
	}
	const pad = value.length % 4 === 0 ? "" : "=".repeat(4 - (value.length % 4));
	const binary = atob(value.replace(/-/g, "+").replace(/_/g, "/") + pad);
	const out = new Uint8Array(binary.length);
	for (let i = 0; i < binary.length; i += 1) {
		out[i] = binary.charCodeAt(i);
	}
	return out;
}

function passkey_bytes_to_b64url(bytes) {
	let binary = "";
	for (let i = 0; i < bytes.length; i += 1) {
		binary += String.fromCharCode(bytes[i]);
	}
	return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function passkey_bytes_equal(a, b) {
	if (!(a instanceof Uint8Array) || !(b instanceof Uint8Array) ||
		a.length !== b.length) {
		return false;
	}
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] !== b[i]) {
			return false;
		}
	}
	return true;
}

function passkey_der_to_raw_ecdsa(signature) {
	if (!(signature instanceof Uint8Array) || signature.length < 8 ||
		signature[0] !== 0x30) {
		return null;
	}
	let pos = 1;
	let length = signature[pos];
	pos += 1;
	if (length & 0x80) {
		const count = length & 0x7f;
		if (count === 0 || count > 2 || pos + count > signature.length) {
			return null;
		}
		length = 0;
		for (let i = 0; i < count; i += 1) {
			length = (length << 8) | signature[pos];
			pos += 1;
		}
	}
	if (pos + length !== signature.length) {
		return null;
	}
	const read_integer = () => {
		if (pos + 2 > signature.length || signature[pos] !== 0x02) {
			return null;
		}
		pos += 1;
		const len = signature[pos];
		pos += 1;
		if (len === 0 || pos + len > signature.length) {
			return null;
		}
		let start = pos;
		const end = pos + len;
		pos = end;
		if (signature[start] === 0 && end - start > 1) {
			start += 1;
		}
		if (end - start > 32) {
			return null;
		}
		return signature.slice(start, end);
	};
	const r = read_integer();
	const s = read_integer();
	if (!r || !s || pos !== signature.length) {
		return null;
	}
	const raw = new Uint8Array(64);
	raw.set(r, 32 - r.length);
	raw.set(s, 64 - s.length);
	return raw;
}

window.__runPasskeyTest = async function (config) {
	try {
		const api = window.onazPasskeyAssertion;
		if (!api || typeof api.get_assertion !== "function") {
			return { ok: false, error: "missing onazPasskeyAssertion" };
		}
		const challenge = passkey_b64url_to_bytes(config.challenge);
		const credential_id = passkey_b64url_to_bytes(config.credentialId);
		const result = await api.get_assertion({
			credentials: navigator.credentials,
			challenge,
			rpId: config.rpId,
			credentialId: credential_id,
			signal: new AbortController().signal,
		});
		if (result.status !== api.STATUS.OK) {
			return { ok: false, status: result.status, error: "assertion status" };
		}
		const checks = {};
		checks.credentialIdMatch = passkey_bytes_equal(result.credentialId, credential_id);
		const client_data = JSON.parse(new TextDecoder().decode(result.clientDataJSON));
		checks.clientDataType = client_data.type === "webauthn.get";
		checks.challengeMatch = client_data.challenge === config.challenge;
		checks.originMatch = client_data.origin === config.expectedOrigin &&
			location.origin === config.expectedOrigin;
		checks.crossOriginOk = client_data.crossOrigin !== true;

		const auth = result.authenticatorData;
		if (auth.length < 37) {
			return { ok: false, error: "authenticatorData too short" };
		}
		const rp_hash = new Uint8Array(await crypto.subtle.digest(
			"SHA-256",
			new TextEncoder().encode(config.rpId),
		));
		checks.rpIdHashMatch = passkey_bytes_equal(auth.slice(0, 32), rp_hash);
		const flags = auth[32];
		checks.upSet = (flags & 0x01) !== 0;
		checks.uvSet = (flags & 0x04) !== 0;

		const client_hash = new Uint8Array(await crypto.subtle.digest(
			"SHA-256",
			result.clientDataJSON,
		));
		const signed_data = new Uint8Array(auth.length + client_hash.length);
		signed_data.set(auth, 0);
		signed_data.set(client_hash, auth.length);
		const public_key = await crypto.subtle.importKey(
			"jwk",
			config.publicJwk,
			{ name: "ECDSA", namedCurve: "P-256" },
			false,
			["verify"],
		);
		const signature = result.signature;
		const raw_signature = signature.length === 64
			? signature
			: passkey_der_to_raw_ecdsa(signature);
		let verified = false;
		if (raw_signature) {
			try {
				verified = await crypto.subtle.verify(
					{ name: "ECDSA", hash: "SHA-256" },
					public_key,
					raw_signature,
					signed_data,
				);
			} catch (_err) {
				verified = false;
			}
		}
		if (!verified) {
			try {
				verified = await crypto.subtle.verify(
					{ name: "ECDSA", hash: "SHA-256" },
					public_key,
					signature,
					signed_data,
				);
			} catch (_err) {
				verified = false;
			}
		}
		checks.signatureValid = verified;
		const keys = [
			"credentialIdMatch", "clientDataType", "challengeMatch", "originMatch",
			"crossOriginOk", "rpIdHashMatch", "upSet", "uvSet", "signatureValid",
		];
		return {
			ok: keys.every((key) => checks[key] === true),
			status: result.status,
			origin: location.origin,
			checks,
			lengths: {
				clientDataJSON: result.clientDataJSON.length,
				authenticatorData: result.authenticatorData.length,
				signature: result.signature.length,
				credentialId: result.credentialId.length,
			},
			assertion: {
				credentialId: passkey_bytes_to_b64url(result.credentialId),
				authenticatorData: passkey_bytes_to_b64url(result.authenticatorData),
				clientDataJSON: passkey_bytes_to_b64url(result.clientDataJSON),
				signature: passkey_bytes_to_b64url(result.signature),
			},
		};
	} catch (err) {
		return { ok: false, error: String(err && err.message ? err.message : err) };
	}
};
