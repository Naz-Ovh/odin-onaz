// Extension-page fixture: performs a real MV3 extension-page WebAuthn
// registration with rp.id intentionally omitted, then exercises the committed
// passkey_assertion.js helper in explicit extension-default RP mode and verifies
// the assertion with WebCrypto. It returns only boolean checks, lengths and
// dummy assertion fields; no private key or secret is returned.
"use strict";

window.__runExtensionRegistration = async function (config) {
	try {
		if (typeof navigator.credentials?.create !== "function") {
			return { ok: false, error: "missing navigator.credentials.create" };
		}
		const challenge = passkey_b64url_to_bytes(config.challenge);
		const user_handle = passkey_b64url_to_bytes(config.userHandle);
		const credential = await navigator.credentials.create({
			publicKey: {
				challenge,
				// rp.id is intentionally omitted so Chromium uses its
				// documented extension-page default for the caller origin.
				rp: { name: "onaz passkey extension test" },
				user: {
					id: user_handle,
					name: "dummy@extension.test",
					displayName: "Onaz Dummy Extension Credential",
				},
				pubKeyCredParams: [{ type: "public-key", alg: -7 }],
				authenticatorSelection: {
					residentKey: "required",
					userVerification: "required",
				},
				attestation: "none",
			},
		});
		if (!credential || credential.type !== "public-key" ||
			!(credential.rawId instanceof ArrayBuffer)) {
			return { ok: false, error: "unexpected registration credential" };
		}
		const response = credential.response;
		if (!response || !(response.clientDataJSON instanceof ArrayBuffer) ||
			!(response.attestationObject instanceof ArrayBuffer)) {
			return { ok: false, error: "unexpected registration response" };
		}
		const client_data = JSON.parse(new TextDecoder().decode(response.clientDataJSON));
		const raw_id = new Uint8Array(credential.rawId);
		const checks = {
			typePublicKey: credential.type === "public-key",
			clientDataType: client_data.type === "webauthn.create",
			challengeMatch: client_data.challenge === config.challenge,
			originMatch: client_data.origin === config.expectedOrigin &&
				location.origin === config.expectedOrigin,
			crossOriginOk: client_data.crossOrigin !== true,
			credentialIdPresent: raw_id.length > 0 && raw_id.length <= 1024,
			attestationPresent: response.attestationObject.byteLength > 0,
		};
		const get_public_key = typeof response.getPublicKey === "function"
			? response.getPublicKey()
			: null;
		let public_key_spki = null;
		let spki_length = 0;
		if (get_public_key instanceof ArrayBuffer) {
			spki_length = get_public_key.byteLength;
			public_key_spki = passkey_bytes_to_b64url(new Uint8Array(get_public_key));
		}
		checks.publicKeyPresent = public_key_spki !== null && spki_length > 0;
		const keys = [
			"typePublicKey", "clientDataType", "challengeMatch", "originMatch",
			"crossOriginOk", "credentialIdPresent", "attestationPresent",
			"publicKeyPresent",
		];
		return {
			ok: keys.every((key) => checks[key] === true),
			origin: location.origin,
			checks,
			lengths: {
				credentialId: raw_id.length,
				clientDataJSON: response.clientDataJSON.byteLength,
				attestationObject: response.attestationObject.byteLength,
				publicKeySpki: spki_length,
			},
			credentialId: passkey_bytes_to_b64url(raw_id),
			publicKeySpki: public_key_spki,
		};
	} catch (err) {
		return {
			ok: false,
			error: String(err && err.name ? err.name : err),
			message: String(err && err.message ? err.message : ""),
		};
	}
};

window.__runExtensionAssertion = async function (config) {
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
			credentialId: credential_id,
			extensionDefaultRpId: true,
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
		const expected_rp_hash = passkey_b64url_to_bytes(config.expectedRpIdHash);
		checks.rpIdHashMatch = passkey_bytes_equal(auth.slice(0, 32), expected_rp_hash);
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
		return {
			ok: false,
			error: String(err && err.name ? err.name : err),
			message: String(err && err.message ? err.message : ""),
		};
	}
};
