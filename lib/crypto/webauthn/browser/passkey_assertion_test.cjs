// Deterministic dependency-free tests for the opt-in WebAuthn assertion host.
"use strict";

const assert = require("node:assert/strict");

const CHALLENGE_BYTES = 32;
const CREDENTIAL_ID_BYTES = 16;
const AUTH_DATA_BYTES = 37;

function filled(length, value) {
	const out = new Uint8Array(length);
	for (let i = 0; i < length; i += 1) {
		out[i] = (value + i) & 0xff;
	}
	return out;
}

function make_assertion_response(overrides = {}) {
	const response = {
		clientDataJSON: filled(90, 33),
		authenticatorData: filled(AUTH_DATA_BYTES, 65),
		signature: filled(64, 97),
		userHandle: filled(8, 17),
	};
	Object.assign(response, overrides);
	return response;
}

function make_credential(credential_id, overrides = {}) {
	const credential = {
		type: "public-key",
		id: "AQIDBA",
		rawId: credential_id.slice().buffer,
		response: make_assertion_response(),
	};
	Object.assign(credential, overrides);
	return credential;
}

function make_fake_credentials(get_handler) {
	const calls = [];
	const credentials = {
		calls,
		get(request) {
			calls.push(request);
			return get_handler(request, calls.length);
		},
	};
	return credentials;
}

function make_fake_signal() {
	const listeners = new Map();
	const signal = {
		aborted: false,
		adds: 0,
		removes: 0,
		addEventListener(type, listener) {
			signal.adds += 1;
			if (!listeners.has(type)) {
				listeners.set(type, []);
			}
			listeners.get(type).push(listener);
		},
		removeEventListener(type, listener) {
			signal.removes += 1;
			const list = listeners.get(type);
			if (!list) {
				return;
			}
			const index = list.indexOf(listener);
			if (index >= 0) {
				list.splice(index, 1);
			}
			if (list.length === 0) {
				listeners.delete(type);
			}
		},
		listener_count(type) {
			const list = listeners.get(type);
			return list ? list.length : 0;
		},
		abort() {
			if (signal.aborted) {
				return;
			}
			signal.aborted = true;
			const list = (listeners.get("abort") || []).slice();
			for (const listener of list) {
				listener.call(signal, { type: "abort" });
			}
		},
	};
	return signal;
}

function named_error(name, message) {
	const err = new Error(message || name);
	err.name = name;
	return err;
}

function base_options(api, credentials, overrides = {}) {
	const options = {
		credentials,
		challenge: filled(CHALLENGE_BYTES, 1),
		rpId: "login.example.test",
		credentialId: filled(CREDENTIAL_ID_BYTES, 2),
	};
	Object.assign(options, overrides);
	return options;
}

async function capture_console(callback) {
	const original = {
		log: console.log,
		warn: console.warn,
		error: console.error,
	};
	const captured = [];
	console.log = (...args) => captured.push(["log", ...args]);
	console.warn = (...args) => captured.push(["warn", ...args]);
	console.error = (...args) => captured.push(["error", ...args]);
	try {
		const value = await callback();
		return { value, captured };
	} finally {
		console.log = original.log;
		console.warn = original.warn;
		console.error = original.error;
	}
}

async function with_unhandled_capture(callback) {
	const unhandled = [];
	const listener = (reason) => unhandled.push(reason);
	process.on("unhandledRejection", listener);
	try {
		const value = await callback();
		await new Promise((resolve) => setImmediate(resolve));
		return { value, unhandled };
	} finally {
		process.removeListener("unhandledRejection", listener);
	}
}

