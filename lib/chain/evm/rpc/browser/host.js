// Dependency-free browser/worker/Node host bridge for onaz:chain/evm/rpc/browser.
// It uses native fetch, WebSocket, AbortController and TextEncoder/TextDecoder;
// it never reads DOM globals and holds no secrets. Configure the RPC endpoint
// and any injected EIP-1193 provider from the application, not from this file.
(function (root, factory) {
	"use strict";
	const api = factory();
	if (typeof module === "object" && module.exports) {
		module.exports = api;
	}
	if (root) {
		root.onazRpcHost = api;
	}
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
	"use strict";

	const MODULE = "onaz_rpc_bridge";
	const STATUS = Object.freeze({
		OK: 0,
		HTTP_FAILED: 1,
		HTTP_STATUS: 2,
		RESPONSE_TOO_LARGE: 3,
		WS_FAILED: 4,
		CUSTOM_FAILED: 5,
		NOT_CONFIGURED: 6,
		QUEUE_FULL: 7,
	});

	const WS_CONNECTING = 0;
	const WS_OPEN = 1;
	const MAX_I32 = 0x7fffffff;
	const encoder = new TextEncoder();
	const decoder = new TextDecoder("utf-8", { fatal: false });
	const defer = typeof queueMicrotask === "function"
		? queueMicrotask
		: (fn) => Promise.resolve().then(fn);

	function to_limit(value, fallback) {
		if (typeof value === "bigint") {
			if (value <= 0n) {
				return fallback;
			}
			if (value > BigInt(MAX_I32)) {
				return MAX_I32;
			}
			return Number(value);
		}
		if (typeof value === "number" && Number.isFinite(value) && value > 0) {
			return Math.min(MAX_I32, Math.floor(value));
		}
		return fallback;
	}

	function valid_capacity(capacity) {
		return Number.isInteger(capacity) && capacity > 0 && capacity <= MAX_I32;
	}

	function create_imports(wmi, options) {
		options = options || {};
		const channels = new Map();
		let next_handle = 1;

		function exports_ref() {
			const ex = wmi.exports;
			if (!ex || typeof ex.onaz_rpc_browser_deliver !== "function") {
				throw new Error("onazRpcHost: WasmMemoryInterface has no onaz exports yet");
			}
			return ex;
		}

		function context_ptr() {
			return exports_ref().default_context_ptr();
		}

		function new_handle() {
			while (next_handle <= 0x7fffffff && channels.has(next_handle)) {
				next_handle += 1;
			}
			if (next_handle > 0x7fffffff) {
				return 0;
			}
			const handle = next_handle;
			next_handle += 1;
			return handle;
		}

		function bytes_view(ptr, len) {
			if (len <= 0) {
				return new Uint8Array(0);
			}
			if (!ptr) {
				return null;
			}
			return wmi.loadBytesUnshared(ptr, len);
		}

		function deliver_chunks(handle, id, status, chunks, total) {
			const ex = exports_ref();
			const ctx = context_ptr();
			if (status !== STATUS.OK) {
				ex.onaz_rpc_browser_deliver(handle, id, status, 0, 0, ctx);
				return;
			}
			if (total <= 0) {
				ex.onaz_rpc_browser_deliver(handle, id, STATUS.OK, 0, 0, ctx);
				return;
			}
			const ptr = ex.onaz_rpc_browser_alloc(total, context_ptr()) >>> 0;
			if (ptr === 0) {
				ex.onaz_rpc_browser_deliver(handle, id, STATUS.CUSTOM_FAILED, 0, 0, ctx);
				return;
			}
			const dst = new Uint8Array(wmi.memory.buffer, ptr, total);
			let offset = 0;
			for (const chunk of chunks) {
				dst.set(chunk, offset);
				offset += chunk.byteLength;
			}
			ex.onaz_rpc_browser_deliver(handle, id, STATUS.OK, ptr, total, ctx);
		}

		function deliver_bytes(handle, id, status, bytes) {
			if (status !== STATUS.OK || bytes.byteLength === 0) {
				deliver_chunks(handle, id, status, [], 0);
				return;
			}
			deliver_chunks(handle, id, status, [bytes], bytes.byteLength);
		}

		function is_active(channel, id, entry) {
			return channels.get(channel.handle) === channel &&
				!channel.closed &&
				channel.pending.get(id) === entry;
		}

		// ---- fetch ----

		function open_fetch(url, max_response, capacity) {
			const raw_fetch = options.fetch || (typeof fetch === "function" ? fetch : null);
			if (typeof raw_fetch !== "function" || !valid_capacity(capacity)) {
				return 0;
			}
			const fetch_fn = raw_fetch.bind(globalThis);
			const handle = new_handle();
			if (handle === 0) {
				return 0;
			}
			channels.set(handle, {
				handle,
				kind: "fetch",
				url,
				max_response,
				max_pending: capacity,
				fetch_fn,
				pending: new Map(),
				closed: false,
			});
			return handle;
		}

		function start_fetch(handle, id, body_ptr, body_len) {
			try {
				const channel = channels.get(handle);
				if (!channel || channel.closed || channel.kind !== "fetch") {
					return STATUS.NOT_CONFIGURED;
				}
				if (channel.pending.has(id) || channel.pending.size >= channel.max_pending) {
					return STATUS.QUEUE_FULL;
				}
				const body = bytes_view(body_ptr, body_len);
				if (body === null || body_len < 0) {
					return STATUS.CUSTOM_FAILED;
				}
				const controller = new AbortController();
				const entry = { controller };
				channel.pending.set(id, entry);
				let promise;
				try {
					promise = channel.fetch_fn(channel.url, {
						method: "POST",
						headers: {
							"Content-Type": "application/json",
							"Accept": "application/json",
						},
						body,
						signal: controller.signal,
					});
				} catch (_err) {
					channel.pending.delete(id);
					return STATUS.HTTP_FAILED;
				}
				void handle_fetch(channel, id, entry, promise);
				return STATUS.OK;
			} catch (_err) {
				return STATUS.CUSTOM_FAILED;
			}
		}

		async function handle_fetch(channel, id, entry, promise) {
			let status = STATUS.OK;
			const chunks = [];
			let total = 0;
			try {
				const response = await promise;
				if (!is_active(channel, id, entry)) {
					return;
				}
				if (!response || !response.ok) {
					status = STATUS.HTTP_STATUS;
					try {
						if (response && response.body && typeof response.body.cancel === "function") {
							await response.body.cancel();
						}
					} catch (_err) {
						// Body already closed or aborted.
					}
				} else if (response.body && typeof response.body.getReader === "function") {
					const reader = response.body.getReader();
					try {
						for (;;) {
							const result = await reader.read();
							if (result.done) {
								break;
							}
							if (!is_active(channel, id, entry)) {
								await reader.cancel().catch(() => {});
								return;
							}
							const value = result.value;
							if (!value || value.byteLength === 0) {
								continue;
							}
							if (total + value.byteLength > channel.max_response) {
								status = STATUS.RESPONSE_TOO_LARGE;
								await reader.cancel().catch(() => {});
								chunks.length = 0;
								total = 0;
								break;
							}
							chunks.push(value);
							total += value.byteLength;
						}
					} catch (_err) {
						if (!is_active(channel, id, entry)) {
							return;
						}
						status = STATUS.HTTP_FAILED;
						chunks.length = 0;
						total = 0;
					}
				} else {
					const buffer = new Uint8Array(await response.arrayBuffer());
					if (!is_active(channel, id, entry)) {
						return;
					}
					if (buffer.byteLength > channel.max_response) {
						status = STATUS.RESPONSE_TOO_LARGE;
					} else if (buffer.byteLength > 0) {
						chunks.push(buffer);
						total = buffer.byteLength;
					}
				}
			} catch (_err) {
				if (!is_active(channel, id, entry)) {
					return;
				}
				status = STATUS.HTTP_FAILED;
				chunks.length = 0;
				total = 0;
			}
			if (!is_active(channel, id, entry)) {
				return;
			}
			channel.pending.delete(id);
			deliver_chunks(channel.handle, id, status, chunks, total);
		}

		function cancel_fetch(handle, id) {
			try {
				const channel = channels.get(handle);
				if (!channel || channel.kind !== "fetch") {
					return;
				}
				const entry = channel.pending.get(id);
				if (!entry) {
					return;
				}
				channel.pending.delete(id);
				entry.controller.abort();
			} catch (_err) {
				// Cancel is best effort; stale callback checks ignore removed entries.
			}
		}

		// ---- WebSocket ----

		function open_ws(url, max_response, capacity, max_pending_bytes) {
			const WS = options.WebSocket || (typeof WebSocket === "function" ? WebSocket : null);
			if (typeof WS !== "function" || !valid_capacity(capacity)) {
				return 0;
			}
			let socket;
			try {
				socket = new WS(url);
			} catch (_err) {
				return 0;
			}
			const handle = new_handle();
			if (handle === 0) {
				try {
					socket.close();
				} catch (_err) {
					// Socket was never open.
				}
				return 0;
			}
			const channel = {
				handle,
				kind: "ws",
				url,
				max_response,
				max_pending: capacity,
				max_pending_bytes,
				socket,
				queue: [],
				queued_bytes: 0,
				listeners: [],
				closed: false,
			};
			channels.set(handle, channel);

			const on_open = () => {
				if (channel.closed || channels.get(handle) !== channel) {
					return;
				}
				const queued = channel.queue;
				channel.queue = [];
				channel.queued_bytes = 0;
				for (const item of queued) {
					if (channel.closed) {
						return;
					}
					try {
						channel.socket.send(item.text);
					} catch (_err) {
						fail_ws(handle, STATUS.WS_FAILED);
						return;
					}
				}
			};
			const on_message = (event) => {
				if (channel.closed || channels.get(handle) !== channel) {
					return;
				}
				const data = event.data;
				if (typeof data !== "string") {
					fail_ws(handle, STATUS.WS_FAILED);
					return;
				}
				// UTF-8 byte length is never less than UTF-16 length; reject
				// oversized strings before allocating an encoded copy.
				if (data.length > channel.max_response) {
					fail_ws(handle, STATUS.RESPONSE_TOO_LARGE);
					return;
				}
				const encoded = encoder.encode(data);
				if (encoded.byteLength > channel.max_response) {
					fail_ws(handle, STATUS.RESPONSE_TOO_LARGE);
					return;
				}
				const ex = exports_ref();
				const ctx = context_ptr();
				const ptr = encoded.byteLength > 0
					? (ex.onaz_rpc_browser_alloc(encoded.byteLength, context_ptr()) >>> 0)
					: 0;
				if (encoded.byteLength > 0 && ptr === 0) {
					fail_ws(handle, STATUS.CUSTOM_FAILED);
					return;
				}
				if (ptr !== 0) {
					new Uint8Array(wmi.memory.buffer, ptr, encoded.byteLength).set(encoded);
				}
				ex.onaz_rpc_browser_ws_frame(handle, ptr, encoded.byteLength, ctx);
			};
			const on_error = () => {
				// The close event follows and reports Ws_Failed.
			};
			const on_close = () => {
				fail_ws(handle, STATUS.WS_FAILED);
			};
			const listeners = [
				["open", on_open],
				["message", on_message],
				["error", on_error],
				["close", on_close],
			];
			try {
				for (const [type, fn] of listeners) {
					socket.addEventListener(type, fn);
					channel.listeners.push([type, fn]);
				}
			} catch (_err) {
				detach_ws(channel);
				channels.delete(handle);
				try {
					socket.close();
				} catch (_close_err) {
					// Socket was never open.
				}
				return 0;
			}
			return handle;
		}

		function detach_ws(channel) {
			const socket = channel.socket;
			if (!socket) {
				return;
			}
			for (const [type, fn] of channel.listeners) {
				try {
					socket.removeEventListener(type, fn);
				} catch (_err) {
					// Socket may already be closed.
				}
			}
			channel.listeners.length = 0;
		}

		function fail_ws(handle, status) {
			const channel = channels.get(handle);
			if (!channel || channel.kind !== "ws" || channel.closed) {
				return;
			}
			channel.closed = true;
			channels.delete(handle);
			detach_ws(channel);
			channel.queue.length = 0;
			channel.queued_bytes = 0;
			try {
				channel.socket.close();
			} catch (_err) {
				// Socket may already be closed.
			}
			const ex = exports_ref();
			ex.onaz_rpc_browser_ws_closed(handle, status, context_ptr());
		}

		function start_ws(handle, id, body_ptr, body_len) {
			try {
				const channel = channels.get(handle);
				if (!channel || channel.closed || channel.kind !== "ws") {
					return STATUS.NOT_CONFIGURED;
				}
				const body = bytes_view(body_ptr, body_len);
				if (body === null || body_len < 0) {
					return STATUS.CUSTOM_FAILED;
				}
				const text = decoder.decode(body);
				const ready = channel.socket.readyState;
				if (ready === WS_OPEN) {
					const buffered = Number(channel.socket.bufferedAmount || 0);
					if (buffered + body_len > channel.max_pending_bytes) {
						return STATUS.QUEUE_FULL;
					}
					try {
						channel.socket.send(text);
					} catch (_err) {
						defer(() => fail_ws(handle, STATUS.WS_FAILED));
						return STATUS.WS_FAILED;
					}
					return STATUS.OK;
				}
				if (ready === WS_CONNECTING) {
					if (channel.queue.length >= channel.max_pending ||
						channel.queued_bytes + body_len > channel.max_pending_bytes) {
						return STATUS.QUEUE_FULL;
					}
					channel.queue.push({ id, text, bytes: body_len });
					channel.queued_bytes += body_len;
					return STATUS.OK;
				}
				defer(() => fail_ws(handle, STATUS.WS_FAILED));
				return STATUS.WS_FAILED;
			} catch (_err) {
				return STATUS.CUSTOM_FAILED;
			}
		}

		function cancel_ws(handle, id) {
			try {
				const channel = channels.get(handle);
				if (!channel || channel.kind !== "ws") {
					return;
				}
				for (let i = 0; i < channel.queue.length; i += 1) {
					if (channel.queue[i].id === id) {
						channel.queued_bytes -= channel.queue[i].bytes;
						channel.queue.splice(i, 1);
						return;
					}
				}
			} catch (_err) {
				// Cancel is best effort; stale frames are rejected by id.
			}
		}

		// ---- injected EIP-1193 provider ----

		function resolve_provider() {
			const configured = options.provider;
			if (configured && typeof configured.request === "function") {
				return configured;
			}
			if (typeof configured === "function") {
				try {
					const resolved = configured();
					if (resolved && typeof resolved.request === "function") {
						return resolved;
					}
				} catch (_err) {
					return null;
				}
				return null;
			}
			if (configured === undefined && typeof globalThis.ethereum === "object" &&
				globalThis.ethereum && typeof globalThis.ethereum.request === "function") {
				return globalThis.ethereum;
			}
			return null;
		}

		function open_provider(max_response, capacity) {
			const provider = resolve_provider();
			if (!provider || !valid_capacity(capacity)) {
				return 0;
			}
			const handle = new_handle();
			if (handle === 0) {
				return 0;
			}
			channels.set(handle, {
				handle,
				kind: "provider",
				provider,
				max_response,
				max_pending: capacity,
				pending: new Map(),
				closed: false,
			});
			return handle;
		}

		function start_provider(handle, id, body_ptr, body_len) {
			try {
				const channel = channels.get(handle);
				if (!channel || channel.closed || channel.kind !== "provider") {
					return STATUS.NOT_CONFIGURED;
				}
				if (channel.pending.has(id) || channel.pending.size >= channel.max_pending) {
					return STATUS.QUEUE_FULL;
				}
				const body = bytes_view(body_ptr, body_len);
				if (body === null || body_len < 0) {
					return STATUS.CUSTOM_FAILED;
				}
				let request;
				try {
					request = JSON.parse(decoder.decode(body));
				} catch (_err) {
					return STATUS.CUSTOM_FAILED;
				}
				if (!request || typeof request !== "object" || typeof request.method !== "string") {
					return STATUS.CUSTOM_FAILED;
				}
				const args = { method: request.method };
				if (Object.prototype.hasOwnProperty.call(request, "params")) {
					args.params = request.params;
				}
				const entry = {};
				channel.pending.set(id, entry);
				let promise;
				try {
					promise = Promise.resolve(channel.provider.request(args));
				} catch (err) {
					promise = Promise.reject(err);
				}
				void handle_provider(channel, id, entry, promise);
				return STATUS.OK;
			} catch (_err) {
				return STATUS.CUSTOM_FAILED;
			}
		}

		async function handle_provider(channel, id, entry, promise) {
			let status = STATUS.OK;
			let response = null;
			try {
				const result = await promise;
				if (!is_active(channel, id, entry)) {
					return;
				}
				const id_number = Number(id);
				try {
					response = JSON.stringify({
						jsonrpc: "2.0",
						id: id_number,
						result: result === undefined ? null : result,
					});
				} catch (_err) {
					status = STATUS.CUSTOM_FAILED;
				}
			} catch (err) {
				if (!is_active(channel, id, entry)) {
					return;
				}
				const id_number = Number(id);
				const code = err && Number.isSafeInteger(err.code) ? err.code : -32603;
				const message = err && typeof err.message === "string" && err.message.length > 0
					? err.message
					: "Provider error";
				const error_object = { code, message };
				if (err && err.data !== undefined) {
					try {
						JSON.stringify(err.data);
						error_object.data = err.data;
					} catch (_data_err) {
						// Omit non-serializable provider data.
					}
				}
				try {
					response = JSON.stringify({ jsonrpc: "2.0", id: id_number, error: error_object });
				} catch (_err) {
					response = JSON.stringify({
						jsonrpc: "2.0",
						id: id_number,
						error: { code: -32603, message: "Provider error" },
					});
				}
			}
			if (!is_active(channel, id, entry)) {
				return;
			}
			channel.pending.delete(id);
			if (status !== STATUS.OK || typeof response !== "string") {
				deliver_bytes(channel.handle, id, status === STATUS.OK ? STATUS.CUSTOM_FAILED : status, new Uint8Array(0));
				return;
			}
			// Reject strings whose UTF-16 length already exceeds the byte cap
			// before creating a UTF-8 copy; keep the exact byte check after.
			if (response.length > channel.max_response) {
				deliver_bytes(channel.handle, id, STATUS.RESPONSE_TOO_LARGE, new Uint8Array(0));
				return;
			}
			const encoded = encoder.encode(response);
			if (encoded.byteLength > channel.max_response) {
				deliver_bytes(channel.handle, id, STATUS.RESPONSE_TOO_LARGE, new Uint8Array(0));
				return;
			}
			deliver_bytes(channel.handle, id, STATUS.OK, encoded);
		}

		function cancel_provider(handle, id) {
			try {
				const channel = channels.get(handle);
				if (!channel || channel.kind !== "provider") {
					return;
				}
				channel.pending.delete(id);
			} catch (_err) {
				// Cancel is best effort; the provider promise cannot be aborted.
			}
		}

		function close_channel(handle) {
			const channel = channels.get(handle);
			if (!channel) {
				return;
			}
			channel.closed = true;
			channels.delete(handle);
			if (channel.kind === "fetch") {
				for (const entry of channel.pending.values()) {
					try {
						entry.controller.abort();
					} catch (_err) {
						// Best effort abort.
					}
				}
				channel.pending.clear();
				return;
			}
			if (channel.kind === "ws") {
				detach_ws(channel);
				channel.queue.length = 0;
				channel.queued_bytes = 0;
				try {
					channel.socket.close();
				} catch (_err) {
					// Socket may already be closed.
				}
				return;
			}
			if (channel.kind === "provider") {
				channel.pending.clear();
			}
		}

		return {
			[MODULE]: {
				bridge_fetch_open: (url_ptr, url_len, max_response, capacity) => {
					try {
						const url = decoder.decode(bytes_view(url_ptr, url_len) || new Uint8Array(0));
						return open_fetch(url, to_limit(max_response, 4 * 1024 * 1024), capacity);
					} catch (_err) {
						return 0;
					}
				},
				bridge_ws_open: (url_ptr, url_len, max_response, capacity, max_pending_bytes) => {
					try {
						const url = decoder.decode(bytes_view(url_ptr, url_len) || new Uint8Array(0));
						return open_ws(
							url,
							to_limit(max_response, 4 * 1024 * 1024),
							capacity,
							to_limit(max_pending_bytes, 4 * 1024 * 1024),
						);
					} catch (_err) {
						return 0;
					}
				},
				bridge_provider_open: (max_response, capacity) => {
					try {
						return open_provider(to_limit(max_response, 4 * 1024 * 1024), capacity);
					} catch (_err) {
						return 0;
					}
				},
				bridge_channel_close: (handle) => {
					try {
						close_channel(handle);
					} catch (_err) {
						// Closing is best effort.
					}
				},
				bridge_fetch_start: (handle, id, body_ptr, body_len) => start_fetch(handle, id, body_ptr, body_len),
				bridge_fetch_cancel: (handle, id) => cancel_fetch(handle, id),
				bridge_ws_start: (handle, id, body_ptr, body_len) => start_ws(handle, id, body_ptr, body_len),
				bridge_ws_cancel: (handle, id) => cancel_ws(handle, id),
				bridge_provider_start: (handle, id, body_ptr, body_len) => start_provider(handle, id, body_ptr, body_len),
				bridge_provider_cancel: (handle, id) => cancel_provider(handle, id),
			},
		};
	}

	return {
		MODULE,
		STATUS,
		create_imports,
	};
});
