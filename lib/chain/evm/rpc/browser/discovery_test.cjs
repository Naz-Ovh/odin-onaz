// Deterministic dependency-free tests for discovery.js and its existing
// host.js create_imports options.provider integration.
"use strict";
const assert = require("node:assert/strict");
const UUID_A = "11111111-1111-4111-8111-111111111111";
const UUID_B = "22222222-2222-4222-8222-222222222222";
const UUID_C = "33333333-3333-4333-8333-333333333333";
const UUID_D = "44444444-4444-4444-8444-444444444444";
const ICON_SVG = "data:image/svg+xml;base64,PHN2Zy8+";
const ICON_PNG = "data:image/png;base64,iVBORw0KGgo=";
const global_access = { ethereum: 0, document: 0 };
function make_provider(result) {
	const calls = [];
	return {
		calls,
		request(args) {
			calls.push(args);
			return Promise.resolve(result === undefined ? "0x1" : result);
		},
	};
}
function make_info(uuid, name, rdns, icon) {
	return { uuid, name, rdns, icon };
}
function make_detail(provider, info) {
	return { info, provider };
}
function create_dummy_target() {
	const listeners = new Map();
	const calls = { add: [], remove: [], dispatch: [] };
	return {
		calls,
		addEventListener(type, listener) {
			calls.add.push({ type, listener });
			if (!listeners.has(type)) listeners.set(type, []);
			listeners.get(type).push(listener);
		},
		removeEventListener(type, listener) {
			calls.remove.push({ type, listener });
			const entries = listeners.get(type);
			if (!entries) return;
			const index = entries.indexOf(listener);
			if (index >= 0) entries.splice(index, 1);
			if (entries.length === 0) listeners.delete(type);
		},
		dispatchEvent(event) {
			calls.dispatch.push(event.type);
			const entries = listeners.get(event.type);
			if (entries) for (const listener of entries.slice()) listener.call(this, event);
			return true;
		},
		listener_count(type) {
			const entries = listeners.get(type);
			return entries ? entries.length : 0;
		},
		announce_detail(detail) {
			const type = "eip6963:announceProvider";
			if (typeof Event !== "function") return this.dispatchEvent({ type, detail });
			const event = new Event(type);
			Object.defineProperty(event, "detail", { value: detail, enumerable: true, configurable: true });
			return this.dispatchEvent(event);
		},
		announce(provider, info) {
			return this.announce_detail(make_detail(provider, info));
		},
	};
}
function create_fake_wmi() {
	const memory = { buffer: new ArrayBuffer(1 << 16) };
	const delivered = [];
	const provider_events = [];
	const provider_event_failures = [];
	let next = 128;
	const read = (ptr, len) => {
		const n = Number(len);
		const p = Number(ptr);
		return n > 0 ? new Uint8Array(memory.buffer, p, n).slice() : new Uint8Array(0);
	};
	const exports = {
		default_context_ptr() { return 0; },
		onaz_rpc_browser_alloc(size) {
			const n = Number(size);
			if (!Number.isFinite(n) || n < 0) return 0;
			const ptr = next;
			next += n + 8;
			return next > memory.buffer.byteLength ? 0 : ptr;
		},
		onaz_rpc_browser_free() {},
		onaz_rpc_browser_deliver(handle, id, status, ptr, len) {
			const bytes = read(ptr, len);
			delivered.push({ handle, id, status, len: bytes.byteLength, bytes,
				text: new TextDecoder().decode(bytes) });
		},
		onaz_rpc_browser_provider_event(handle, ptr, len) {
			const bytes = read(ptr, len);
			provider_events.push({ handle, len: bytes.byteLength, bytes });
		},
		onaz_rpc_browser_provider_event_failure(handle, failure, kind) {
			provider_event_failures.push({ handle, failure, kind });
		},
	};
	return { memory, exports, delivered, provider_events, provider_event_failures,
		write_bytes(ptr, bytes) { new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes); },
		loadBytesUnshared(ptr, len) { return read(ptr, len); } };
}
function assert_facade(value, original) {
	assert.equal(typeof value.request, "function");
	assert.notEqual(value, original);
}
function make_event_provider(result) {
	const provider = make_provider(result);
	const listeners = new Map();
	const state = { on_reads: 0, remove_reads: 0, on_calls: 0, remove_calls: 0,
		on_this_ok: true, remove_this_ok: true };
	Object.defineProperty(provider, "on", {
		configurable: true,
		get() {
			state.on_reads += 1;
			return function(name, listener) {
				state.on_calls += 1;
				state.on_this_ok = state.on_this_ok && this === provider;
				if (!listeners.has(name)) listeners.set(name, []);
				listeners.get(name).push(listener);
			};
		},
	});
	Object.defineProperty(provider, "removeListener", {
		configurable: true,
		get() {
			state.remove_reads += 1;
			return function(name, listener) {
				state.remove_calls += 1;
				state.remove_this_ok = state.remove_this_ok && this === provider;
				const entries = listeners.get(name);
				if (!entries) return;
				const index = entries.indexOf(listener);
				if (index >= 0) entries.splice(index, 1);
				if (entries.length === 0) listeners.delete(name);
			};
		},
	});
	return { provider, listeners, state };
}
function make_hostile_event_provider() {
	const provider = make_provider("0xB");
	const state = { reads: 0 };
	for (const name of ["on", "removeListener"]) {
		Object.defineProperty(provider, name, { configurable: true, get() {
			state.reads += 1;
			throw new Error(`hostile ${name} getter`);
		} });
	}
	return { provider, state };
}
async function test_explicit_opt_in_and_host_selection(discovery_api, host_api) {
	const target = create_dummy_target();
	const provider = make_provider("0x1");
	const detail = make_detail(provider, make_info(UUID_A, "Alpha Wallet", "io.example.alpha", ICON_SVG));
	let request_dispatches = 0;
	target.addEventListener("eip6963:requestProvider", () => {
		request_dispatches += 1;
		target.announce_detail(detail);
	});
	const updates = [];
	const discovery = discovery_api.create_discovery({ target, onUpdate(list) { updates.push(list); } });
	try {
		assert.equal(request_dispatches, 1);
		assert.equal(discovery.list().length, 1);
		assert.equal(updates.length, 1);
		assert.equal(discovery.selected(), null, "announcements never auto-select");
		assert.equal(provider.calls.length, 0, "discovery never requests the provider");
		const first_list = discovery.list();
		assert.equal(Object.isFrozen(first_list), true);
		assert.equal(Object.isFrozen(first_list[0]), true);
		assert.equal("provider" in first_list[0], false, "metadata list hides provider");
		assert.equal(first_list, discovery.list(), "immutable list snapshot is cached");
		assert.equal(first_list[0], discovery.list()[0], "public info object is reused");
		assert.deepEqual(first_list[0], { uuid: UUID_A, name: "Alpha Wallet",
			icon: ICON_SVG, rdns: "io.example.alpha" });
		const wmi = create_fake_wmi();
		const bridge = host_api.create_imports(wmi, {
			provider: discovery.provider_resolver(),
		})[host_api.MODULE];
		assert.equal(bridge.bridge_provider_open(1024 * 1024, 4), 0);
		assert.equal(provider.calls.length, 0);
		assert.equal(discovery.select(UUID_A.toUpperCase()), true);
		assert.equal(discovery.selected(), first_list[0], "selected reuses frozen public info");
		const facade = discovery.provider_resolver()();
		assert_facade(facade, provider);
		assert.equal(facade, discovery.provider_resolver()(), "facade identity is stable");
		const handle = bridge.bridge_provider_open(1024 * 1024, 4);
		assert.ok(Number.isInteger(handle) && handle > 0);
		const request = new TextEncoder().encode(JSON.stringify({
			jsonrpc: "2.0", id: 7, method: "eth_chainId",
		}));
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle, 7, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(provider.calls.length, 1);
		assert.deepEqual(provider.calls[0], { method: "eth_chainId" });
		assert.equal(wmi.delivered.length, 1);
		assert.equal(wmi.delivered[0].status, host_api.STATUS.OK);
		const parsed = JSON.parse(wmi.delivered[0].text);
		assert.equal(parsed.id, 7);
		assert.equal(parsed.result, "0x1");
		bridge.bridge_channel_close(handle);
	} finally {
		discovery.close();
	}
}
async function test_validation_and_hostile_metadata(discovery_api) {
	const target = create_dummy_target();
	let updates = 0;
	const discovery = discovery_api.create_discovery({ target, onUpdate() { updates += 1; } });
	try {
		const provider = make_provider();
		const bad_uuid = ["", "not-a-uuid", "11111111-1111-3111-8111-111111111111",
			"11111111-1111-4111-1111-111111111111",
			"11111111-1111-4111-8111-11111111111", 123];
		for (const uuid of bad_uuid) {
			target.announce(provider, make_info(uuid, "Alpha", "io.example", ICON_SVG));
		}
		const bad_name = ["", "   ", "bad\u0000name",
			"a".repeat(discovery_api.LIMITS.MAX_NAME_BYTES + 1), "é".repeat(65), 42];
		for (const name of bad_name) {
			target.announce(provider, make_info(UUID_A, name, "io.example", ICON_SVG));
		}
		const bad_rdns = ["nodot", "io..example", "-io.example", "io-.example", "io.exa_mple",
			"io.example.", "é.example", "a".repeat(64) + ".io",
			"a".repeat(discovery_api.LIMITS.MAX_RDNS_BYTES + 1), 7];
		for (const rdns of bad_rdns) {
			target.announce(provider, make_info(UUID_A, "Alpha", rdns, ICON_SVG));
		}
		const bad_icon = ["https://example.invalid/icon.png", "data:text/plain,abc",
			"data:image/png;base64,!!!!", "data:image/png;base64,A",
			"data:image/png;base64,A=", "data:image/png;base64,A==",
			"data:image/png;base64,AAA==", "data:image/png;base64,AAAA=",
			"data:image/png;base64,AAAA===", "data:image/png;base64,",
			"data:image/png,abc def", "data:image/svg+xml,<svg%ZZ/>",
			"data:image/svg+xml,%", "data:image/svg+xml,%2", "data:image/svg+xml,%G0",
			"data:image/svg+xml;base64,PHN2Zy8+;x", "data:image/webp;base64,AAAA",
			"data:image/png;base64," + "A".repeat(discovery_api.LIMITS.MAX_ICON_BYTES), null];
		for (const icon of bad_icon) {
			target.announce(provider, make_info(UUID_A, "Alpha", "io.example", icon));
		}
		target.announce(null, make_info(UUID_A, "Alpha", "io.example", ICON_SVG));
		target.announce({}, make_info(UUID_A, "Alpha", "io.example", ICON_SVG));
		target.announce({ request: 1 }, make_info(UUID_A, "Alpha", "io.example", ICON_SVG));
		assert.equal(discovery.list().length, 0);
		assert.equal(updates, 0);
		const hostile_provider = {};
		Object.defineProperty(hostile_provider, "request", {
			get() { throw new Error("provider request getter"); },
		});
		target.announce(hostile_provider, make_info(UUID_A, "Alpha", "io.example", ICON_SVG));
		target.announce_detail({ get info() { throw new Error("info getter"); }, provider });
		target.announce_detail(make_detail(provider, new Proxy({}, {
			get() { throw new Error("info proxy"); },
		})));
		target.dispatchEvent({ type: "eip6963:announceProvider",
			get detail() { throw new Error("detail getter"); } });
		target.announce_detail({ info: make_info(UUID_A, "Alpha", "io.example", ICON_SVG),
			get provider() { throw new Error("provider getter"); } });
		assert.equal(discovery.list().length, 0);
		target.announce(provider, make_info(UUID_A.toUpperCase(), "Alpha Wallet",
			"io.example.alpha", ICON_SVG));
		assert.equal(discovery.list().length, 1);
		assert.equal(discovery.list()[0].uuid, UUID_A, "UUID v4 is normalized lowercase");
		assert.equal(updates, 1);
		assert.equal(provider.calls.length, 0);
		const boundary_name = "n".repeat(discovery_api.LIMITS.MAX_NAME_BYTES);
		const boundary_rdns = "a".repeat(63) + "." + "b".repeat(63) + "." +
			"c".repeat(63) + "." + "d".repeat(61);
		assert.equal(boundary_rdns.length, 253);
		target.announce(make_provider(), make_info(UUID_B, boundary_name, boundary_rdns, ICON_PNG));
		assert.equal(discovery.list().length, 2);
		const valid_icons = ["data:image/png;base64,AA==", "data:image/png;base64,AAA=",
			"data:image/png;base64,AAAA", "data:image/svg+xml,%3Csvg%2F%3E"];
		for (let i = 0; i < valid_icons.length; i += 1) {
			const uuid = `5555555${i}-5555-4555-8555-555555555555`;
			target.announce(make_provider(),
				make_info(uuid, `Valid ${i}`, "io.example.valid", valid_icons[i]));
		}
		assert.equal(discovery.list().length, 2 + valid_icons.length);
	} finally {
		discovery.close();
	}
}
async function test_bounds_and_duplicates(discovery_api) {
	const target = create_dummy_target();
	let updates = 0;
	const discovery = discovery_api.create_discovery({
		target, maxProviders: 2, onUpdate() { updates += 1; },
	});
	try {
		const info = (uuid, name) => make_info(uuid, name, "io.example", ICON_SVG);
		target.announce(make_provider("a"), info(UUID_A, "A"));
		target.announce(make_provider("b"), info(UUID_B, "B"));
		target.announce(make_provider("c"), info(UUID_C, "C"));
		assert.equal(discovery.list().length, 2);
		assert.equal(updates, 2);
		target.announce(make_provider("a"), info(UUID_A, "A"));
		target.announce(make_provider("spoof"), info(UUID_A, "Spoof"));
		assert.equal(discovery.list().length, 2);
		assert.equal(discovery.list()[0].name, "A");
		assert.equal(updates, 2);
		let full_reads = 0;
		target.dispatchEvent({ type: "eip6963:announceProvider",
			get detail() { full_reads += 1; throw new Error("full metadata"); } });
		assert.equal(full_reads, 0, "full discovery skips metadata parsing");
		let duplicate_reads = 0;
		const duplicate_info = {
			uuid: UUID_A,
			get name() { duplicate_reads += 1; throw new Error("duplicate name"); },
			get rdns() { duplicate_reads += 1; throw new Error("duplicate rdns"); },
			get icon() { duplicate_reads += 1; throw new Error("duplicate icon"); },
		};
		target.dispatchEvent({
			type: "eip6963:announceProvider",
			detail: { info: duplicate_info,
				get provider() { duplicate_reads += 1; throw new Error("duplicate provider"); } },
		});
		assert.equal(duplicate_reads, 0, "duplicate UUID skips remaining getters");
		assert.equal(discovery.list().length, 2);
	} finally {
		discovery.close();
	}
}
async function test_spoof_stale_selection_and_reentrancy(discovery_api) {
	const target = create_dummy_target();
	const original_provider = make_provider("original");
	const spoof_provider = make_provider("spoof");
	const original_detail = make_detail(original_provider,
		make_info(UUID_A, "Original", "io.example.original", ICON_SVG));
	let reentrant_updates = 0;
	let requested_again = false;
	let discovery;
	discovery = discovery_api.create_discovery({
		target,
		onUpdate() {
			reentrant_updates += 1;
			if (!requested_again) {
				requested_again = true;
				discovery.request_providers();
			}
			throw new Error("caller callback failure is contained");
		},
	});
	target.addEventListener("eip6963:requestProvider", () => {
		target.announce_detail(original_detail);
	});
	try {
		assert.equal(discovery.list().length, 0);
		assert.equal(discovery.request_providers(), true);
		assert.equal(discovery.list().length, 1);
		assert.equal(reentrant_updates, 1);
		assert.equal(discovery.select(UUID_A), true);
		const resolver = discovery.provider_resolver();
		const resolved_original = resolver();
		assert_facade(resolved_original, original_provider);
		assert.deepEqual(discovery.selected(), { uuid: UUID_A, name: "Original",
			icon: ICON_SVG, rdns: "io.example.original" });
		target.announce(spoof_provider, make_info(UUID_A, "Spoof", "io.example.spoof", ICON_PNG));
		assert.equal(discovery.list().length, 1);
		assert.equal(discovery.list()[0].name, "Original");
		assert.equal(resolver(), resolved_original, "spoof does not replace selected provider");
		assert.equal(spoof_provider.calls.length, 0);
		assert.equal(discovery.clear_selection(), true);
		assert.equal(resolver(), null);
		assert.equal(discovery.clear_selection(), false);
		let nested_attempts = 0;
		const hostile_info = {
			uuid: UUID_C, rdns: "io.example.gamma", icon: ICON_SVG,
			get name() {
				nested_attempts += 1;
				target.announce(make_provider("nested"),
					make_info(UUID_B, "Nested", "io.example.nested", ICON_SVG));
				return "Gamma";
			},
		};
		target.announce_detail(make_detail(make_provider("c"), hostile_info));
		const list = discovery.list();
		assert.equal(nested_attempts, 1);
		assert.equal(list.length, 2);
		assert.deepEqual(list.map((entry) => entry.uuid), [UUID_A, UUID_C]);
		assert.equal(original_provider.calls.length, 0);
		const reopen_target = create_dummy_target();
		let reopen_discovery;
		reopen_discovery = discovery_api.create_discovery({ target: reopen_target });
		const close_info = {
			uuid: UUID_D, rdns: "io.example.close", icon: ICON_SVG,
			get name() { reopen_discovery.close(); return "Close"; },
		};
		reopen_target.announce(make_provider("close"), close_info);
		assert.equal(reopen_discovery.list().length, 0);
		assert.equal(reopen_discovery.provider_resolver()(), null);
		assert.equal(reopen_target.listener_count("eip6963:announceProvider"), 0);
	} finally {
		discovery.close();
	}
}
async function test_close_unregisters_exactly(discovery_api) {
	const target = create_dummy_target();
	const discovery_a = discovery_api.create_discovery({ target });
	const discovery_b = discovery_api.create_discovery({ target });
	try {
		target.announce(make_provider("a"), make_info(UUID_A, "A", "io.example.a", ICON_SVG));
		assert.equal(discovery_a.list().length, 1);
		assert.equal(discovery_b.list().length, 1);
		assert.equal(target.listener_count("eip6963:announceProvider"), 2);
		assert.equal(discovery_a.select(UUID_A), true);
		const resolver_a = discovery_a.provider_resolver();
		assert_facade(resolver_a(), make_provider("unused"));
		const remove_before = target.calls.remove.length;
		discovery_a.close();
		discovery_a.close();
		assert.equal(target.calls.remove.length, remove_before + 1);
		assert.equal(target.calls.remove[remove_before].type, "eip6963:announceProvider");
		assert.equal(target.listener_count("eip6963:announceProvider"), 1);
		assert.equal(discovery_a.list().length, 0);
		assert.equal(discovery_a.selected(), null);
		assert.equal(discovery_a.select(UUID_A), false);
		assert.equal(discovery_a.clear_selection(), false);
		assert.equal(resolver_a(), null, "stale resolver returns null after close");
		const dispatch_before = target.calls.dispatch.length;
		assert.equal(discovery_a.request_providers(), false);
		assert.equal(target.calls.dispatch.length, dispatch_before);
		target.announce(make_provider("c"), make_info(UUID_C, "C", "io.example.c", ICON_SVG));
		assert.equal(discovery_a.list().length, 0);
		assert.equal(discovery_b.list().length, 2);
		assert.equal(discovery_b.select(UUID_C), true);
		discovery_b.close();
		assert.equal(target.listener_count("eip6963:announceProvider"), 0);
		assert.equal(discovery_b.provider_resolver()(), null);
	} finally {
		discovery_a.close();
		discovery_b.close();
	}
}
async function test_resolver_facade_reentrant_request_getter(discovery_api, host_api) {
	const target = create_dummy_target();
	const calls_a = [];
	let request_reads = 0;
	let second_function_calls = 0;
	let discovery;
	const provider_a = {};
	Object.defineProperty(provider_a, "request", {
		get() {
			request_reads += 1;
			if (request_reads > 1 && discovery) {
				discovery.select(UUID_B);
			}
			if (request_reads === 1) {
				return function(args) {
					calls_a.push(args);
					return Promise.resolve("0xA");
				};
			}
			return function() {
				second_function_calls += 1;
				return Promise.resolve("0xB");
			};
		},
	});
	const provider_b = make_provider("0xB");
	discovery = discovery_api.create_discovery({ target });
	try {
		target.announce(provider_b, make_info(UUID_B, "Beta", "io.example.beta", ICON_SVG));
		target.announce(provider_a, make_info(UUID_A, "Alpha", "io.example.alpha", ICON_SVG));
		assert.equal(request_reads, 1, "announcement captures request getter once");
		assert.equal(discovery.select(UUID_A), true);
		const resolver = discovery.provider_resolver();
		const facade_a = resolver();
		assert_facade(facade_a, provider_a);
		assert.equal(request_reads, 1);
		const wmi = create_fake_wmi();
		const bridge = host_api.create_imports(wmi, { provider: resolver })[host_api.MODULE];
		const handle_a = bridge.bridge_provider_open(1024 * 1024, 4);
		assert.ok(handle_a > 0);
		assert.equal(request_reads, 1, "host open does not re-read request getter");
		assert.equal(discovery.selected().uuid, UUID_A, "selection did not switch");
		const request = new TextEncoder().encode(JSON.stringify({
			jsonrpc: "2.0", id: 1, method: "eth_chainId",
		}));
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle_a, 1, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(calls_a.length, 1);
		assert.equal(second_function_calls, 0);
		assert.equal(provider_b.calls.length, 0);
		assert.equal(discovery.select(UUID_B), true);
		const handle_b = bridge.bridge_provider_open(1024 * 1024, 4);
		assert.ok(handle_b > 0);
		assert.equal(discovery.selected().uuid, UUID_B);
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle_a, 2, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(calls_a.length, 2, "opened handle keeps original provider facade");
		assert.equal(provider_b.calls.length, 0);
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle_b, 3, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(provider_b.calls.length, 1, "new handle uses new selection");
		discovery.close();
		assert.equal(resolver(), null);
		assert.equal(bridge.bridge_provider_open(1024 * 1024, 4), 0);
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle_b, 4, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(provider_b.calls.length, 2, "opened host channel remains valid until closed");
		bridge.bridge_channel_close(handle_a);
		bridge.bridge_channel_close(handle_b);
	} finally {
		discovery.close();
	}
}
async function test_provider_events_facade_integration(discovery_api, host_api) {
	const target = create_dummy_target();
	const a = make_event_provider("0xA");
	const b = make_hostile_event_provider();
	const provider = a.provider;
	const state = a.state;
	const provider_b = b.provider;
	const discovery = discovery_api.create_discovery({ target });
	try {
		target.announce(provider, make_info(UUID_A, "Events", "io.example.events", ICON_SVG));
		target.announce(provider_b, make_info(UUID_B, "Plain", "io.example.plain", ICON_SVG));
		assert.equal(discovery.select(UUID_A), true);
		assert.equal(state.on_reads, 0, "event getters untouched by announcement/selection");
		assert.equal(state.remove_reads, 0);
		const wmi = create_fake_wmi();
		const events_host = require("./provider_events_host.js");
		const bridge = events_host.create_imports(wmi, {
			provider: discovery.provider_resolver(),
		})[events_host.MODULE];
		const handle_a = bridge.bridge_provider_open(1024 * 1024, 4);
		assert.ok(handle_a > 0);
		const request = new TextEncoder().encode(JSON.stringify({
			jsonrpc: "2.0", id: 1, method: "eth_chainId",
		}));
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle_a, 1, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(provider.calls.length, 1);
		assert.equal(state.on_reads, 0, "request path never touches event getters");
		assert.equal(state.remove_reads, 0);
		assert.equal(state.on_calls, 0, "no implicit listeners before explicit event open");
		const event_handle = bridge.bridge_provider_event_open(handle_a, 4, 4096);
		assert.ok(event_handle > 0);
		assert.equal(state.on_reads, 1);
		assert.equal(state.remove_reads, 1);
		assert.equal(state.on_calls, 1);
		assert.equal(state.remove_calls, 0);
		const listeners = a.listeners.get("accountsChanged");
		assert.ok(Array.isArray(listeners) && listeners.length === 1);
		assert.equal(a.listeners.size, 1, "only explicitly requested mask attaches");
		for (const name of ["on", "removeListener"]) {
			Object.defineProperty(provider, name, {
				configurable: true,
				get() {
					state[`${name}_reads`] += 1;
					throw new Error(`changed ${name} getter`);
				},
			});
		}
		assert.equal(discovery.select(UUID_B), true);
		assert.equal(discovery.selected().uuid, UUID_B);
		const handle_b = bridge.bridge_provider_open(1024 * 1024, 4);
		assert.ok(handle_b > 0);
		assert.equal(bridge.bridge_provider_event_open(handle_b, 4, 4096), -2,
			"provider without event methods is unsupported");
		assert.equal(b.state.reads, 1, "hostile event getter contained during explicit open");
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle_a, 2, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(provider.calls.length, 2, "old open channel keeps old provider");
		wmi.write_bytes(256, request);
		assert.equal(bridge.bridge_provider_start(handle_b, 3, 256, request.byteLength), host_api.STATUS.OK);
		await new Promise((resolve) => setImmediate(resolve));
		assert.equal(provider_b.calls.length, 1, "new open channel uses new selection");
		listeners[0]({ accounts: ["0x" + "11".repeat(20)] });
		assert.equal(wmi.provider_events.length, 1);
		assert.equal(wmi.provider_events[0].handle, event_handle);
		assert.equal(wmi.provider_event_failures.length, 0);
		bridge.bridge_provider_event_close(event_handle);
		assert.equal(state.remove_calls, 1);
		assert.equal(state.remove_this_ok, true, "removeListener kept original provider this");
		assert.equal(state.on_this_ok, true, "on kept original provider this");
		assert.equal(a.listeners.size, 0, "matching listener detached");
		assert.equal(state.on_reads, 1, "cached event method pair did not re-read getters");
		assert.equal(state.remove_reads, 1);
		bridge.bridge_channel_close(handle_a);
		bridge.bridge_channel_close(handle_b);
	} finally {
		discovery.close();
	}
}
async function test_parse_reentry_and_nested_onUpdate(discovery_api) {
	const recursive_target = create_dummy_target();
	let recursive_calls = 0;
	const recursive_discovery = discovery_api.create_discovery({
		target: recursive_target, maxProviders: 4,
	});
	const recursive_provider = make_provider("recursive");
	const recursive_info = {
		uuid: UUID_A, rdns: "io.example.recursive", icon: ICON_SVG,
		get name() {
			recursive_calls += 1;
			if (recursive_calls <= 100) {
				recursive_target.announce(recursive_provider, recursive_info);
			}
			return "Recursive";
		},
	};
	try {
		recursive_target.announce(recursive_provider, recursive_info);
		assert.equal(recursive_calls, 1, "reentrant getter does not recurse parsing");
		assert.equal(recursive_discovery.list().length, 1);
		assert.equal(recursive_discovery.list()[0].name, "Recursive");
	} finally {
		recursive_discovery.close();
	}
	const target = create_dummy_target();
	let announcements = 0;
	const detail_a = make_detail(make_provider("a"),
		make_info(UUID_A, "A", "io.example.a", ICON_SVG));
	const detail_b = make_detail(make_provider("b"),
		make_info(UUID_B, "B", "io.example.b", ICON_SVG));
	let discovery;
	const updates = [];
	discovery = discovery_api.create_discovery({
		target,
		onUpdate(list) {
			updates.push(list);
			if (updates.length === 1) {
				discovery.request_providers();
			}
		},
	});
	target.addEventListener("eip6963:requestProvider", () => {
		announcements += 1;
		if (announcements === 1) {
			target.announce_detail(detail_a);
		} else if (announcements === 2) {
			target.announce_detail(detail_b);
		}
	});
	try {
		assert.equal(discovery.list().length, 0);
		assert.equal(discovery.request_providers(), true);
		assert.equal(announcements, 2);
		assert.equal(updates.length, 2, "legitimate nested onUpdate is preserved");
		assert.deepEqual(discovery.list().map((entry) => entry.uuid), [UUID_A, UUID_B]);
	} finally {
		discovery.close();
	}
}
async function test_setup_failures_and_commonjs_global(discovery_api) {
	assert.equal(Object.prototype.hasOwnProperty.call(globalThis, "onazProviderDiscovery"), false,
		"CommonJS require has no global side effect");
	const add_throw_target = create_dummy_target();
	const original_add = add_throw_target.addEventListener;
	add_throw_target.addEventListener = function(type, listener) {
		original_add.call(this, type, listener);
		throw new Error("addEventListener threw after register");
	};
	assert.throws(() => discovery_api.create_discovery({ target: add_throw_target }),
		/addEventListener threw after register/);
	assert.equal(add_throw_target.listener_count("eip6963:announceProvider"), 0);
	assert.deepEqual(add_throw_target.calls.remove.map((entry) => entry.type),
		["eip6963:announceProvider"]);
	const dispatch_fail_target = create_dummy_target();
	const original_dispatch = dispatch_fail_target.dispatchEvent;
	dispatch_fail_target.dispatchEvent = function(event) {
		if (event.type === "eip6963:requestProvider") {
			throw new Error("dispatch failed");
		}
		return original_dispatch.call(this, event);
	};
	assert.throws(() => discovery_api.create_discovery({ target: dispatch_fail_target }),
		/initial requestProvider dispatch failed/);
	assert.equal(dispatch_fail_target.listener_count("eip6963:announceProvider"), 0);
	assert.deepEqual(dispatch_fail_target.calls.remove.map((entry) => entry.type),
		["eip6963:announceProvider"]);
}
async function test_bounded_heap_measurement(discovery_api) {
	const sessions = 24;
	const cap = discovery_api.LIMITS.MAX_PROVIDERS;
	const announced_per_session = cap + 4;
	const icon_width = 2048;
	const icon_prefix = "data:image/svg+xml;base64,";
	const uuid_for = (index) => {
		const suffix = index.toString(16).padStart(12, "0").slice(-12);
		return `${suffix.slice(0, 8)}-${suffix.slice(8, 12)}-4000-8000-000000000001`;
	};
	const icon_for = (index) => {
		const unique = index.toString(36).padStart(8, "0").slice(-8);
		return icon_prefix + unique + "A".repeat(icon_width - unique.length);
	};
	if (typeof global.gc === "function") {
		global.gc();
	}
	const before = process.memoryUsage().heapUsed;
	const closed_sessions = [];
	for (let session = 0; session < sessions; session += 1) {
		const target = create_dummy_target();
		const discovery = discovery_api.create_discovery({ target, maxProviders: cap });
		for (let i = 0; i < announced_per_session; i += 1) {
			const index = session * 64 + i;
			target.announce(make_provider("0x1"), make_info(
				uuid_for(index),
				`Wallet ${session}/${i}`,
				`io.example.session${session}`,
				icon_for(index),
			));
		}
		const snapshot = discovery.list();
		assert.equal(snapshot.length, cap);
		for (let j = 0; j < 250; j += 1) {
			assert.equal(discovery.list(), snapshot, "list reuses immutable snapshot");
		}
		assert.equal(discovery.select(snapshot[0].uuid), true);
		assert.equal(discovery.provider_resolver()(), discovery.provider_resolver()());
		discovery.close();
		assert.equal(discovery.list().length, 0);
		closed_sessions.push(discovery);
	}
	if (typeof global.gc === "function") {
		global.gc();
	}
	const after = process.memoryUsage().heapUsed;
	const delta = after - before;
	console.log(
		`[heap] sessions=${sessions} cap=${cap} announced=${announced_per_session} ` +
		`icon_bytes=${icon_width} gc=${typeof global.gc === "function"} ` +
		`before=${before} after=${after} delta=${delta}`,
	);
	assert.equal(closed_sessions.length, sessions);
	assert.ok(Math.abs(delta) < 16 * 1024 * 1024,
		`bounded session heap delta exceeded 16 MiB: ${delta}`);
}
async function main() {
	const traps = {
		ethereum: Object.getOwnPropertyDescriptor(globalThis, "ethereum"),
		document: Object.getOwnPropertyDescriptor(globalThis, "document"),
	};
	const trap = (name) => Object.defineProperty(globalThis, name, {
		configurable: true,
		get() {
			global_access[name] += 1;
			throw new Error(`globalThis.${name} must not be read`);
		},
	});
	const restore = (name, descriptor) => descriptor === undefined
		? delete globalThis[name]
		: Object.defineProperty(globalThis, name, descriptor);
	trap("ethereum");
	trap("document");
	try {
		const discovery_api = require("./discovery.js");
		const host_api = require("./host.js");
		const tests = [
			["explicit opt-in and host selection", () => test_explicit_opt_in_and_host_selection(discovery_api, host_api)],
			["validation and hostile metadata", () => test_validation_and_hostile_metadata(discovery_api)],
			["bounds and duplicates", () => test_bounds_and_duplicates(discovery_api)],
			["spoof, stale selection and reentrancy", () => test_spoof_stale_selection_and_reentrancy(discovery_api)],
			["caller-driven close", () => test_close_unregisters_exactly(discovery_api)],
			["resolver facade and reentrant request getter", () => test_resolver_facade_reentrant_request_getter(discovery_api, host_api)],
			["provider events facade integration", () => test_provider_events_facade_integration(discovery_api, host_api)],
			["parse reentry and nested onUpdate", () => test_parse_reentry_and_nested_onUpdate(discovery_api)],
			["setup failures and CommonJS global", () => test_setup_failures_and_commonjs_global(discovery_api)],
			["bounded session heap measurement", () => test_bounded_heap_measurement(discovery_api)],
		];
		let passed = 0;
		const failures = [];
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
		assert.equal(global_access.ethereum, 0, "globalThis.ethereum was never accessed");
		assert.equal(global_access.document, 0, "globalThis.document was never accessed");
		if (failures.length > 0) throw new Error(`${failures.length} discovery test(s) failed`);
		console.log(`discovery_test: ${passed}/${tests.length} passed`);
	} finally {
		restore("ethereum", traps.ethereum);
		restore("document", traps.document);
	}
}
main().catch((err) => {
	console.error(err && err.stack ? err.stack : String(err));
	process.exitCode = 1;
});