async function test_pinned_id_and_boundaries(api) {
	const original_id = filled(CREDENTIAL_ID_BYTES, 2);
	let request_id_view = null;
	const mutating = make_fake_credentials((request) => {
		request_id_view = request.publicKey.allowCredentials[0].id;
		request_id_view.fill(0xee);
		request.publicKey.challenge.fill(0xee);
		return Promise.resolve(make_credential(original_id));
	});
	let result = await api.get_assertion(base_options(api, mutating));
	assert.equal(result.status, api.STATUS.OK, "pinned expected id survives request mutation");
	assert.deepEqual(result.credentialId, original_id, "original credential id returned");
	assert.equal(request_id_view[0], 0xee, "request mutation applied");

	const mutating_wrong = make_fake_credentials((request) => {
		const mutated_id = request.publicKey.allowCredentials[0].id;
		mutated_id.fill(0xdd);
		return Promise.resolve(make_credential(mutated_id));
	});
	result = await api.get_assertion(base_options(api, mutating_wrong));
	assert.equal(result.status, api.STATUS.WRONG_CREDENTIAL, "mutated request id is not accepted");

	const short_challenge = base_options(api, make_fake_credentials(() => Promise.reject(
		new Error("must not run"))), { challenge: filled(15, 1) });
	result = await api.get_assertion(short_challenge);
	assert.equal(result.status, api.STATUS.INVALID_PARAMS, "challenge below 16 bytes rejected");

	for (const length of [api.LIMITS.MIN_CHALLENGE_BYTES, api.LIMITS.MAX_CHALLENGE_BYTES]) {
		const creds = make_fake_credentials(() =>
			Promise.resolve(make_credential(original_id)));
		result = await api.get_assertion(base_options(api, creds, {
			challenge: filled(length, 7),
		}));
		assert.equal(result.status, api.STATUS.OK, `challenge boundary ${length} accepted`);
	}
	const oversized_challenge = base_options(api, make_fake_credentials(() => Promise.reject(
		new Error("must not run"))), {
		challenge: filled(api.LIMITS.MAX_CHALLENGE_BYTES + 1, 1),
	});
	result = await api.get_assertion(oversized_challenge);
	assert.equal(result.status, api.STATUS.INVALID_PARAMS, "challenge above max rejected");

	for (const length of [0, api.LIMITS.MAX_USER_HANDLE_BYTES]) {
		const handle = filled(length, 9);
		const creds = make_fake_credentials(() =>
			Promise.resolve(make_credential(original_id, {
				response: make_assertion_response({ userHandle: handle.slice() }),
			})));
		result = await api.get_assertion(base_options(api, creds));
		assert.equal(result.status, api.STATUS.OK, `userHandle boundary ${length} accepted`);
		assert.deepEqual(result.userHandle, handle, "userHandle boundary bytes");
	}
	const oversized_handle = make_fake_credentials(() =>
		Promise.resolve(make_credential(original_id, {
			response: make_assertion_response({
				userHandle: filled(api.LIMITS.MAX_USER_HANDLE_BYTES + 1, 9),
			}),
		})));
	result = await api.get_assertion(base_options(api, oversized_handle));
	assert.equal(result.status, api.STATUS.TOO_LARGE, "userHandle above 64 bytes rejected");
}

async function test_rp_id_rules(api) {
	const valid = ["localhost", "sub.example.com", "EXAMPLE.COM", "a-b.example.com"];
	for (const rp_id of valid) {
		const creds = make_fake_credentials(() =>
			Promise.resolve(make_credential(filled(CREDENTIAL_ID_BYTES, 2))));
		const result = await api.get_assertion(base_options(api, creds, { rpId: rp_id }));
		assert.equal(result.status, api.STATUS.OK, `valid rpId accepted: ${rp_id}`);
		assert.equal(creds.calls[0].publicKey.rpId, rp_id, "rpId passed as provided");
	}
	const invalid = [
		"", "https://example.com", "http://localhost", "localhost:3000",
		"example.com:443", "example.com/path", "example.com?x", "example.com#frag",
		"user@example.com", "-bad.example.com", "bad-.example.com", "a..b.com",
		".example.com", "example.com.", "singlelabel", "exa_mple.com",
		"bad label.com", "127.0.0.1", "[::1]", "a".repeat(64) + ".com",
		("a".repeat(60) + ".").repeat(5) + "com",
	];
	const creds = make_fake_credentials(() => Promise.reject(new Error("must not run")));
	for (const rp_id of invalid) {
		const result = await api.get_assertion(base_options(api, creds, { rpId: rp_id }));
		assert.equal(result.status, api.STATUS.INVALID_PARAMS, `invalid rpId rejected: ${rp_id}`);
	}
	assert.equal(creds.calls.length, 0, "invalid rpIds never invoke get");
}

