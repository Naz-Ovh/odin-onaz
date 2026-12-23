// Optional dependency-free WebAuthn assertion host helper. The caller supplies
// the CredentialsContainer-like API, challenge, RP ID, credential ID and
// optional AbortSignal explicitly. It never reads navigator/storage globals,
// stores data, logs secrets, invokes automatically or retries. Returned fields
// are bounded copies for Odin verification; this module makes no verification
// claim. Callers must generate a fresh unpredictable random challenge
// (>= MIN_CHALLENGE_BYTES) per assertion; reusing challenges weakens replay
// protection. This helper never generates, stores or caches challenges.
// rpId is required by default. Extension pages may explicitly opt in with
// extensionDefaultRpId:true and omit rpId so Chromium applies its documented
// extension default; callers must pin the expected extension origin and RP
// hash independently and must not combine that mode with rpId.
(function (root, factory) {
	"use strict";
	const api = factory();
	if (typeof module === "object" && module.exports) {
		module.exports = api;
		return;
	}
	if (root) {
		root.onazPasskeyAssertion = api;
	}
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
	"use strict";

	const LIMITS = Object.freeze({
		MIN_CHALLENGE_BYTES: 16,
		MAX_CHALLENGE_BYTES: 256,
		MAX_RP_ID_BYTES: 253,
		MAX_CREDENTIAL_ID_BYTES: 1023,
		MIN_AUTHENTICATOR_DATA_BYTES: 37,
		MAX_AUTHENTICATOR_DATA_BYTES: 8192,
		MAX_CLIENT_DATA_JSON_BYTES: 4096,
		MAX_SIGNATURE_BYTES: 2048,
		MAX_USER_HANDLE_BYTES: 64,
	});

	const STATUS = Object.freeze({
		OK: 0,
		CANCELLED: 1,
		UNAVAILABLE: 2,
		INVALID_PARAMS: 3,
		WRONG_CREDENTIAL: 4,
		INVALID_RESPONSE: 5,
		TOO_LARGE: 6,
		FAILED: 7,
	});

	function binary_copy(value, min_bytes, max_bytes) {
		let src;
		try {
			if (ArrayBuffer.isView(value)) {
				src = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
			} else if (value instanceof ArrayBuffer) {
				src = new Uint8Array(value);
			} else {
				return { ok: false, reason: "type" };
			}
		} catch (_err) {
			return { ok: false, reason: "type" };
		}
		const length = src.byteLength;
		if (length < min_bytes) {
			return { ok: false, reason: "short" };
		}
		if (length > max_bytes) {
			return { ok: false, reason: "large" };
		}
		const out = new Uint8Array(length);
		out.set(src);
		return { ok: true, bytes: out };
	}

	function bytes_equal(a, b) {
		if (!a || !b || a.byteLength !== b.byteLength) {
			return false;
		}
		for (let i = 0; i < a.byteLength; i += 1) {
			if (a[i] !== b[i]) {
				return false;
			}
		}
		return true;
	}

	function valid_rp_id(value) {
		if (typeof value !== "string" || value.length === 0 ||
			value.length > LIMITS.MAX_RP_ID_BYTES) {
			return false;
		}
		for (let i = 0; i < value.length; i += 1) {
			const code = value.charCodeAt(i);
			if (code < 0x21 || code > 0x7e) {
				return false;
			}
		}
		if (value.toLowerCase() === "localhost") {
			return true;
		}
		const labels = value.split(".");
		if (labels.length < 2) {
			return false;
		}
		let all_digits = true;
		for (const label of labels) {
			for (let i = 0; i < label.length; i += 1) {
				const code = label.charCodeAt(i);
				if (code < 48 || code > 57) {
					all_digits = false;
					break;
				}
			}
			if (!all_digits) {
				break;
			}
		}
		if (all_digits) {
			return false;
		}
		for (const label of labels) {
			if (label.length === 0 || label.length > 63) {
				return false;
			}
			for (let i = 0; i < label.length; i += 1) {
				const code = label.charCodeAt(i);
				const alpha = (code >= 65 && code <= 90) ||
					(code >= 97 && code <= 122);
				const digit = code >= 48 && code <= 57;
				if (!alpha && !digit && code !== 45) {
					return false;
				}
				if ((i === 0 || i === label.length - 1) && code === 45) {
					return false;
				}
			}
		}
		return true;
	}

	function valid_signal(value) {
		try {
			return value !== null && typeof value === "object" &&
				typeof value.aborted === "boolean" &&
				typeof value.addEventListener === "function" &&
				typeof value.removeEventListener === "function";
		} catch (_err) {
			return false;
		}
	}

	function map_error(err) {
		let name = "";
		try {
			if (err && typeof err === "object") {
				const candidate = err.name;
				if (typeof candidate === "string") {
					name = candidate;
				}
			}
		} catch (_err) {
			name = "";
		}
		if (name === "NotAllowedError" || name === "AbortError" ||
			name === "TimeoutError") {
			return { status: STATUS.CANCELLED };
		}
		if (name === "NotSupportedError" || name === "SecurityError" ||
			name === "InvalidStateError") {
			return { status: STATUS.UNAVAILABLE };
		}
		return { status: STATUS.FAILED };
	}

	function output_error(reason) {
		return { status: reason === "large" ? STATUS.TOO_LARGE : STATUS.INVALID_RESPONSE };
	}

	function parse_credential(credential, expected_id) {
		if (!credential || typeof credential !== "object") {
			return { status: STATUS.INVALID_RESPONSE };
		}
		if (credential.type !== "public-key") {
			return { status: STATUS.WRONG_CREDENTIAL };
		}
		const raw = binary_copy(credential.rawId, 0, LIMITS.MAX_CREDENTIAL_ID_BYTES);
		if (!raw.ok) {
			return output_error(raw.reason);
		}
		if (!bytes_equal(raw.bytes, expected_id)) {
			return { status: STATUS.WRONG_CREDENTIAL };
		}
		const response = credential.response;
		if (!response || typeof response !== "object") {
			return { status: STATUS.INVALID_RESPONSE };
		}
		const client = binary_copy(
			response.clientDataJSON,
			1,
			LIMITS.MAX_CLIENT_DATA_JSON_BYTES,
		);
		if (!client.ok) {
			return output_error(client.reason);
		}
		const auth = binary_copy(
			response.authenticatorData,
			LIMITS.MIN_AUTHENTICATOR_DATA_BYTES,
			LIMITS.MAX_AUTHENTICATOR_DATA_BYTES,
		);
		if (!auth.ok) {
			return output_error(auth.reason);
		}
		const signature = binary_copy(response.signature, 1, LIMITS.MAX_SIGNATURE_BYTES);
		if (!signature.ok) {
			return output_error(signature.reason);
		}
		let user_handle = null;
		if (response.userHandle !== undefined && response.userHandle !== null) {
			const handle = binary_copy(response.userHandle, 0, LIMITS.MAX_USER_HANDLE_BYTES);
			if (!handle.ok) {
				return output_error(handle.reason);
			}
			user_handle = handle.bytes;
		}
		return {
			status: STATUS.OK,
			credentialId: raw.bytes,
			authenticatorData: auth.bytes,
			clientDataJSON: client.bytes,
			signature: signature.bytes,
			userHandle: user_handle,
		};
	}

	function get_assertion(options) {
		if (!options || typeof options !== "object") {
			return Promise.resolve({ status: STATUS.INVALID_PARAMS });
		}
		let credentials;
		let challenge;
		let rp_id;
		let credential_id;
		let signal;
		let extension_default_raw;
		try {
			credentials = options.credentials;
			challenge = binary_copy(
				options.challenge,
				LIMITS.MIN_CHALLENGE_BYTES,
				LIMITS.MAX_CHALLENGE_BYTES,
			);
			rp_id = options.rpId;
			credential_id = binary_copy(
				options.credentialId,
				1,
				LIMITS.MAX_CREDENTIAL_ID_BYTES,
			);
			signal = options.signal;
			extension_default_raw = options.extensionDefaultRpId;
		} catch (_err) {
			return Promise.resolve({ status: STATUS.INVALID_PARAMS });
		}
		if (extension_default_raw !== undefined &&
			typeof extension_default_raw !== "boolean") {
			return Promise.resolve({ status: STATUS.INVALID_PARAMS });
		}
		const extension_default = extension_default_raw === true;
		if (extension_default) {
			if (rp_id !== undefined) {
				return Promise.resolve({ status: STATUS.INVALID_PARAMS });
			}
		} else if (!valid_rp_id(rp_id)) {
			return Promise.resolve({ status: STATUS.INVALID_PARAMS });
		}
		if (!challenge.ok || !credential_id.ok) {
			return Promise.resolve({ status: STATUS.INVALID_PARAMS });
		}
		if (signal !== undefined && !valid_signal(signal)) {
			return Promise.resolve({ status: STATUS.INVALID_PARAMS });
		}
		let get_callable;
		try {
			get_callable = credentials !== null &&
				(typeof credentials === "object" || typeof credentials === "function")
				? credentials.get
				: undefined;
		} catch (_err) {
			get_callable = undefined;
		}
		if (typeof get_callable !== "function") {
			return Promise.resolve({ status: STATUS.UNAVAILABLE });
		}
		let signal_aborted = false;
		if (signal !== undefined) {
			try {
				signal_aborted = signal.aborted === true;
			} catch (_err) {
				return Promise.resolve({ status: STATUS.INVALID_PARAMS });
			}
		}
		if (signal_aborted) {
			return Promise.resolve({ status: STATUS.CANCELLED });
		}
		const public_key = {
			challenge: challenge.bytes,
			allowCredentials: [{
				type: "public-key",
				id: credential_id.bytes,
			}],
			userVerification: "required",
		};
		if (!extension_default) {
			public_key.rpId = rp_id;
		}
		const request = { publicKey: public_key };
		if (signal !== undefined) {
			request.signal = signal;
		}
		const expected_id = credential_id.bytes.slice();
		return new Promise((resolve) => {
			let settled = false;
			let abort_listener = null;
			const cleanup = () => {
				if (signal !== undefined && abort_listener !== null) {
					try {
						signal.removeEventListener("abort", abort_listener);
					} catch (_err) {
						// Listener cleanup is best effort.
					}
				}
			};
			const finish = (result) => {
				if (settled) {
					return;
				}
				settled = true;
				cleanup();
				resolve(result);
			};
			if (signal !== undefined) {
				abort_listener = () => finish({ status: STATUS.CANCELLED });
				try {
					signal.addEventListener("abort", abort_listener, { once: true });
					if (signal.aborted) {
						finish({ status: STATUS.CANCELLED });
						return;
					}
				} catch (_err) {
					finish({ status: STATUS.INVALID_PARAMS });
					return;
				}
			}
			if (settled) {
				return;
			}
			let promise;
			try {
				promise = get_callable.call(credentials, request);
			} catch (err) {
				finish(map_error(err));
				return;
			}
			Promise.resolve(promise).then((credential) => {
				if (settled) {
					return;
				}
				let result;
				try {
					result = parse_credential(credential, expected_id);
				} catch (_err) {
					result = { status: STATUS.INVALID_RESPONSE };
				}
				finish(result);
			}, (err) => {
				if (settled) {
					return;
				}
				finish(map_error(err));
			});
		});
	}

	return Object.freeze({
		LIMITS,
		STATUS,
		get_assertion,
	});
});
