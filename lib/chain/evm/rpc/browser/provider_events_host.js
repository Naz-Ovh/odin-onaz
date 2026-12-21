// Optional host wrapper for explicit EIP-1193 provider events. Load it only
// when the Odin event API is enabled with -define:EVM_PROVIDER_EVENTS=true.
// It wraps host.js imports without changing host.js or default modules. Events
// attach only for an explicitly opened provider channel; the opt-in wrapper
// never falls back to a global injected provider when none is passed explicitly.
(function (root, factory) {
	"use strict";
	const api = factory(root);
	if (typeof module === "object" && module.exports) {
		module.exports = api;
	}
	if (root) {
		root.onazProviderEventsHost = api;
	}
})(typeof globalThis !== "undefined" ? globalThis : this, function (root) {
	"use strict";

	const MODULE = "onaz_rpc_bridge";
	const MAX_PENDING_FAILURES = 64;
	const MAX_FAILURE_DRAIN = 256;

	function codec_api() {
		if (root && root.onazProviderEventsCodec) {
			return root.onazProviderEventsCodec;
		}
		if (typeof require === "function") {
			try {
				return require("./provider_events_codec.js");
			} catch (_err) {
				return null;
			}
		}
		return null;
	}

	function host_api() {
		if (root && root.onazRpcHost && typeof root.onazRpcHost.create_imports === "function") {
			return root.onazRpcHost;
		}
		if (typeof require === "function") {
			try {
				return require("./host.js");
			} catch (_err) {
				return null;
			}
		}
		return null;
	}

	function resolve_provider_value(configured) {
		// Explicit opt-in events require a caller-provided provider object/getter;
		// never read a global injected provider as an accidental fallback.
		if (configured === undefined || configured === null) {
			return null;
		}
		try {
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
			}
		} catch (_err) {
			return null;
		}
		return null;
	}

	function create_runtime() {
		return {
			sessions: new Map(),
			channel_sessions: new Map(),
			channel_providers: new Map(),
			next_handle: 1,
		};
	}

	function next_handle(runtime, codec) {
		while (runtime.next_handle <= codec.MAX_I32 && runtime.sessions.has(runtime.next_handle)) {
			runtime.next_handle += 1;
		}
		if (runtime.next_handle > codec.MAX_I32) {
			return 0;
		}
		const handle = runtime.next_handle;
		runtime.next_handle += 1;
		return handle;
	}

	function event_exports(wmi) {
		const ex = wmi && wmi.exports;
		if (!ex ||
			typeof ex.onaz_rpc_browser_alloc !== "function" ||
			typeof ex.onaz_rpc_browser_free !== "function" ||
			typeof ex.default_context_ptr !== "function" ||
			typeof ex.onaz_rpc_browser_provider_event !== "function" ||
			typeof ex.onaz_rpc_browser_provider_event_failure !== "function") {
			return null;
		}
		return ex;
	}

	function free_transfer(ex, ptr, total, ctx) {
		if (!ex || typeof ex.onaz_rpc_browser_free !== "function" || ptr === 0) {
			return;
		}
		try {
			ex.onaz_rpc_browser_free(ptr, total, ctx);
		} catch (_err) {
			// Best effort; event is already reported as failed.
		}
	}

	function queue_failure(session, failure_code, event_kind) {
		if (!session.active || session.cleaned) {
			return;
		}
		if (session.pending_count >= MAX_PENDING_FAILURES) {
			return;
		}
		const index = (session.pending_head + session.pending_count) % MAX_PENDING_FAILURES;
		session.pending_codes[index] = failure_code;
		session.pending_kinds[index] = event_kind;
		session.pending_count += 1;
	}

	function notify_failure(wmi, session, failure_code, event_kind) {
		const ex = event_exports(wmi);
		if (!ex) {
			return;
		}
		try {
			const ctx = ex.default_context_ptr();
			ex.onaz_rpc_browser_provider_event_failure(
				session.handle,
				failure_code,
				event_kind,
				ctx,
			);
		} catch (_err) {
			// Failure reporting never throws into the provider or recurses.
		}
	}

	function flush_failures(wmi, session) {
		if (!session.active || session.cleaned || session.reporting_failures ||
			session.pending_count === 0) {
			return;
		}
		session.reporting_failures = true;
		let rounds = 0;
		try {
			while (session.pending_count > 0 && session.active && !session.cleaned &&
				rounds < MAX_FAILURE_DRAIN) {
				const index = session.pending_head;
				const failure_code = session.pending_codes[index];
				const event_kind = session.pending_kinds[index];
				session.pending_head = (session.pending_head + 1) % MAX_PENDING_FAILURES;
				session.pending_count -= 1;
				rounds += 1;
				notify_failure(wmi, session, failure_code, event_kind);
			}
		} finally {
			if (rounds >= MAX_FAILURE_DRAIN) {
				session.pending_head = 0;
				session.pending_count = 0;
			}
			session.reporting_failures = false;
		}
	}

	function cleanup_session(runtime, session) {
		if (!session || session.cleaned) {
			return;
		}
		session.cleaned = true;
		session.active = false;
		session.pending_head = 0;
		session.pending_count = 0;
		runtime.sessions.delete(session.handle);
		if (runtime.channel_sessions.get(session.provider_handle) === session) {
			runtime.channel_sessions.delete(session.provider_handle);
		}
		// active is false before detaching so stale/reentrant listener calls cannot
		// deliver callbacks or queue failures while removeListener runs.
		const provider = session.provider;
		const remove_func = session.remove_func;
		if (provider && typeof remove_func === "function") {
			for (const [name, listener] of session.listeners) {
				try {
					remove_func.call(provider, name, listener);
				} catch (_err) {
					// Removal is best effort; active=false stops stale listeners.
				}
			}
		}
		session.listeners.length = 0;
		session.provider = null;
		session.on_func = null;
		session.remove_func = null;
	}

	function deliver_provider_event(wmi, codec, session, kind, event) {
		let encoded;
		try {
			encoded = codec.encode_provider_event(session.max_event_bytes, kind, event);
		} catch (_err) {
			queue_failure(session, codec.FAILURE_ALLOCATION, kind);
			return;
		}
		if (!encoded || encoded.status !== codec.ENCODE_OK ||
			!(encoded.payload instanceof Uint8Array)) {
			queue_failure(session, encoded ? encoded.status : codec.FAILURE_INVALID, kind);
			return;
		}
		const payload = encoded.payload;
		const total = payload.byteLength;
		if (total <= 0) {
			queue_failure(session, codec.FAILURE_INVALID, kind);
			return;
		}
		if (total > session.max_event_bytes || total > codec.MAX_I32) {
			queue_failure(session, codec.FAILURE_TOO_LARGE, kind);
			return;
		}
		if (!session.active) {
			return;
		}
		const ex = event_exports(wmi);
		if (!ex) {
			queue_failure(session, codec.FAILURE_ALLOCATION, kind);
			return;
		}
		const ctx = ex.default_context_ptr();
		let ptr;
		try {
			ptr = ex.onaz_rpc_browser_alloc(total, ctx) >>> 0;
		} catch (_err) {
			queue_failure(session, codec.FAILURE_ALLOCATION, kind);
			return;
		}
		if (ptr === 0) {
			queue_failure(session, codec.FAILURE_ALLOCATION, kind);
			return;
		}
		const buffer = wmi && wmi.memory && wmi.memory.buffer;
		if (!buffer || total > buffer.byteLength || ptr > buffer.byteLength - total) {
			free_transfer(ex, ptr, total, ctx);
			queue_failure(session, codec.FAILURE_ALLOCATION, kind);
			return;
		}
		try {
			new Uint8Array(buffer, ptr, total).set(payload);
		} catch (_err) {
			free_transfer(ex, ptr, total, ctx);
			queue_failure(session, codec.FAILURE_ALLOCATION, kind);
			return;
		}
		ex.onaz_rpc_browser_provider_event(session.handle, ptr, total, ctx);
	}

	function make_listener(wmi, codec, session, kind) {
		return function (event) {
			if (!session.active || session.cleaned) {
				return;
			}
			if (session.delivering || session.reporting_failures) {
				queue_failure(session, codec.FAILURE_REENTRANT, kind);
				return;
			}
			session.delivering = true;
			try {
				deliver_provider_event(wmi, codec, session, kind, event);
			} catch (_err) {
				queue_failure(session, codec.FAILURE_ALLOCATION, kind);
			} finally {
				session.delivering = false;
			}
			flush_failures(wmi, session);
		};
	}

	function open_event(runtime, wmi, codec, provider_handle, provider, mask, max_event_bytes) {
		if (!Number.isInteger(provider_handle) || provider_handle <= 0 ||
			provider_handle > codec.MAX_I32) {
			return -1;
		}
		if (!Number.isInteger(mask) || mask < 0 || mask > 31) {
			return -3;
		}
		if (!Number.isInteger(max_event_bytes) || max_event_bytes <= 0 ||
			max_event_bytes > codec.MAX_I32) {
			return -3;
		}
		if (!event_exports(wmi)) {
			return -2;
		}
		if (runtime.channel_sessions.has(provider_handle)) {
			return -3;
		}
		// Provider getters and on() can synchronously open or destroy a channel.
		// Reserve it until every listener has attached and ownership is confirmed.
		runtime.channel_sessions.set(provider_handle, null);
		try {
			return attach_event(runtime, wmi, codec, provider_handle, provider, mask, max_event_bytes);
		} finally {
			if (runtime.channel_sessions.get(provider_handle) === null) {
				runtime.channel_sessions.delete(provider_handle);
			}
		}
	}

	function attach_event(runtime, wmi, codec, provider_handle, provider, mask, max_event_bytes) {
		let on_func;
		let remove_func;
		try {
			on_func = provider.on;
			remove_func = provider.removeListener;
		} catch (_err) {
			return -3;
		}
		if (typeof on_func !== "function" || typeof remove_func !== "function") {
			return -2;
		}
		if (runtime.channel_providers.get(provider_handle) !== provider) return -1;
		const handle = next_handle(runtime, codec);
		if (handle === 0) {
			return -3;
		}
		const session = {
			handle,
			provider_handle,
			provider,
			on_func,
			remove_func,
			mask,
			max_event_bytes,
			listeners: [],
			active: false,
			delivering: false,
			reporting_failures: false,
			cleaned: false,
			pending_codes: new Uint8Array(MAX_PENDING_FAILURES),
			pending_kinds: new Uint8Array(MAX_PENDING_FAILURES),
			pending_head: 0,
			pending_count: 0,
		};
		for (const subscription of codec.SUBSCRIPTIONS) {
			if ((mask & subscription.bit) === 0) {
				continue;
			}
			const listener = make_listener(wmi, codec, session, subscription.kind);
			session.listeners.push([subscription.name, listener]);
			try {
				on_func.call(provider, subscription.name, listener);
				if (runtime.channel_providers.get(provider_handle) !== provider) {
					cleanup_session(runtime, session);
					return -1;
				}
			} catch (_err) {
				cleanup_session(runtime, session);
				return -3;
			}
		}
		runtime.sessions.set(handle, session);
		runtime.channel_sessions.set(provider_handle, session);
		session.active = true;
		return handle;
	}

	function close_event(runtime, handle) {
		const session = runtime.sessions.get(handle);
		if (!session) {
			return;
		}
		cleanup_session(runtime, session);
	}

	function close_provider_channel(runtime, provider_handle) {
		runtime.channel_providers.delete(provider_handle);
		const session = runtime.channel_sessions.get(provider_handle);
		if (session) {
			cleanup_session(runtime, session);
		}
	}

	function create_wrapped_module(wmi, codec, base_module, runtime, options, pending_providers) {
		return Object.assign({}, base_module, {
			bridge_provider_open: (max_response, capacity) => {
				let provider = null;
				try {
					provider = resolve_provider_value(options.provider);
				} catch (_err) {
					provider = null;
				}
				pending_providers.push(provider);
				let handle = 0;
				try {
					handle = base_module.bridge_provider_open(max_response, capacity);
				} catch (_err) {
					handle = 0;
				} finally {
					pending_providers.pop();
				}
				if (handle) {
					runtime.channel_providers.set(handle, provider);
					return handle;
				}
				return 0;
			},
			bridge_channel_close: (handle) => {
				try {
					close_provider_channel(runtime, handle);
				} catch (_err) {
					// Event cleanup is best effort; base close still runs.
				}
				try {
					base_module.bridge_channel_close(handle);
				} catch (_err) {
					// Closing is best effort.
				}
			},
			bridge_provider_event_open: (provider_handle, mask, max_event_bytes) => {
				try {
					if (!Number.isInteger(provider_handle) || provider_handle <= 0 ||
						provider_handle > codec.MAX_I32) {
						return -1;
					}
					const provider = runtime.channel_providers.get(provider_handle);
					if (!provider) {
						return -1;
					}
					return open_event(
						runtime,
						wmi,
						codec,
						provider_handle,
						provider,
						mask,
						max_event_bytes,
					);
				} catch (_err) {
					return -3;
				}
			},
			bridge_provider_event_close: (event_handle) => {
				try {
					close_event(runtime, event_handle);
				} catch (_err) {
					// Closing is idempotent best effort; Odin already unregistered.
				}
			},
		});
	}

	function create_imports(wmi, options) {
		const host = host_api();
		if (!host) {
			throw new Error("provider_events_host: host.js (onazRpcHost) must be loaded first");
		}
		const codec = codec_api();
		if (!codec || typeof codec.encode_provider_event !== "function" ||
			!Array.isArray(codec.SUBSCRIPTIONS)) {
			throw new Error("provider_events_host: provider_events_codec.js must be loaded first");
		}
		options = options || {};
		const host_options = Object.assign({}, options);
		const pending_providers = [];
		host_options.provider = () => pending_providers.length > 0
			? pending_providers[pending_providers.length - 1]
			: null;
		const base_imports = host.create_imports(wmi, host_options);
		const base_module = base_imports && base_imports[MODULE];
		if (!base_module) {
			throw new Error("provider_events_host: host.js returned no onaz_rpc_bridge module");
		}
		const runtime = create_runtime();
		const wrapped_module = create_wrapped_module(
			wmi,
			codec,
			base_module,
			runtime,
			options,
			pending_providers,
		);
		const imports = Object.assign({}, base_imports);
		imports[MODULE] = wrapped_module;
		return imports;
	}

	return {
		MODULE,
		create_imports,
	};
});