async function test_throwing_credential_getters(api) {
	const expected_id = filled(CREDENTIAL_ID_BYTES, 2);
	const throwing_credentials = {};
	Object.defineProperty(throwing_credentials, "get", {
		get() {
			throw new Error("hostile get getter secret");
		},
	});
	const signal0 = make_fake_signal();
	let result = await api.get_assertion(base_options(api, throwing_credentials, { signal: signal0 }));
	assert.equal(result.status, api.STATUS.UNAVAILABLE, "throwing credentials.get getter unavailable");
	assert.equal(signal0.listener_count("abort"), 0, "getter failure adds no listener");

	for (const target of ["type", "rawId", "response"]) {
		const getter_case = Object.assign({}, make_credential(expected_id));
		Object.defineProperty(getter_case, target, {
			configurable: true,
			get() {
				throw new Error(`${target} getter secret`);
			},
		});
		const creds = make_fake_credentials(() => Promise.resolve(getter_case));
		const signal = make_fake_signal();
		const captured = await with_unhandled_capture(() =>
			api.get_assertion(base_options(api, creds, { signal })));
		result = captured.value;
		assert.equal(result.status, api.STATUS.INVALID_RESPONSE, `${target} getter throws safely`);
		assert.deepEqual(captured.unhandled, [], `${target} getter has no unhandled rejection`);
		assert.equal(signal.listener_count("abort"), 0, `${target} getter removes listener`);
		assert.equal(signal.removes, 1, `${target} getter cleanup once`);
	}
	for (const field of ["clientDataJSON", "authenticatorData", "signature", "userHandle"]) {
		const response = make_assertion_response();
		Object.defineProperty(response, field, {
			configurable: true,
			get() {
				throw new Error(`${field} getter secret`);
			},
		});
		const credential = make_credential(expected_id, { response });
		const creds = make_fake_credentials(() => Promise.resolve(credential));
		const signal = make_fake_signal();
		const captured = await with_unhandled_capture(() =>
			api.get_assertion(base_options(api, creds, { signal })));
		result = captured.value;
		assert.equal(result.status, api.STATUS.INVALID_RESPONSE, `${field} getter throws safely`);
		assert.deepEqual(captured.unhandled, [], `${field} getter has no unhandled rejection`);
		assert.equal(signal.listener_count("abort"), 0, `${field} getter removes listener`);
		assert.equal(signal.removes, 1, `${field} getter cleanup once`);
	}
}

async function test_throwing_err_name(api) {
	const hostile_name_error = () => {
		const err = {};
		Object.defineProperty(err, "name", {
			configurable: true,
			get() {
				throw new Error("name getter secret");
			},
		});
		return err;
	};
	const rejection_creds = make_fake_credentials(() => Promise.reject(hostile_name_error()));
	const rejection_signal = make_fake_signal();
	let captured = await with_unhandled_capture(() =>
		api.get_assertion(base_options(api, rejection_creds, { signal: rejection_signal })));
	assert.equal(captured.value.status, api.STATUS.FAILED, "throwing err.name rejects safely");
	assert.deepEqual(captured.unhandled, [], "throwing err.name no unhandled rejection");
	assert.equal(rejection_signal.listener_count("abort"), 0, "err.name rejection cleanup");
	assert.equal(rejection_signal.removes, 1, "err.name rejection cleanup once");

	const sync_creds = make_fake_credentials(() => {
		throw hostile_name_error();
	});
	const sync_signal = make_fake_signal();
	captured = await with_unhandled_capture(() =>
		api.get_assertion(base_options(api, sync_creds, { signal: sync_signal })));
	assert.equal(captured.value.status, api.STATUS.FAILED, "throwing err.name sync throw safe");
	assert.deepEqual(captured.unhandled, [], "sync err.name no unhandled rejection");
	assert.equal(sync_signal.listener_count("abort"), 0, "sync err.name cleanup");
	assert.equal(sync_signal.removes, 1, "sync err.name cleanup once");

	const double_settle = make_fake_credentials(() => ({
		then(resolve, reject) {
			resolve(make_credential(filled(CREDENTIAL_ID_BYTES, 2)));
			reject(hostile_name_error());
			resolve(null);
		},
	}));
	const double_signal = make_fake_signal();
	captured = await with_unhandled_capture(() =>
		api.get_assertion(base_options(api, double_settle, { signal: double_signal })));
	assert.equal(captured.value.status, api.STATUS.OK, "thenable settles once");
	assert.deepEqual(captured.unhandled, [], "thenable double settle no unhandled");
	assert.equal(double_signal.removes, 1, "thenable cleanup once");
}

