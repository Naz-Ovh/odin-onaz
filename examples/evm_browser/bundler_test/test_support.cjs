"use strict";

const SEL = Object.freeze({
	FETCH: 0,
	PROVIDER: 1,
	TRACKER_FETCH: 2,
	TRACKER_PROVIDER: 3,
	SMALL_FETCH: 4,
	POLICY_FETCH: 5,
});

const KIND = Object.freeze({
	DISCOVERY: 0,
	ESTIMATE_V07: 1,
	ESTIMATE_V08: 2,
	ESTIMATE_7702: 3,
	SEND_V07: 4,
	SEND_V08: 5,
	SEND_7702: 6,
});

const EVENT = Object.freeze({
	DISCOVERY: 1,
	ESTIMATE: 2,
	SEND: 3,
	TRACKER: 4,
	POLICY: 5,
});

const ERR = Object.freeze({
	NONE: 0,
	BUNDLER_CLIENT: 1,
	BUNDLER_CODEC: 2,
	USER_OPERATION: 3,
	BUNDLER_GAS: 4,
	RPC: 5,
	TRANSPORT: 6,
	DECODE: 7,
	CLIENT: 8,
	EIP1193: 9,
	REVERT: 10,
});

const OUTCOME = Object.freeze({
	UNKNOWN: 0,
	SUBMITTED: 1,
	REJECTED: 2,
});

const REASON = Object.freeze({
	NONE: 0,
	COMPLETED: 1,
	CANCELLED: 2,
	ATTEMPT_TIMEOUT: 3,
	OPERATION_TIMEOUT: 4,
	TRANSIENT_FAILURE: 5,
	FAILED: 6,
	RETRIES_EXHAUSTED: 7,
	ENDPOINT_UNAVAILABLE: 8,
});

const TSTATE = Object.freeze({
	IDLE: 0,
	PENDING: 1,
	SUCCESS: 2,
	REVERTED: 3,
	TIMED_OUT: 4,
	CANCELLED: 5,
	FAILED: 6,
});

const TACTION = Object.freeze({
	NONE: 0,
	WAIT: 1,
	SEND_POLL: 2,
});

const PACTION = Object.freeze({
	NONE: 0,
	START: 1,
	RETRY_SCHEDULED: 2,
	TERMINAL: 3,
});

const PSTATUS = Object.freeze({
	NONE: 0,
	OK: 1,
	DISABLED: 2,
	INVALID: 3,
	FULL: 4,
	OVERFLOW: 5,
	STALE: 6,
	NOT_FOUND: 7,
	ENDPOINT_UNAVAILABLE: 8,
});

const GAS_ERR = Object.freeze({
	NONE: 0,
	NULL_OP: 1,
	INVALID_SIZE: 2,
	INVALID_JSON: 3,
	WRONG_TYPE: 4,
	DUPLICATE_FIELD: 5,
	MISSING_FIELD: 6,
	UNEXPECTED_FIELD: 7,
	INVALID_QUANTITY: 8,
	OVERFLOW: 9,
	ALLOC_FAILED: 10,
});

const DECODE_ERR = Object.freeze({
	INVALID_JSON: 1,
	INVALID_ENVELOPE: 2,
	MISSING_RESULT: 3,
	MISSING_ERROR: 4,
	INVALID_ID: 5,
	INVALID_QUANTITY: 6,
	INVALID_HEX: 7,
	INVALID_ADDRESS: 8,
	INVALID_HASH: 9,
	OVERFLOW: 10,
	MISSING_FIELD: 11,
	WRONG_TYPE: 12,
	ALLOCATION_FAILED: 13,
});

const TRANSPORT_ERR = Object.freeze({
	HTTP_FAILED: 4,
	HTTP_STATUS: 5,
	RESPONSE_TOO_LARGE: 6,
});

const BUNDLER_CLIENT_ERR = Object.freeze({
	HASH_MISMATCH: 7,
});

