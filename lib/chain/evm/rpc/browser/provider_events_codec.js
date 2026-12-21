// Optional bounded EIP-1193 provider event codec. Pure validation and manual
// UTF-8/JSON encoding; no host, WASM, provider or global provider access.
(function (root, factory) {
	"use strict";
	const api = factory();
	if (typeof module === "object" && module.exports) {
		module.exports = api;
	}
	if (root) {
		root.onazProviderEventsCodec = api;
	}
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
	"use strict";

	const MODULE = "onaz_rpc_bridge";
	const MAX_I32 = 0x7fffffff;
	const HEADER_SIZE = 32;
	const VERSION = 1;
	const KIND_CONNECT = 0;
	const KIND_DISCONNECT = 1;
	const KIND_ACCOUNTS_CHANGED = 2;
	const KIND_CHAIN_CHANGED = 3;
	const KIND_MESSAGE = 4;
	const FAILURE_INVALID = 0;
	const FAILURE_TOO_LARGE = 1;
	const FAILURE_REENTRANT = 2;
	const FAILURE_ALLOCATION = 3;
	const ENCODE_OK = 4;
	const MAX_JSON_DEPTH = 64;
	const CHUNK_SIZE = 512;
	const EMPTY_BYTES = new Uint8Array(0);
	const HEX_CHARS = "0123456789abcdef";
	const SUBSCRIPTIONS = [
		{ bit: 1, kind: KIND_CONNECT, name: "connect" },
		{ bit: 2, kind: KIND_DISCONNECT, name: "disconnect" },
		{ bit: 4, kind: KIND_ACCOUNTS_CHANGED, name: "accountsChanged" },
		{ bit: 8, kind: KIND_CHAIN_CHANGED, name: "chainChanged" },
		{ bit: 16, kind: KIND_MESSAGE, name: "message" },
	];
	const has_own = Object.prototype.hasOwnProperty;

	function hex_nibble(code) {
		if (code >= 48 && code <= 57) {
			return code - 48;
		}
		if (code >= 97 && code <= 102) {
			return code - 87;
		}
		if (code >= 65 && code <= 70) {
			return code - 55;
		}
		return -1;
	}

	function parse_chain_id(value) {
		if (typeof value !== "string") {
			return null;
		}
		const n = value.length;
		if (n < 3 || n > 18) {
			return null;
		}
		if (value.charCodeAt(0) !== 48 ||
			(value.charCodeAt(1) !== 120 && value.charCodeAt(1) !== 88)) {
			return null;
		}
		if (n > 3 && value.charCodeAt(2) === 48) {
			return null;
		}
		let result = 0n;
		for (let i = 2; i < n; i += 1) {
			const nibble = hex_nibble(value.charCodeAt(i));
			if (nibble < 0) {
				return null;
			}
			result = (result << 4n) | BigInt(nibble);
		}
		return result;
	}

	function write_address_hex(dst, offset, value) {
		if (typeof value !== "string" || value.length !== 42) {
			return false;
		}
		if (value.charCodeAt(0) !== 48 ||
			(value.charCodeAt(1) !== 120 && value.charCodeAt(1) !== 88)) {
			return false;
		}
		for (let i = 0; i < 20; i += 1) {
			const hi = hex_nibble(value.charCodeAt(2 + i * 2));
			const lo = hex_nibble(value.charCodeAt(3 + i * 2));
			if (hi < 0 || lo < 0) {
				return false;
			}
			dst[offset + i] = (hi << 4) | lo;
		}
		return true;
	}

	function read_property(object, key) {
		try {
			return { ok: true, value: object[key] };
		} catch (_err) {
			return { ok: false, value: undefined };
		}
	}

	function result(status, payload) {
		return { status, payload: payload || null };
	}

	function write_header(payload, kind, flags, error_code, chain_id, accounts_count, type_len, data_len) {
		payload[0] = VERSION;
		payload[1] = kind;
		payload[2] = flags;
		payload[3] = 0;
		const view = new DataView(payload.buffer, payload.byteOffset, payload.byteLength);
		view.setBigInt64(4, BigInt(error_code), true);
		view.setBigUint64(12, chain_id, true);
		view.setUint32(20, accounts_count, true);
		view.setUint32(24, type_len, true);
		view.setUint32(28, data_len, true);
	}

	function create_writer(limit) {
		const writer = {
			limit,
			total: 0,
			chunks: [],
			current: EMPTY_BYTES,
			current_len: 0,
			allocation_failed: false,
		};
		if (limit > 0) {
			try {
				writer.current = new Uint8Array(Math.min(CHUNK_SIZE, limit));
			} catch (_err) {
				writer.allocation_failed = true;
			}
		}
		return writer;
	}

	function write_failure(writer) {
		return writer.allocation_failed ? FAILURE_ALLOCATION : FAILURE_TOO_LARGE;
	}

	function start_next_chunk(writer) {
		if (writer.allocation_failed) {
			return false;
		}
		if (writer.current_len > 0) {
			try {
				writer.chunks.push(writer.current);
			} catch (_err) {
				writer.allocation_failed = true;
				return false;
			}
		}
		const remaining = writer.limit - writer.total;
		try {
			writer.current = new Uint8Array(Math.min(CHUNK_SIZE, remaining));
		} catch (_err) {
			writer.allocation_failed = true;
			return false;
		}
		writer.current_len = 0;
		return true;
	}

	function write_byte(writer, byte) {
		if (writer.allocation_failed || writer.total + 1 > writer.limit) {
			return false;
		}
		if (writer.current_len >= writer.current.length) {
			if (!start_next_chunk(writer)) {
				return false;
			}
		}
		writer.current[writer.current_len] = byte & 0xff;
		writer.current_len += 1;
		writer.total += 1;
		return true;
	}

	function write_ascii(writer, text) {
		const length = text.length;
		if (writer.allocation_failed || writer.total + length > writer.limit) {
			return false;
		}
		for (let i = 0; i < length; i += 1) {
			if (writer.current_len >= writer.current.length) {
				if (!start_next_chunk(writer)) {
					return false;
				}
			}
			writer.current[writer.current_len] = text.charCodeAt(i) & 0x7f;
			writer.current_len += 1;
			writer.total += 1;
		}
		return true;
	}

	function write_codepoint(writer, codepoint) {
		let size;
		if (codepoint <= 0x7f) {
			size = 1;
		} else if (codepoint <= 0x7ff) {
			size = 2;
		} else if (codepoint <= 0xffff) {
			size = 3;
		} else {
			size = 4;
		}
		if (writer.allocation_failed || writer.total + size > writer.limit) {
			return false;
		}
		if (size === 1) {
			return write_byte(writer, codepoint);
		}
		if (size === 2) {
			return write_byte(writer, 0xc0 | (codepoint >> 6)) &&
				write_byte(writer, 0x80 | (codepoint & 0x3f));
		}
		if (size === 3) {
			return write_byte(writer, 0xe0 | (codepoint >> 12)) &&
				write_byte(writer, 0x80 | ((codepoint >> 6) & 0x3f)) &&
				write_byte(writer, 0x80 | (codepoint & 0x3f));
		}
		return write_byte(writer, 0xf0 | (codepoint >> 18)) &&
			write_byte(writer, 0x80 | ((codepoint >> 12) & 0x3f)) &&
			write_byte(writer, 0x80 | ((codepoint >> 6) & 0x3f)) &&
			write_byte(writer, 0x80 | (codepoint & 0x3f));
	}

	function write_u_escape(writer, code) {
		if (writer.allocation_failed || writer.total + 6 > writer.limit) {
			return false;
		}
		return write_byte(writer, 92) &&
			write_byte(writer, 117) &&
			write_byte(writer, HEX_CHARS.charCodeAt((code >> 12) & 0xf)) &&
			write_byte(writer, HEX_CHARS.charCodeAt((code >> 8) & 0xf)) &&
			write_byte(writer, HEX_CHARS.charCodeAt((code >> 4) & 0xf)) &&
			write_byte(writer, HEX_CHARS.charCodeAt(code & 0xf));
	}

	function copy_writer(writer, dst, offset) {
		let position = offset;
		for (const chunk of writer.chunks) {
			dst.set(chunk, position);
			position += chunk.byteLength;
		}
		if (writer.current_len > 0) {
			dst.set(writer.current.subarray(0, writer.current_len), position);
			position += writer.current_len;
		}
		return position === offset + writer.total;
	}

	function write_raw_utf8(writer, value) {
		if (writer.allocation_failed) {
			return FAILURE_ALLOCATION;
		}
		if (value.length > writer.limit - writer.total) {
			return FAILURE_TOO_LARGE;
		}
		for (let i = 0; i < value.length; i += 1) {
			const code = value.charCodeAt(i);
			let codepoint = code;
			if (code >= 0xd800 && code <= 0xdbff) {
				if (i + 1 < value.length) {
					const low = value.charCodeAt(i + 1);
					if (low >= 0xdc00 && low <= 0xdfff) {
						codepoint = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
						i += 1;
					} else {
						codepoint = 0xfffd;
					}
				} else {
					codepoint = 0xfffd;
				}
			} else if (code >= 0xdc00 && code <= 0xdfff) {
				codepoint = 0xfffd;
			}
			if (!write_codepoint(writer, codepoint)) {
				return write_failure(writer);
			}
		}
		return ENCODE_OK;
	}

	function write_json_string(writer, value) {
		if (writer.allocation_failed) {
			return FAILURE_ALLOCATION;
		}
		const remaining = writer.limit - writer.total;
		if (remaining < 2 || value.length > remaining - 2) {
			return FAILURE_TOO_LARGE;
		}
		if (!write_byte(writer, 34)) {
			return write_failure(writer);
		}
		for (let i = 0; i < value.length; i += 1) {
			const code = value.charCodeAt(i);
			if (code === 34 || code === 92) {
				if (!write_byte(writer, 92) || !write_byte(writer, code)) {
					return write_failure(writer);
				}
			} else if (code < 0x20) {
				let ok = false;
				switch (code) {
				case 8:
					ok = write_byte(writer, 92) && write_byte(writer, 98);
					break;
				case 9:
					ok = write_byte(writer, 92) && write_byte(writer, 116);
					break;
				case 10:
					ok = write_byte(writer, 92) && write_byte(writer, 110);
					break;
				case 12:
					ok = write_byte(writer, 92) && write_byte(writer, 102);
					break;
				case 13:
					ok = write_byte(writer, 92) && write_byte(writer, 114);
					break;
				default:
					ok = write_u_escape(writer, code);
					break;
				}
				if (!ok) {
					return write_failure(writer);
				}
			} else if (code >= 0xd800 && code <= 0xdbff) {
				let paired = false;
				if (i + 1 < value.length) {
					const low = value.charCodeAt(i + 1);
					if (low >= 0xdc00 && low <= 0xdfff) {
						const codepoint = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
						if (!write_codepoint(writer, codepoint)) {
							return write_failure(writer);
						}
						i += 1;
						paired = true;
					}
				}
				if (!paired && !write_u_escape(writer, code)) {
					return write_failure(writer);
				}
			} else if (code >= 0xdc00 && code <= 0xdfff) {
				if (!write_u_escape(writer, code)) {
					return write_failure(writer);
				}
			} else if (!write_codepoint(writer, code)) {
				return write_failure(writer);
			}
		}
		if (!write_byte(writer, 34)) {
			return write_failure(writer);
		}
		return ENCODE_OK;
	}

	function write_json_array(writer, value, depth, active) {
		let length;
		try {
			length = value.length;
		} catch (_err) {
			return FAILURE_INVALID;
		}
		if (typeof length !== "number" || !Number.isInteger(length) || length < 0 || length > 0xffffffff) {
			return FAILURE_INVALID;
		}
		const minimum = length === 0 ? 2 : 2 * length + 1;
		if (minimum > writer.limit - writer.total) {
			return FAILURE_TOO_LARGE;
		}
		if (!write_ascii(writer, "[")) {
			return write_failure(writer);
		}
		active.add(value);
		let status = ENCODE_OK;
		try {
			for (let i = 0; i < length; i += 1) {
				if (i > 0 && !write_ascii(writer, ",")) {
					status = write_failure(writer);
					break;
				}
				let item;
				try {
					item = value[i];
				} catch (_err) {
					status = FAILURE_INVALID;
					break;
				}
				if (item === undefined || typeof item === "function" || typeof item === "symbol") {
					if (!write_ascii(writer, "null")) {
						status = write_failure(writer);
						break;
					}
				} else {
					status = write_json_value(writer, item, depth + 1, active);
					if (status !== ENCODE_OK) {
						break;
					}
				}
			}
		} finally {
			active.delete(value);
		}
		if (status !== ENCODE_OK) {
			return status;
		}
		if (!write_ascii(writer, "]")) {
			return write_failure(writer);
		}
		return ENCODE_OK;
	}

	// Untrusted object enumeration and Proxy traps are bounded by output budget,
	// depth and cycle checks; engine-side key enumerations remain outside control.
	function write_json_object(writer, value, depth, active) {
		if (!write_ascii(writer, "{")) {
			return write_failure(writer);
		}
		active.add(value);
		let status = ENCODE_OK;
		try {
			let count = 0;
			for (const key in value) {
				if (!has_own.call(value, key)) {
					continue;
				}
				let item;
				try {
					item = value[key];
				} catch (_err) {
					status = FAILURE_INVALID;
					break;
				}
				if (item === undefined || typeof item === "function" || typeof item === "symbol") {
					continue;
				}
				if (count > 0 && !write_ascii(writer, ",")) {
					status = write_failure(writer);
					break;
				}
				const key_status = write_json_string(writer, key);
				if (key_status !== ENCODE_OK) {
					status = key_status;
					break;
				}
				if (!write_ascii(writer, ":")) {
					status = write_failure(writer);
					break;
				}
				status = write_json_value(writer, item, depth + 1, active);
				if (status !== ENCODE_OK) {
					break;
				}
				count += 1;
			}
		} catch (_err) {
			status = FAILURE_INVALID;
		} finally {
			active.delete(value);
		}
		if (status !== ENCODE_OK) {
			return status;
		}
		if (!write_ascii(writer, "}")) {
			return write_failure(writer);
		}
		return ENCODE_OK;
	}

	function write_json_value(writer, value, depth, active) {
		if (depth > MAX_JSON_DEPTH) {
			return FAILURE_INVALID;
		}
		if (value === null) {
			return write_ascii(writer, "null") ? ENCODE_OK : write_failure(writer);
		}
		const value_type = typeof value;
		switch (value_type) {
		case "boolean":
			return write_ascii(writer, value ? "true" : "false") ? ENCODE_OK : write_failure(writer);
		case "number":
			if (!Number.isFinite(value)) {
				return write_ascii(writer, "null") ? ENCODE_OK : write_failure(writer);
			}
			return write_ascii(writer, String(value)) ? ENCODE_OK : write_failure(writer);
		case "string":
			return write_json_string(writer, value);
		case "bigint":
		case "undefined":
		case "function":
		case "symbol":
		default:
			return FAILURE_INVALID;
		case "object":
			break;
		}
		if (active.has(value)) {
			return FAILURE_INVALID;
		}
		let is_array;
		try {
			is_array = Array.isArray(value);
		} catch (_err) {
			return FAILURE_INVALID;
		}
		if (is_array) {
			return write_json_array(writer, value, depth, active);
		}
		return write_json_object(writer, value, depth, active);
	}

	function encode_chain_event(max, kind, event) {
		const read = read_property(event, "chainId");
		if (!read.ok) {
			return result(FAILURE_INVALID, null);
		}
		const chain_id = parse_chain_id(read.value);
		if (chain_id === null) {
			return result(FAILURE_INVALID, null);
		}
		if (HEADER_SIZE > max) {
			return result(FAILURE_TOO_LARGE, null);
		}
		const payload = new Uint8Array(HEADER_SIZE);
		write_header(payload, kind, 1, 0, chain_id, 0, 0, 0);
		return result(ENCODE_OK, payload);
	}

	function encode_accounts_event(max, event) {
		const read = read_property(event, "accounts");
		if (!read.ok) {
			return result(FAILURE_INVALID, null);
		}
		const accounts = read.value;
		let is_array;
		try {
			is_array = Array.isArray(accounts);
		} catch (_err) {
			return result(FAILURE_INVALID, null);
		}
		if (!is_array) {
			return result(FAILURE_INVALID, null);
		}
		let count;
		try {
			count = accounts.length;
		} catch (_err) {
			return result(FAILURE_INVALID, null);
		}
		if (typeof count !== "number" || !Number.isInteger(count) || count < 0 || count > 0xffffffff) {
			return result(FAILURE_INVALID, null);
		}
		const max_accounts = max >= HEADER_SIZE ? Math.floor((max - HEADER_SIZE) / 20) : -1;
		if (count > max_accounts) {
			return result(FAILURE_TOO_LARGE, null);
		}
		const total = HEADER_SIZE + count * 20;
		if (total > max) {
			return result(FAILURE_TOO_LARGE, null);
		}
		const payload = new Uint8Array(total);
		write_header(payload, KIND_ACCOUNTS_CHANGED, 0, 0, 0n, count, 0, 0);
		let offset = HEADER_SIZE;
		for (let i = 0; i < count; i += 1) {
			let value;
			try {
				value = accounts[i];
			} catch (_err) {
				return result(FAILURE_INVALID, null);
			}
			if (!write_address_hex(payload, offset, value)) {
				return result(FAILURE_INVALID, null);
			}
			offset += 20;
		}
		return result(ENCODE_OK, payload);
	}

	function encode_disconnect_event(max, event) {
		const error_read = read_property(event, "error");
		if (!error_read.ok) {
			return result(FAILURE_INVALID, null);
		}
		const error = error_read.value;
		if (error === null || (typeof error !== "object" && typeof error !== "function")) {
			return result(FAILURE_INVALID, null);
		}
		const code_read = read_property(error, "code");
		if (!code_read.ok) {
			return result(FAILURE_INVALID, null);
		}
		const code = code_read.value;
		if (typeof code !== "number" || !Number.isSafeInteger(code)) {
			return result(FAILURE_INVALID, null);
		}
		if (HEADER_SIZE > max) {
			return result(FAILURE_TOO_LARGE, null);
		}
		const payload = new Uint8Array(HEADER_SIZE);
		write_header(payload, KIND_DISCONNECT, 0, code, 0n, 0, 0, 0);
		return result(ENCODE_OK, payload);
	}

	function encode_message_event(max, event) {
		const type_read = read_property(event, "type");
		if (!type_read.ok) {
			return result(FAILURE_INVALID, null);
		}
		const type = type_read.value;
		if (typeof type !== "string") {
			return result(FAILURE_INVALID, null);
		}
		const data_read = read_property(event, "data");
		if (!data_read.ok) {
			return result(FAILURE_INVALID, null);
		}
		const data = data_read.value;
		if (HEADER_SIZE > max) {
			return result(FAILURE_TOO_LARGE, null);
		}
		const data_limit = max - HEADER_SIZE;
		if (type.length > data_limit) {
			return result(FAILURE_TOO_LARGE, null);
		}
		const writer = create_writer(data_limit);
		let status = write_raw_utf8(writer, type);
		if (status !== ENCODE_OK) {
			return result(status, null);
		}
		const type_len = writer.total;
		if (data !== undefined) {
			status = write_json_value(writer, data, 0, new WeakSet());
			if (status !== ENCODE_OK) {
				return result(status, null);
			}
		}
		const data_len = writer.total - type_len;
		const total = HEADER_SIZE + writer.total;
		if (total > max) {
			return result(FAILURE_TOO_LARGE, null);
		}
		const payload = new Uint8Array(total);
		write_header(payload, KIND_MESSAGE, 0, 0, 0n, 0, type_len, data_len);
		if (!copy_writer(writer, payload, HEADER_SIZE)) {
			return result(FAILURE_INVALID, null);
		}
		return result(ENCODE_OK, payload);
	}

	function encode_provider_event(max_event_bytes, kind, event) {
		const max = max_event_bytes;
		if (!Number.isInteger(max) || max < 0 || event === null || typeof event !== "object") {
			return result(FAILURE_INVALID, null);
		}
		try {
			switch (kind) {
			case KIND_CONNECT:
			case KIND_CHAIN_CHANGED:
				return encode_chain_event(max, kind, event);
			case KIND_ACCOUNTS_CHANGED:
				return encode_accounts_event(max, event);
			case KIND_DISCONNECT:
				return encode_disconnect_event(max, event);
			case KIND_MESSAGE:
				return encode_message_event(max, event);
			default:
				return result(FAILURE_INVALID, null);
			}
		} catch (_err) {
			return result(FAILURE_ALLOCATION, null);
		}
	}

	return {
		MODULE,
		MAX_I32,
		HEADER_SIZE,
		KIND_CONNECT,
		KIND_DISCONNECT,
		KIND_ACCOUNTS_CHANGED,
		KIND_CHAIN_CHANGED,
		KIND_MESSAGE,
		FAILURE_INVALID,
		FAILURE_TOO_LARGE,
		FAILURE_REENTRANT,
		FAILURE_ALLOCATION,
		ENCODE_OK,
		SUBSCRIPTIONS,
		encode_provider_event,
	};
});