async function test_extension_default_rp_mode(api) {
	const credential_id = filled(CREDENTIAL_ID_BYTES, 2);
	const extension_creds = make_fake_credentials(() =>
		Promise.resolve(make_credential(credential_id)));
	const options = {
		credentials: extension_creds,
		challenge: filled(CHALLENGE_BYTES, 1),
		credentialId: filled(CREDENTIAL_ID_BYTES, 2),
		extensionDefaultRpId: true,
	};
	let result = await api.get_assertion(options);
	assert.equal(result.status, api.STATUS.OK, "extension default RP mode accepted");
	assert.equal(extension_creds.calls.length, 1, "extension mode invokes get once");
	const request = extension_creds.calls[0];
	assert.equal(Object.prototype.hasOwnProperty.call(request.publicKey, "rpId"), false,
		"extension mode omits publicKey.rpId");
	assert.equal(request.publicKey.userVerification, "required", "extension mode UV required");
	assert.deepEqual(request.publicKey.challenge, filled(CHALLENGE_BYTES, 1), "extension challenge bytes");
	assert.deepEqual(request.publicKey.allowCredentials[0].id, credential_id, "extension credential id");

	const ambiguous = [
		base_options(api, make_fake_credentials(() => Promise.reject(new Error("must not run"))), {
			extensionDefaultRpId: true,
			rpId: "localhost",
		}),
		base_options(api, make_fake_credentials(() => Promise.reject(new Error("must not run"))), {
			extensionDefaultRpId: true,
			rpId: "",
		}),
		base_options(api, make_fake_credentials(() => Promise.reject(new Error("must not run"))), {
			extensionDefaultRpId: true,
			rpId: null,
		}),
		base_options(api, make_fake_credentials(() => Promise.reject(new Error("must not run"))), {
			extensionDefaultRpId: "true",
		}),
		base_options(api, make_fake_credentials(() => Promise.reject(new Error("must not run"))), {
			extensionDefaultRpId: 1,
		}),
	];
	for (const bad of ambiguous) {
		result = await api.get_assertion(bad);
		assert.equal(result.status, api.STATUS.INVALID_PARAMS, "ambiguous extension RP combination rejected");
		assert.deepEqual(Object.keys(result), ["status"], "ambiguous extension mode only status");
		assert.equal(bad.credentials.calls.length, 0, "ambiguous extension mode never invokes get");
	}

	const normal_creds = make_fake_credentials(() =>
		Promise.resolve(make_credential(credential_id)));
	result = await api.get_assertion({
		...base_options(api, normal_creds),
		extensionDefaultRpId: false,
	});
	assert.equal(result.status, api.STATUS.OK, "explicit false keeps normal rpId mode");
	assert.equal(normal_creds.calls[0].publicKey.rpId, "login.example.test", "normal mode keeps rpId");
	const missing_rp = make_fake_credentials(() => Promise.reject(new Error("must not run")));
	result = await api.get_assertion({
		...base_options(api, missing_rp),
		rpId: undefined,
		extensionDefaultRpId: false,
	});
	assert.equal(result.status, api.STATUS.INVALID_PARAMS, "default mode still requires rpId");
	assert.equal(missing_rp.calls.length, 0, "missing rpId never invokes get");
}