const CLIENT_ERR = Object.freeze({
	INVALID_PARAMS: 9,
});

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function add_reader_methods(api) {
	api.read_text = function read_text(ptr_name, len_name) {
		const len = Number(api.call(len_name));
		if (len <= 0) {
			return "";
		}
		const ptr = Number(api.call(ptr_name)) >>> 0;
		const bytes = new Uint8Array(api.ctx.wmi.memory.buffer, ptr, len);
		return Buffer.from(bytes).toString("utf8");
	};
	api.read_hash = function read_hash(ptr_name) {
		const ptr = Number(api.call(ptr_name)) >>> 0;
		api.assert(ptr !== 0, "hash pointer");
		const bytes = new Uint8Array(api.ctx.wmi.memory.buffer, ptr, 32);
		return "0x" + Buffer.from(bytes).toString("hex");
	};
	api.read_addresses = function read_addresses() {
		const count = Number(api.call("bt_discovery_count"));
		if (count === 0) {
			return [];
		}
		const ptr = Number(api.call("bt_discovery_addresses_ptr")) >>> 0;
		api.assert(ptr !== 0, "discovery address pointer");
		const bytes = new Uint8Array(api.ctx.wmi.memory.buffer, ptr, count * 20);
		const addresses = [];
		for (let i = 0; i < count; i += 1) {
			const slice = bytes.slice(i * 20, (i + 1) * 20);
			addresses.push("0x" + Buffer.from(slice).toString("hex"));
		}
		return addresses;
	};
	api.read_error = function read_error() {
		return {
			cls: Number(api.call("bt_last_error_class")),
			variant: Number(api.call("bt_last_error_variant")),
			code: Number(api.call("bt_last_error_code")),
			message: api.read_text("bt_last_error_message_ptr", "bt_last_error_message_len"),
			data: api.read_text("bt_last_error_data_ptr", "bt_last_error_data_len"),
		};
	};
	api.assert_no_error = function assert_no_error(label) {
		api.assert(Number(api.call("bt_last_error_class")) === ERR.NONE, label + ": no error");
	};
	api.read_tracker_error = function read_tracker_error() {
		return {
			cls: Number(api.call("bt_tracker_error_class")),
			variant: Number(api.call("bt_tracker_error_variant")),
			code: Number(api.call("bt_tracker_error_code")),
			message: api.read_text("bt_tracker_error_message_ptr", "bt_tracker_error_message_len"),
			data: api.read_text("bt_tracker_error_data_ptr", "bt_tracker_error_data_len"),
		};
	};
	api.read_send = function read_send() {
		return {
			has: Number(api.call("bt_send_has_result")) === 1,
			outcome: Number(api.call("bt_send_outcome")),
			user_hash: api.read_hash("bt_send_user_hash_ptr"),
			returned_hash: api.read_hash("bt_send_returned_hash_ptr"),
		};
	};
}

function add_wire_helpers(api) {
	api.fetch_calls = function fetch_calls() {
		return api.fixture.state.calls.filter((call) => call.channel === "fetch");
	};
	api.provider_server_calls = function provider_server_calls() {
		return api.fixture.state.calls.filter((call) => call.channel === "provider");
	};
	api.assert_fetch_wire = function assert_fetch_wire(record, method, params, label) {
		api.assert(record !== undefined, label + ": request recorded");
		if (!record) {
			return;
		}
		api.assert(record.channel === "fetch", label + ": fetch channel");
		api.assert(record.raw === JSON.stringify(record.body), label + ": canonical raw JSON");
		api.assert(record.body.jsonrpc === "2.0", label + ": jsonrpc version");
		api.assert(typeof record.body.id === "number", label + ": numeric id");
		api.assert(record.body.method === method, label + ": method " + method);
		api.assert(
			JSON.stringify(record.body.params) === JSON.stringify(params),
			label + ": exact params",
		);
	};
	api.assert_provider_wire = function assert_provider_wire(provider_call, method, params, label) {
		api.assert(provider_call !== undefined, label + ": provider call recorded");
		if (!provider_call) {
			return;
		}
		api.assert(provider_call.method === method, label + ": provider method " + method);
		api.assert(
			JSON.stringify(provider_call.params) === JSON.stringify(params),
			label + ": exact provider params",
		);
	};
	api.assert_pending = function assert_pending(sel, expected, label) {
		api.assert(
			Number(api.call("bt_pending", sel)) === expected,
			`${label}: pending ${expected}`,
		);
	};
	api.assert_tracker_local_pending = function assert_tracker_local_pending(expected, label) {
		api.assert(
			Number(api.call("bt_tracker_local_pending")) === expected,
			`${label}: local tracker pending ${expected}`,
		);
	};
}

function create_api(ctx, fixture) {
	const api = {
		ctx,
		fixture,
		passed: 0,
		SEL,
		KIND,
		EVENT,
		ERR,
		OUTCOME,
		REASON,
		TSTATE,
		TACTION,
		PACTION,
		PSTATUS,
		GAS_ERR,
		DECODE_ERR,
		TRANSPORT_ERR,
		BUNDLER_CLIENT_ERR,
		CLIENT_ERR,
		assert(condition, message) {
			if (!condition) {
				throw new Error("assertion failed: " + message);
			}
			api.passed += 1;
		},
		call(name, ...args) {
			return ctx.call(name, ...args);
		},
		wait_event(predicate, timeout_ms) {
			return ctx.wait_event(predicate, timeout_ms);
		},
		reset_case() {
			fixture.reset();
			ctx.clear_events();
		},
		async assert_no_event(label, ms = 40) {
			const before = ctx.events.length;
			await sleep(ms);
			api.assert(ctx.events.length === before, label + ": no unexpected callback");
		},
		async wait_calls(expected, label, timeout_ms = 2000) {
			const start = Date.now();
			while (fixture.state.calls.length < expected) {
				if (Date.now() - start > timeout_ms) {
					throw new Error(`${label}: timed out waiting for ${expected} fixture calls`);
				}
				await sleep(2);
			}
		},
	};
	add_reader_methods(api);
	add_wire_helpers(api);
	return api;
}

module.exports = {
	SEL,
	KIND,
	EVENT,
	ERR,
	OUTCOME,
	REASON,
	TSTATE,
	TACTION,
	PACTION,
	PSTATUS,
	GAS_ERR,
	DECODE_ERR,
	TRANSPORT_ERR,
	BUNDLER_CLIENT_ERR,
	CLIENT_ERR,
	sleep,
	create_api,
};
