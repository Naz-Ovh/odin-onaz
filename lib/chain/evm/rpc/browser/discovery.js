// Optional, dependency-free EIP-6963 provider discovery for explicit browser
// host opt-in. It listens only on the caller-supplied EventTarget, never reads
// globalThis.ethereum, never performs provider requests and never selects a
// provider automatically. Pass discovery.provider_resolver() as host.js's
// create_imports options.provider only after an explicit discovery.select().
(function (root, factory) {
	"use strict";
	const api = factory();
	if (typeof module === "object" && module.exports) {
		module.exports = api;
		return;
	}
	if (root) {
		root.onazProviderDiscovery = api;
	}
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
	"use strict";

	const EVENTS = Object.freeze({
		ANNOUNCE: "eip6963:announceProvider",
		REQUEST: "eip6963:requestProvider",
	});
	const LIMITS = Object.freeze({
		MAX_PROVIDERS: 32,
		MAX_NAME_BYTES: 128,
		MAX_RDNS_BYTES: 253,
		MAX_ICON_BYTES: 65536,
		UUID_CHARS: 36,
	});
	const UUID_V4_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
	const EMPTY_LIST = Object.freeze([]);

	function hex_nibble(code) {
		if (code >= 48 && code <= 57) {
			return code - 48;
		}
		if (code >= 65 && code <= 70) {
			return code - 55;
		}
		if (code >= 97 && code <= 102) {
			return code - 87;
		}
		return -1;
	}

	function utf8_byte_length_bounded(value, max_bytes) {
		let bytes = 0;
		for (let i = 0; i < value.length; i += 1) {
			const code = value.charCodeAt(i);
			if (code < 0x80) {
				bytes += 1;
			} else if (code < 0x800) {
				bytes += 2;
			} else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < value.length) {
				const next = value.charCodeAt(i + 1);
				if (next >= 0xDC00 && next <= 0xDFFF) {
					bytes += 4;
					i += 1;
				} else {
					bytes += 3;
				}
			} else {
				bytes += 3;
			}
			if (bytes > max_bytes) {
				return bytes;
			}
		}
		return bytes;
	}

	function normalize_uuid(value) {
		if (typeof value !== "string" || value.length !== LIMITS.UUID_CHARS) {
			return null;
		}
		if (!UUID_V4_RE.test(value)) {
			return null;
		}
		return value.toLowerCase();
	}

	function valid_name(value) {
		if (typeof value !== "string" || value.length === 0 ||
			value.length > LIMITS.MAX_NAME_BYTES) {
			return false;
		}
		if (utf8_byte_length_bounded(value, LIMITS.MAX_NAME_BYTES) > LIMITS.MAX_NAME_BYTES) {
			return false;
		}
		if (value.trim().length === 0) {
			return false;
		}
		for (let i = 0; i < value.length; i += 1) {
			const code = value.charCodeAt(i);
			if (code < 0x20 || code === 0x7f) {
				return false;
			}
		}
		return true;
	}

	function valid_rdns(value) {
		if (typeof value !== "string" || value.length < 3 ||
			value.length > LIMITS.MAX_RDNS_BYTES) {
			return false;
		}
		if (value.indexOf(".") <= 0 || value.endsWith(".") || value.includes("..")) {
			return false;
		}
		const labels = value.split(".");
		if (labels.length < 2) {
			return false;
		}
		for (const label of labels) {
			if (label.length === 0 || label.length > 63) {
				return false;
			}
			if (label.charCodeAt(0) === 45 || label.charCodeAt(label.length - 1) === 45) {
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
			}
		}
		return true;
	}

	function valid_icon(value) {
		if (typeof value !== "string" || value.length < 12 ||
			value.length > LIMITS.MAX_ICON_BYTES) {
			return false;
		}
		if (utf8_byte_length_bounded(value, LIMITS.MAX_ICON_BYTES) > LIMITS.MAX_ICON_BYTES) {
			return false;
		}
		if (value.slice(0, 5).toLowerCase() !== "data:") {
			return false;
		}
		const comma = value.indexOf(",");
		if (comma < 0 || comma >= value.length - 1) {
			return false;
		}
		const header = value.slice(5, comma);
		if (header.length === 0 || header.length > 128) {
			return false;
		}
		const parts = header.split(";");
		const media_type = parts[0].toLowerCase();
		if (media_type !== "image/png" && media_type !== "image/svg+xml") {
			return false;
		}
		let base64 = false;
		let charset_seen = false;
		for (let i = 1; i < parts.length; i += 1) {
			const param = parts[i].toLowerCase();
			if (param === "base64") {
				if (base64 || i !== parts.length - 1) {
					return false;
				}
				base64 = true;
			} else if (param === "charset=utf-8" || param === "charset=us-ascii") {
				if (charset_seen) {
					return false;
				}
				charset_seen = true;
			} else {
				return false;
			}
		}
		const payload = value.slice(comma + 1);
		if (payload.length === 0 || payload.length > LIMITS.MAX_ICON_BYTES) {
			return false;
		}
		if (base64) {
			if (payload.length % 4 !== 0) {
				return false;
			}
			if (!/^[A-Za-z0-9+/]+={0,2}$/.test(payload)) {
				return false;
			}
			return true;
		}
		for (let i = 0; i < payload.length; i += 1) {
			const code = payload.charCodeAt(i);
			if (code <= 0x20 || code >= 0x7f) {
				return false;
			}
			if (code === 37) {
				if (i + 2 >= payload.length) {
					return false;
				}
				if (hex_nibble(payload.charCodeAt(i + 1)) < 0 ||
					hex_nibble(payload.charCodeAt(i + 2)) < 0) {
					return false;
				}
				i += 2;
			}
		}
		return true;
	}

	function capture_identity(event) {
		if (!event || typeof event !== "object") {
			return null;
		}
		const detail = event.detail;
		if (!detail || typeof detail !== "object") {
			return null;
		}
		const info = detail.info;
		if (!info || typeof info !== "object") {
			return null;
		}
		const uuid = normalize_uuid(info.uuid);
		if (uuid === null) {
			return null;
		}
		return { uuid, detail, info };
	}

	function make_provider_facade(provider, request_fn) {
		let events_state = 0; // 0 unresolved, 1 resolving, 2 supported, 3 unsupported
		let on_method = null;
		let remove_method = null;
		function resolve_events() {
			if (events_state === 2) {
				return true;
			}
			if (events_state !== 0) {
				return false;
			}
			events_state = 1;
			let on_fn = null;
			let remove_fn = null;
			try {
				on_fn = provider.on;
			} catch (_err) {
				on_fn = null;
			}
			if (typeof on_fn === "function") {
				try {
					remove_fn = provider.removeListener;
				} catch (_err) {
					remove_fn = null;
				}
			}
			if (typeof on_fn !== "function" || typeof remove_fn !== "function") {
				events_state = 3;
				on_method = null;
				remove_method = null;
				return false;
			}
			on_method = on_fn;
			remove_method = remove_fn;
			events_state = 2;
			return true;
		}
		function facade_on(event_name, listener) {
			if (!resolve_events()) {
				return undefined;
			}
			return on_method.call(provider, event_name, listener);
		}
		function facade_remove_listener(event_name, listener) {
			if (!resolve_events()) {
				return undefined;
			}
			return remove_method.call(provider, event_name, listener);
		}
		const facade = {
			request(args) {
				return request_fn.call(provider, args);
			},
		};
		Object.defineProperties(facade, {
			on: {
				enumerable: true,
				get() {
					return resolve_events() ? facade_on : undefined;
				},
			},
			removeListener: {
				enumerable: true,
				get() {
					return resolve_events() ? facade_remove_listener : undefined;
				},
			},
		});
		return Object.freeze(facade);
	}

	function parse_announcement(captured) {
		const info = captured.info;
		const name = info.name;
		if (!valid_name(name)) {
			return null;
		}
		const rdns = info.rdns;
		if (!valid_rdns(rdns)) {
			return null;
		}
		const icon = info.icon;
		if (!valid_icon(icon)) {
			return null;
		}
		const provider = captured.detail.provider;
		if (!provider || (typeof provider !== "object" && typeof provider !== "function")) {
			return null;
		}
		let request_fn;
		try {
			request_fn = provider.request;
		} catch (_err) {
			return null;
		}
		if (typeof request_fn !== "function") {
			return null;
		}
		const facade = make_provider_facade(provider, request_fn);
		const public_info = Object.freeze({
			uuid: captured.uuid,
			name,
			icon,
			rdns,
		});
		return Object.freeze({
			info: public_info,
			provider: facade,
		});
	}

	function create_discovery(options) {
		if (!options || typeof options !== "object") {
			throw new TypeError("create_discovery: options object is required");
		}
		const target = options.target;
		if (!target || typeof target.addEventListener !== "function" ||
			typeof target.removeEventListener !== "function" ||
			typeof target.dispatchEvent !== "function") {
			throw new TypeError("create_discovery: target must be an EventTarget-like object");
		}
		let max_providers = LIMITS.MAX_PROVIDERS;
		if (options.maxProviders !== undefined) {
			if (!Number.isInteger(options.maxProviders) ||
				options.maxProviders < 1 || options.maxProviders > LIMITS.MAX_PROVIDERS) {
				throw new TypeError(`create_discovery: maxProviders must be an integer 1..${LIMITS.MAX_PROVIDERS}`);
			}
			max_providers = options.maxProviders;
		}
		const on_update = options.onUpdate;
		if (on_update !== undefined && typeof on_update !== "function") {
			throw new TypeError("create_discovery: onUpdate must be a function");
		}

		const providers = new Map();
		let closed = false;
		let selected_uuid = null;
		let parsing = false;
		let snapshot_cache = null;

		function list() {
			if (closed) {
				return EMPTY_LIST;
			}
			if (snapshot_cache === null) {
				const entries = [];
				for (const record of providers.values()) {
					entries.push(record.info);
				}
				snapshot_cache = Object.freeze(entries);
			}
			return snapshot_cache;
		}

		function selected() {
			if (closed || selected_uuid === null) {
				return null;
			}
			const record = providers.get(selected_uuid);
			return record ? record.info : null;
		}

		function notify_update() {
			if (closed || on_update === undefined) {
				return;
			}
			try {
				on_update(list());
			} catch (_err) {
				// A caller callback cannot break discovery or escape into an event listener.
			}
		}

		function handle_announce(event) {
			if (closed || parsing || providers.size >= max_providers) {
				return;
			}
			parsing = true;
			let record = null;
			try {
				const captured = capture_identity(event);
				if (!captured || closed || providers.size >= max_providers) {
					return;
				}
				if (providers.has(captured.uuid)) {
					return;
				}
				record = parse_announcement(captured);
				if (!record || closed || providers.size >= max_providers ||
					providers.has(captured.uuid)) {
					record = null;
					return;
				}
				providers.set(captured.uuid, record);
				snapshot_cache = null;
			} catch (_err) {
				return;
			} finally {
				parsing = false;
			}
			if (record !== null) {
				notify_update();
			}
		}

		function announce_listener(event) {
			try {
				handle_announce(event);
			} catch (_err) {
				// Listener failures are contained; hostile metadata never escapes.
			}
		}

		function request_providers() {
			if (closed) {
				return false;
			}
			try {
				let event;
				if (typeof Event === "function") {
					event = new Event(EVENTS.REQUEST);
				} else {
					event = { type: EVENTS.REQUEST };
				}
				target.dispatchEvent(event);
				return true;
			} catch (_err) {
				return false;
			}
		}

		function select(uuid) {
			if (closed) {
				return false;
			}
			const normalized = normalize_uuid(uuid);
			if (normalized === null || !providers.has(normalized)) {
				return false;
			}
			selected_uuid = normalized;
			return true;
		}

		function clear_selection() {
			if (closed) {
				return false;
			}
			const had_selection = selected_uuid !== null;
			selected_uuid = null;
			return had_selection;
		}

		function provider_resolver() {
			return function resolve_selected_provider() {
				if (closed || selected_uuid === null) {
					return null;
				}
				const record = providers.get(selected_uuid);
				return record ? record.provider : null;
			};
		}

		function close() {
			if (closed) {
				return;
			}
			closed = true;
			selected_uuid = null;
			providers.clear();
			snapshot_cache = null;
			try {
				target.removeEventListener(EVENTS.ANNOUNCE, announce_listener);
			} catch (_err) {
				// The discovery is already closed; removal is best effort.
			}
		}

		try {
			target.addEventListener(EVENTS.ANNOUNCE, announce_listener);
		} catch (err) {
			close();
			throw err;
		}
		if (!request_providers()) {
			close();
			throw new Error("create_discovery: initial requestProvider dispatch failed");
		}

		return {
			list,
			selected,
			select,
			clear_selection,
			provider_resolver,
			request_providers,
			close,
		};
	}

	return {
		EVENTS,
		LIMITS,
		create_discovery,
	};
});