async function test_success(api) {
	const credential_id = new Uint8Array(filled(CREDENTIAL_ID_BYTES, 2));
	const response = make_assertion_response();
	const credential = make_credential(credential_id, {
		response: {
			clientDataJSON: response.clientDataJSON.slice(),
			authenticatorData: response.authenticatorData.slice(),
			signature: response.signature.slice(),
			userHandle: response.userHandle.slice(),
		},
	});
	const credentials = make_fake_credentials(() => Promise.resolve(credential));
	const signal = make_fake_signal();
	const challenge = new Uint8Array(filled(CHALLENGE_BYTES, 1));
	const options = base_options(api, credentials, { challenge, signal });
	const pending = api.get_assertion(options);
	assert.equal(credentials.calls.length, 1, "get invoked exactly once");
	assert.equal(signal.listener_count("abort"), 1, "abort listener attached");
	const request = credentials.calls[0];
	assert.equal(request.publicKey.userVerification, "required", "UV required");
	assert.equal(request.publicKey.rpId, "login.example.test", "rpId forwarded");
	assert.equal(request.publicKey.allowCredentials.length, 1, "single credential offered");
	assert.equal(request.publicKey.allowCredentials[0].type, "public-key", "credential type");
	assert.deepEqual(request.publicKey.allowCredentials[0].id, credential_id, "credential id bytes");
	assert.deepEqual(request.publicKey.challenge, challenge, "challenge bytes");
	assert.notEqual(request.publicKey.challenge, challenge, "challenge copied");
	assert.notEqual(request.publicKey.allowCredentials[0].id, credential_id, "credential id copied");
	assert.equal(request.signal, signal, "signal forwarded");
	challenge[0] = 0xff;
	assert.equal(request.publicKey.challenge[0], 1, "request challenge isolated from caller mutation");

	const result = await pending;
	assert.equal(result.status, api.STATUS.OK, "success status");
	assert.deepEqual(result.credentialId, credential_id, "credential id returned");
	assert.deepEqual(result.clientDataJSON, response.clientDataJSON, "clientDataJSON bytes");
	assert.deepEqual(result.authenticatorData, response.authenticatorData, "authenticatorData bytes");
	assert.deepEqual(result.signature, response.signature, "signature bytes");
	assert.deepEqual(result.userHandle, response.userHandle, "userHandle bytes");
	assert.equal("verified" in result, false, "no verification claim");
	assert.equal(signal.listener_count("abort"), 0, "abort listener removed");
	assert.equal(signal.removes, 1, "listener removed once");
	const saved_client = result.clientDataJSON.slice();
	credential.response.clientDataJSON[0] ^= 0xff;
	assert.deepEqual(result.clientDataJSON, saved_client, "output copied away from response");
	assert.equal(credentials.calls.length, 1, "no retry after success");
}

async function test_success_views_and_null_user_handle(api) {
	const credential_id = filled(CREDENTIAL_ID_BYTES, 9);
	const credential = make_credential(credential_id, {
		rawId: new DataView(credential_id.buffer),
		response: make_assertion_response({ userHandle: null }),
	});
	const credentials = make_fake_credentials(() => Promise.resolve(credential));
	const options = base_options(api, credentials, {
		challenge: filled(CHALLENGE_BYTES, 5).buffer,
		credentialId: new DataView(credential_id.buffer),
	});
	const result = await api.get_assertion(options);
	assert.equal(result.status, api.STATUS.OK, "view/ArrayBuffer inputs accepted");
	assert.equal(result.userHandle, null, "null userHandle preserved");
	assert.deepEqual(result.credentialId, credential_id, "DataView credential id returned");
	assert.equal(Object.prototype.hasOwnProperty.call(result, "verified"), false, "no verified field");
}

async function test_cancel_and_abort(api) {
	const credential_id = filled(CREDENTIAL_ID_BYTES, 2);
	const rejecting = make_fake_credentials(() =>
		Promise.reject(named_error("NotAllowedError", "user cancelled secret")));
	let result = await api.get_assertion(base_options(api, rejecting));
	assert.equal(result.status, api.STATUS.CANCELLED, "NotAllowedError cancels");
	assert.deepEqual(Object.keys(result), ["status"], "cancel exposes only status");
	assert.equal(rejecting.calls.length, 1, "cancel does not retry");

	const pre_signal = make_fake_signal();
	pre_signal.aborted = true;
	const pre_creds = make_fake_credentials(() => Promise.reject(new Error("must not run")));
	result = await api.get_assertion(base_options(api, pre_creds, { signal: pre_signal }));
	assert.equal(result.status, api.STATUS.CANCELLED, "pre-aborted signal cancels");
	assert.equal(pre_creds.calls.length, 0, "pre-aborted signal does not invoke get");
	assert.equal(pre_signal.adds, 0, "pre-aborted signal adds no listener");

	const pending_signal = make_fake_signal();
	let resolve_late;
	const pending_creds = make_fake_credentials(() => new Promise((resolve) => {
		resolve_late = resolve;
	}));
	const pending = api.get_assertion(base_options(api, pending_creds, { signal: pending_signal }));
	assert.equal(pending_creds.calls.length, 1, "pending get invoked once");
	assert.equal(pending_signal.listener_count("abort"), 1, "pending abort listener attached");
	pending_signal.abort();
	result = await pending;
	assert.equal(result.status, api.STATUS.CANCELLED, "abort during pending cancels");
	assert.equal(pending_signal.listener_count("abort"), 0, "pending abort listener removed");
	resolve_late(make_credential(credential_id));
	await Promise.resolve();
	await Promise.resolve();
	assert.equal(result.status, api.STATUS.CANCELLED, "late resolution does not change cancel");
	assert.equal(pending_creds.calls.length, 1, "abort does not retry");

	const controller = new AbortController();
	const abort_creds = make_fake_credentials(() =>
		Promise.reject(named_error("AbortError", "aborted")));
	controller.abort();
	result = await api.get_assertion(base_options(api, abort_creds, {
		signal: controller.signal,
	}));
	assert.equal(result.status, api.STATUS.CANCELLED, "real AbortSignal cancels");
	assert.equal(abort_creds.calls.length, 0, "aborted real signal skips get");
}

async function test_unavailable(api) {
	let result = await api.get_assertion({
		challenge: filled(32, 1),
		rpId: "login.example.test",
		credentialId: filled(16, 2),
	});
	assert.equal(result.status, api.STATUS.UNAVAILABLE, "missing credentials unavailable");

	result = await api.get_assertion(base_options(api, {}));
	assert.equal(result.status, api.STATUS.UNAVAILABLE, "missing get unavailable");

	const unsupported = make_fake_credentials(() =>
		Promise.reject(named_error("NotSupportedError", "no authenticator")));
	result = await api.get_assertion(base_options(api, unsupported));
	assert.equal(result.status, api.STATUS.UNAVAILABLE, "NotSupportedError unavailable");
	assert.equal(unsupported.calls.length, 1, "unavailable does not retry");

	const sync_throw = make_fake_credentials(() => {
		throw named_error("NotSupportedError", "synchronous unsupported");
	});
	const signal = make_fake_signal();
	result = await api.get_assertion(base_options(api, sync_throw, { signal }));
	assert.equal(result.status, api.STATUS.UNAVAILABLE, "synchronous unsupported unavailable");
	assert.equal(signal.listener_count("abort"), 0, "sync throw removes abort listener");

	const failed = make_fake_credentials(() => {
		throw named_error("UnknownError", "host failure secret");
	});
	const captured = await capture_console(async () =>
		api.get_assertion(base_options(api, failed)));
	result = captured.value;
	assert.equal(result.status, api.STATUS.FAILED, "unknown failure status");
	assert.deepEqual(captured.captured, [], "no console logging");
	assert.equal(failed.calls.length, 1, "failure does not retry");
}

async function test_wrong_credential_and_malformed_outputs(api) {
	const expected_id = filled(CREDENTIAL_ID_BYTES, 2);
	const same_length = filled(CREDENTIAL_ID_BYTES, 3);
	const wrong_len = filled(CREDENTIAL_ID_BYTES + 1, 2);

	for (const raw_id of [same_length, wrong_len]) {
		const creds = make_fake_credentials(() =>
			Promise.resolve(make_credential(expected_id, { rawId: raw_id.slice().buffer })));
		const result = await api.get_assertion(base_options(api, creds));
		assert.equal(result.status, api.STATUS.WRONG_CREDENTIAL, "wrong credential id rejected");
		assert.deepEqual(Object.keys(result), ["status"], "wrong credential exposes only status");
		assert.equal(creds.calls.length, 1, "wrong credential no retry");
	}
	const wrong_type = make_fake_credentials(() =>
		Promise.resolve(make_credential(expected_id, { type: "password" })));
	let result = await api.get_assertion(base_options(api, wrong_type));
	assert.equal(result.status, api.STATUS.WRONG_CREDENTIAL, "non-public-key credential rejected");

	const oversized_auth = make_fake_credentials(() =>
		Promise.resolve(make_credential(expected_id, {
			response: make_assertion_response({
				authenticatorData: filled(api.LIMITS.MAX_AUTHENTICATOR_DATA_BYTES + 1, 1),
			}),
		})));
	result = await api.get_assertion(base_options(api, oversized_auth));
	assert.equal(result.status, api.STATUS.TOO_LARGE, "oversized authenticatorData rejected");

	const oversized_client = make_fake_credentials(() =>
		Promise.resolve(make_credential(expected_id, {
			response: make_assertion_response({
				clientDataJSON: filled(api.LIMITS.MAX_CLIENT_DATA_JSON_BYTES + 1, 1),
			}),
		})));
	result = await api.get_assertion(base_options(api, oversized_client));
	assert.equal(result.status, api.STATUS.TOO_LARGE, "oversized clientDataJSON rejected");

	const oversized_sig = make_fake_credentials(() =>
		Promise.resolve(make_credential(expected_id, {
			response: make_assertion_response({
				signature: filled(api.LIMITS.MAX_SIGNATURE_BYTES + 1, 1),
			}),
		})));
	result = await api.get_assertion(base_options(api, oversized_sig));
	assert.equal(result.status, api.STATUS.TOO_LARGE, "oversized signature rejected");

	const oversized_handle = make_fake_credentials(() =>
		Promise.resolve(make_credential(expected_id, {
			response: make_assertion_response({
				userHandle: filled(api.LIMITS.MAX_USER_HANDLE_BYTES + 1, 1),
			}),
		})));
	result = await api.get_assertion(base_options(api, oversized_handle));
	assert.equal(result.status, api.STATUS.TOO_LARGE, "oversized userHandle rejected");

	const malformed = [
		make_credential(expected_id, { rawId: "not-binary" }),
		make_credential(expected_id, { response: null }),
		make_credential(expected_id, { response: make_assertion_response({ clientDataJSON: new Uint8Array(0) }) }),
		make_credential(expected_id, { response: make_assertion_response({ authenticatorData: filled(AUTH_DATA_BYTES - 1, 1) }) }),
		make_credential(expected_id, { response: make_assertion_response({ signature: new Uint8Array(0) }) }),
		make_credential(expected_id, { response: make_assertion_response({ userHandle: "not-binary" }) }),
		null,
	];
	for (const credential of malformed) {
		const creds = make_fake_credentials(() => Promise.resolve(credential));
		result = await api.get_assertion(base_options(api, creds));
		assert.equal(result.status, api.STATUS.INVALID_RESPONSE, "malformed output rejected");
		assert.deepEqual(Object.keys(result), ["status"], "malformed output exposes only status");
	}
}

async function test_invalid_params(api) {
	const credentials = make_fake_credentials(() => Promise.reject(new Error("must not run")));
	const too_large_challenge = filled(api.LIMITS.MAX_CHALLENGE_BYTES + 1, 1);
	const too_large_id = filled(api.LIMITS.MAX_CREDENTIAL_ID_BYTES + 1, 1);
	const bad_options = [
		null,
		{},
		base_options(api, credentials, { challenge: new Uint8Array(0) }),
		base_options(api, credentials, { challenge: filled(15, 1) }),
		base_options(api, credentials, { challenge: too_large_challenge }),
		base_options(api, credentials, { credentialId: new Uint8Array(0) }),
		base_options(api, credentials, { credentialId: too_large_id }),
		base_options(api, credentials, { rpId: "" }),
		base_options(api, credentials, { rpId: "bad rp" }),
		base_options(api, credentials, { rpId: "a".repeat(api.LIMITS.MAX_RP_ID_BYTES + 1) }),
		base_options(api, credentials, { signal: {} }),
		base_options(api, credentials, { signal: null }),
	];
	for (const options of bad_options) {
		const result = await api.get_assertion(options);
		assert.equal(result.status, api.STATUS.INVALID_PARAMS, "invalid params rejected");
		assert.deepEqual(Object.keys(result), ["status"], "invalid params exposes only status");
	}
	assert.equal(credentials.calls.length, 0, "invalid params never invoke get");

	const frozen = Object.freeze({
		challenge: filled(32, 1).buffer,
		rpId: "example.com",
		credentialId: filled(16, 2).buffer,
		credentials,
	});
	const result = await api.get_assertion(frozen);
	assert.equal(result.status, api.STATUS.FAILED, "frozen valid options reach credentials");
}

async function test_credential_id_boundary(api) {
	assert.equal(api.LIMITS.MAX_CREDENTIAL_ID_BYTES, 1023, "credential cap is 1023");
	const max_id = filled(api.LIMITS.MAX_CREDENTIAL_ID_BYTES, 2);
	const accepted = make_fake_credentials(() =>
		Promise.resolve(make_credential(max_id)));
	const ok = await api.get_assertion(base_options(api, accepted, {
		credentialId: max_id,
	}));
	assert.equal(ok.status, api.STATUS.OK, "1023-byte credential id accepted");
	assert.deepEqual(ok.credentialId, max_id, "1023-byte credential id returned");

	const too_long = filled(api.LIMITS.MAX_CREDENTIAL_ID_BYTES + 1, 2);
	const not_called = make_fake_credentials(() => Promise.reject(new Error("must not run")));
	const rejected_params = await api.get_assertion(base_options(api, not_called, {
		credentialId: too_long,
	}));
	assert.equal(rejected_params.status, api.STATUS.INVALID_PARAMS, "1024-byte param rejected");
	assert.equal(not_called.calls.length, 0, "1024-byte param never invokes get");

	const returned = make_fake_credentials(() =>
		Promise.resolve(make_credential(too_long, {
			rawId: too_long.slice().buffer,
		})));
	const rejected_result = await api.get_assertion(base_options(api, returned, {
		credentialId: filled(api.LIMITS.MAX_CREDENTIAL_ID_BYTES, 2),
	}));
	assert.equal(rejected_result.status, api.STATUS.TOO_LARGE, "1024-byte rawId rejected");
}

async function main() {
	const traps = {};
	const access = {};
	const names = ["navigator", "localStorage", "sessionStorage", "indexedDB"];
	for (const name of names) {
		const descriptor = Object.getOwnPropertyDescriptor(globalThis, name);
		traps[name] = descriptor;
		access[name] = 0;
		if (!descriptor || descriptor.configurable) {
			Object.defineProperty(globalThis, name, {
				configurable: true,
				get() {
					access[name] += 1;
					throw new Error(`globalThis.${name} must not be read`);
				},
			});
		}
	}
	const restore = (name, descriptor) => {
		if (descriptor === undefined) {
			delete globalThis[name];
		} else {
			Object.defineProperty(globalThis, name, descriptor);
		}
	};
	let api;
	const tests = [
		["success and request isolation", () => test_success(api)],
		["extension default RP mode", () => test_extension_default_rp_mode(api)],
		["views and null userHandle", () => test_success_views_and_null_user_handle(api)],
		["cancel and AbortSignal", () => test_cancel_and_abort(api)],
		["unavailable and no logging", () => test_unavailable(api)],
		["wrong credential and malformed outputs", () => test_wrong_credential_and_malformed_outputs(api)],
		["invalid params and no invocation", () => test_invalid_params(api)],
		["credential id boundary", () => test_credential_id_boundary(api)],
		["pinned id and binary boundaries", () => test_pinned_id_and_boundaries(api)],
		["RP ID domain rules", () => test_rp_id_rules(api)],
		["throwing credential getters", () => test_throwing_credential_getters(api)],
		["throwing err.name and settle once", () => test_throwing_err_name(api)],
	];
	let passed = 0;
	const failures = [];
	try {
		api = require("./passkey_assertion.js");
		assert.equal(Object.isFrozen(api), true, "API frozen");
		assert.equal(Object.isFrozen(api.STATUS), true, "STATUS frozen");
		assert.equal(Object.isFrozen(api.LIMITS), true, "LIMITS frozen");
		assert.equal("onazPasskeyAssertion" in globalThis, false, "CommonJS does not write global");
		for (const [name, fn] of tests) {
			try {
				await fn();
				passed += 1;
				console.log(`[ok] ${name}`);
			} catch (err) {
				failures.push({ name, err });
				console.error(`[fail] ${name}: ${err && err.stack ? err.stack : err}`);
			}
		}
		for (const name of names) {
			assert.equal(access[name], 0, `globalThis.${name} was never accessed`);
		}
		if (failures.length > 0) {
			throw new Error(`${failures.length} passkey assertion test(s) failed`);
		}
		console.log(`passkey_assertion_test: ${passed}/${tests.length} passed`);
	} finally {
		for (const name of names) {
			restore(name, traps[name]);
		}
	}
}

main().catch((err) => {
	console.error(err && err.stack ? err.stack : String(err));
	process.exitCode = 1;
});
