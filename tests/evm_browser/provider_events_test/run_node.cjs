// Reproducible opt-in js_wasm32 provider event regression suite. It builds a
// dedicated module with -define:EVM_PROVIDER_EVENTS=true using a generated
// test-file overlay, then drives it through provider_events_host.js with a
// dummy EIP-1193 provider. No default example module or default host.js code is
// loaded or edited by this suite.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const {
	ADDR_A,
	ADDR_B,
	FAILURE_INVALID,
	FAILURE_TOO_LARGE,
	FAILURE_REENTRANT,
	FAILURE_ALLOCATION,
	HOST_JS_PATH,
	CODEC_JS_PATH,
	PROVIDER_EVENTS_HOST_JS_PATH,
	odin_root,
	build_opt_in_wasm,
	create_dummy_provider,
	create_hostile_events_provider,
	load_host_modules,
	instantiate,
} = require("./fixtures.cjs");

let passed = 0;
function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
	passed += 1;
}
function call(ctx, name, ...args) {
	return ctx.exports[name](...args, ctx.exports.default_context_ptr());
}
function normal_events(ctx) {
	return ctx.state.events.filter((event) => event.failure === null);
}
function failure_events(ctx) {
	return ctx.state.events.filter((event) => event.failure !== null);
}
function reset(ctx, provider) {
	ctx.state.events.length = 0;
	ctx.state.notes.length = 0;
	ctx.state.failures.length = 0;
	provider.stats.onGets = 0;
	provider.stats.removeGets = 0;
	provider.stats.onCalls.length = 0;
	provider.stats.removeCalls.length = 0;
	provider.stats.requests.length = 0;
}
function assert_no_recursion(ctx) {
	assert(call(ctx, "evm_events_test_max_depth") <= 1, "callback depth never exceeds one");
}

function run_valid_events(wasm_bytes, measure) {
		// 1. Explicit opt-in, all event kinds, validation failures, UTF-8 JSON.
		const provider = create_dummy_provider();
		const ctx = instantiate(wasm_bytes, provider);
		measure.initial = ctx.state.wasm_memory_initial;
		assert(call(ctx, "evm_events_test_init_provider") === 0, "provider adapter init");
		assert(provider.stats.requests.length === 0, "init makes no provider request");
		assert(provider.stats.onGets === 0 && provider.stats.onCalls.length === 0, "init attaches no listeners");
		assert(call(ctx, "evm_events_test_open", 31, 4096, 0) === 0, "open all events");
		assert(provider.stats.onCalls.join(",") ===
			"connect,disconnect,accountsChanged,chainChanged,message", "only requested masks subscribed");
		assert(provider.stats.onGets === 1, "provider.on read once on open");
		assert(provider.activeListenerCount() === 5, "five listeners attached");

		provider.emit("connect", { chainId: "0x7a69" });
		provider.emit("chainChanged", { chainId: "0xffffffffffffffff" });
		provider.emit("accountsChanged", { accounts: [ADDR_A, ADDR_B] });
		provider.emit("accountsChanged", { accounts: [] });
		provider.emit("disconnect", { error: { code: 4900, message: "gone" } });
		provider.emit("disconnect", { error: { code: -32603 } });
		provider.emit("message", { type: "eth_subscription", data: { id: 7, ok: true } });
		provider.emit("message", { type: "raw", data: "hello" });
		provider.emit("message", { type: "empty", data: undefined });
		const unicode_data = { s: "héllo\n\"\\", arr: [1, true, null, [2, 3]] };
		provider.emit("message", { type: "uni✓", data: unicode_data });
		assert(normal_events(ctx).length === 10, "all valid events delivered");
		assert(failure_events(ctx).length === 0, "valid events have no failures");
		assert(JSON.stringify(normal_events(ctx)[0]) === JSON.stringify({
			kind: 0, chain_present: true, chain_id: "31337", error_code: 0,
			accounts: [], message_type: "", message_data: "", failure: null,
		}), "connect event shape");
		assert(normal_events(ctx)[1].kind === 3 &&
			normal_events(ctx)[1].chain_id === "18446744073709551615", "chainChanged u64 max");
		assert(normal_events(ctx)[2].kind === 2 && normal_events(ctx)[2].accounts.length === 2 &&
			normal_events(ctx)[2].accounts[0] === ADDR_A &&
			normal_events(ctx)[2].accounts[1] === ADDR_B, "accountsChanged addresses decoded");
		assert(normal_events(ctx)[3].accounts.length === 0, "empty accountsChanged valid");
		assert(normal_events(ctx)[4].error_code === 4900 &&
			normal_events(ctx)[5].error_code === -32603, "disconnect safe integer codes");
		assert(normal_events(ctx)[6].message_data === '{"id":7,"ok":true}', "message JSON object");
		assert(normal_events(ctx)[7].message_data === '"hello"', "message string is JSON text");
		assert(normal_events(ctx)[8].message_data === "", "message undefined data is empty");
		assert(normal_events(ctx)[9].message_type === "uni✓", "message type UTF-8");
		assert(normal_events(ctx)[9].message_data === JSON.stringify(unicode_data),
			"message data UTF-8, escaping and nesting");
		assert(provider.stats.requests.length === 0, "events cause no provider request");

	return { provider, ctx };
}

function run_invalid_events(wasm_bytes, measure, provider, ctx) {
		// Invalid/hostile events report visible failure notifications.
		reset(ctx, provider);
		provider.emit("connect", { chainId: "7a69" });
		provider.emit("connect", { chainId: "0x01" });
		provider.emit("connect", { chainId: "0x10000000000000000" });
		provider.emit("connect", { chainId: 1 });
		provider.emit("accountsChanged", { accounts: "not-array" });
		provider.emit("accountsChanged", { accounts: ["0x1234"] });
		provider.emit("disconnect", { error: { code: "4001" } });
		provider.emit("disconnect", { error: null });
		provider.emit("message", { type: 3, data: "x" });
		provider.emit("message", { type: "x", data: 10n });
		const circular = { a: 1 };
		circular.self = circular;
		provider.emit("message", { type: "x", data: circular });
		const deep = [];
		let cursor = deep;
		for (let i = 0; i < 100; i += 1) {
			const next = [];
			cursor.push(next);
			cursor = next;
		}
		provider.emit("message", { type: "x", data: deep });
		let getter_touched = 0;
		const hostile_event = {};
		Object.defineProperty(hostile_event, "chainId", {
			get() {
				getter_touched += 1;
				throw new Error("hostile getter");
			},
		});
		provider.emit("chainChanged", hostile_event);
		const hostile_proxy = new Proxy({}, {
			get() {
				throw new Error("hostile proxy");
			},
		});
		provider.emit("connect", hostile_proxy);
		const getter_data_event = {
			type: "x",
			get data() {
				getter_touched += 1;
				throw new Error("hostile data getter");
			},
		};
		provider.emit("message", getter_data_event);
		assert(getter_touched === 2, "hostile getters were accessed and contained");
		assert(normal_events(ctx).length === 0, "invalid/hostile events are not normal events");
		assert(failure_events(ctx).length === 15, "every invalid/hostile event reported");
		assert(failure_events(ctx).every((event) => event.failure === FAILURE_INVALID),
			"invalid failures classified Invalid_Event");
		assert(failure_events(ctx)[0].kind === 0 && failure_events(ctx)[4].kind === 2 &&
			failure_events(ctx)[6].kind === 1 && failure_events(ctx)[8].kind === 4,
			"failure retains originating event kind");
		assert_no_recursion(ctx);
		assert(call(ctx, "evm_events_test_close") === 0, "close all-event session");
		assert(provider.activeListenerCount() === 0, "close detaches listeners");
		measure.after = ctx.wmi.memory.buffer.byteLength;

}

function run_caps_and_mask(wasm_bytes, measure) {
		// 2. Byte cap and bounded message serializer failures.
		const cap_provider = create_dummy_provider();
		const cap_ctx = instantiate(wasm_bytes, cap_provider);
		assert(call(cap_ctx, "evm_events_test_init_provider") === 0, "cap provider init");
		assert(call(cap_ctx, "evm_events_test_open", 31, 64, 0) === 0, "open with 64 byte cap");
		cap_provider.emit("accountsChanged", { accounts: [ADDR_A] });
		cap_provider.emit("accountsChanged", { accounts: [ADDR_A, ADDR_B] });
		cap_provider.emit("connect", { chainId: "0x0" });
		cap_provider.emit("message", { type: "x", data: "x".repeat(64) });
		cap_provider.emit("message", { type: "y".repeat(100000), data: null });
		cap_provider.emit("message", { type: "x", data: new Array(1000000) });
		cap_provider.emit("message", { type: "t", data: "a".repeat(29) });
		assert(normal_events(cap_ctx).length === 3, "boundary-size events delivered");
		assert(normal_events(cap_ctx)[0].accounts.length === 1, "one address fits 64-byte cap");
		assert(normal_events(cap_ctx)[1].chain_id === "0", "zero chain id valid");
		assert(normal_events(cap_ctx)[2].kind === 4 &&
			normal_events(cap_ctx)[2].message_data.length === 31, "exact 64-byte message delivered");
		assert(failure_events(cap_ctx).length === 4, "oversize events reported");
		assert(failure_events(cap_ctx).every((event) => event.failure === FAILURE_TOO_LARGE),
			"oversize failures classified Event_Too_Large");
		assert(failure_events(cap_ctx)[0].kind === 2 && failure_events(cap_ctx)[1].kind === 4 &&
			failure_events(cap_ctx)[2].kind === 4, "oversize failure retains event kind");
		assert_no_recursion(cap_ctx);
		assert(call(cap_ctx, "evm_events_test_close") === 0, "close capped session");

		// 3. Mask selection and empty mask.
		const mask_provider = create_dummy_provider();
		const mask_ctx = instantiate(wasm_bytes, mask_provider);
		assert(call(mask_ctx, "evm_events_test_init_provider") === 0, "mask provider init");
		assert(call(mask_ctx, "evm_events_test_open", 1 | 8, 0, 0) === 0, "open connect+chain mask");
		assert(mask_provider.stats.onCalls.join(",") === "connect,chainChanged",
			"mask attaches only selected listeners");
		mask_provider.emit("accountsChanged", { accounts: [ADDR_A] });
		assert(mask_ctx.state.events.length === 0, "unsubscribed event never attached/delivered");
		mask_provider.emit("connect", { chainId: "0x1" });
		assert(normal_events(mask_ctx).length === 1, "subscribed connect delivered");
		assert(call(mask_ctx, "evm_events_test_close") === 0, "close mask session");
		assert(call(mask_ctx, "evm_events_test_close") === 0, "double close safe");
		assert(call(mask_ctx, "evm_events_test_close_zero") === 0, "zero/nil close safe");

		const empty_provider = create_dummy_provider();
		const empty_ctx = instantiate(wasm_bytes, empty_provider);
		assert(call(empty_ctx, "evm_events_test_init_provider") === 0, "empty mask provider init");
		assert(call(empty_ctx, "evm_events_test_open", 0, 0, 0) === 0, "empty mask open");
		assert(empty_provider.activeListenerCount() === 0 &&
			empty_provider.stats.onCalls.length === 0, "empty mask attaches no listeners");
		assert(call(empty_ctx, "evm_events_test_close") === 0, "close empty mask");

}

function run_open_and_hostile(wasm_bytes, measure) {
		// 4. Open errors and duplicate session.
		const error_provider = create_dummy_provider();
		const error_ctx = instantiate(wasm_bytes, error_provider);
		assert(call(error_ctx, "evm_events_test_open_nil_provider") === 10, "nil adapter Not_Configured");
		assert(call(error_ctx, "evm_events_test_init_provider") === 0, "error provider init");
		assert(call(error_ctx, "evm_events_test_open_invalid", 0) === 20, "nil callback Wrong_Type");
		assert(call(error_ctx, "evm_events_test_open_invalid", 1) === 20, "negative max Wrong_Type");
		assert(call(error_ctx, "evm_events_test_open", 1, 0, 0) === 0, "first session open");
		assert(call(error_ctx, "evm_events_test_open", 1, 0, 0) === 12, "duplicate session Custom_Failed");
		assert(call(error_ctx, "evm_events_test_close") === 0, "close first session");
		assert(call(error_ctx, "evm_events_test_open", 1, 0, 0) === 0, "reopen after close");
		assert(call(error_ctx, "evm_events_test_close") === 0, "close reopened");

		// 5. Hostile provider getter/proxy, partial attach cleanup, throwing remove.
		const hostile_provider = create_hostile_events_provider();
		const hostile_ctx = instantiate(wasm_bytes, hostile_provider);
		hostile_provider._setMode("throw-on-getter");
		assert(call(hostile_ctx, "evm_events_test_init_provider") === 0, "hostile provider init");
		hostile_provider.stats.onGets = 0;
		assert(call(hostile_ctx, "evm_events_test_open", 1, 0, 0) === 12,
			"hostile on getter -> Custom_Failed");
		assert(hostile_provider.stats.onGets === 1, "hostile on getter accessed once and contained");
		hostile_provider._setMode("throw-on-attach");
		hostile_provider.stats.onCalls.length = 0;
		hostile_provider.stats.removeCalls.length = 0;
		assert(call(hostile_ctx, "evm_events_test_open", 1 | 8, 0, 0) === 12,
			"partial attach failure Custom_Failed");
		assert(hostile_provider.stats.onCalls.join(",") === "connect,chainChanged",
			"attach failure stops at failed listener");
		assert(hostile_provider.activeListenerCount() === 0, "partial attach cleaned up");
		assert(hostile_provider.stats.removeCalls.includes("connect"),
			"already attached listener removed after failure");
		hostile_provider._setMode("throw-on-remove");
		assert(call(hostile_ctx, "evm_events_test_open", 1, 0, 0) === 0, "open before throwing remove");
		const removed_before = hostile_provider.stats.removeCalls.length;
		hostile_provider.emit("connect", {
			get chainId() {
				throw new Error("hostile chain");
			},
		});
		assert(failure_events(hostile_ctx).length === 1 &&
			failure_events(hostile_ctx)[0].failure === FAILURE_INVALID, "hostile event getter reported");
		assert(call(hostile_ctx, "evm_events_test_close") === 0,
			"close tolerates throwing removeListener");
		assert(hostile_provider.stats.removeCalls.length > removed_before,
			"removeListener attempted on close");
		hostile_provider._setMode("normal");
		hostile_provider.emit("connect", { chainId: "0x1" });
		assert(hostile_ctx.state.events.length === 1, "no callbacks after close with throwing remove");
		assert(call(hostile_ctx, "evm_events_test_destroy_provider") === 0, "destroy hostile provider");

		// 6. Missing provider event methods returns Unsupported_Transport.
		const missing_provider = { request: () => Promise.resolve("0x1") };
		const missing_ctx = instantiate(wasm_bytes, missing_provider);
		assert(call(missing_ctx, "evm_events_test_init_provider") === 0,
			"missing event methods provider init");
		assert(call(missing_ctx, "evm_events_test_open", 1, 0, 0) === 11,
			"missing on/removeListener Unsupported_Transport");

}

function run_reentrant_destroy(wasm_bytes, measure) {
		// 7. Reentrant close from callback.
		const reentrant_provider = create_dummy_provider();
		const reentrant_ctx = instantiate(wasm_bytes, reentrant_provider);
		assert(call(reentrant_ctx, "evm_events_test_init_provider") === 0, "reentrant provider init");
		assert(call(reentrant_ctx, "evm_events_test_open", 1 | 2, 0, 1) === 0,
			"reentrant close open");
		reentrant_provider.emit("connect", { chainId: "0x1" });
		assert(normal_events(reentrant_ctx).length === 1, "event delivered before reentrant close");
		assert(reentrant_ctx.state.notes.join(",") === "1", "callback continued after reentrant close");
		assert(reentrant_provider.activeListenerCount() === 0, "reentrant close detaches listeners");
		reentrant_provider.emit("disconnect", { error: { code: 4900 } });
		assert(reentrant_ctx.state.events.length === 1, "no callback after reentrant close");
		assert(call(reentrant_ctx, "evm_events_test_open", 1, 0, 0) === 0,
			"reopen after reentrant close");
		reentrant_provider.emit("connect", { chainId: "0x2" });
		assert(normal_events(reentrant_ctx).length === 2 &&
			normal_events(reentrant_ctx)[1].chain_id === "2", "reopened session works");
		assert(call(reentrant_ctx, "evm_events_test_close") === 0, "close reopened reentrant provider");

		// 8. Reentrant adapter destroy + session close from callback.
		const destroy_provider = create_dummy_provider();
		const destroy_ctx = instantiate(wasm_bytes, destroy_provider);
		assert(call(destroy_ctx, "evm_events_test_init_provider") === 0, "destroy provider init");
		assert(call(destroy_ctx, "evm_events_test_open", 1 | 2, 0, 2) === 0,
			"destroy callback open");
		destroy_provider.emit("connect", { chainId: "0x1" });
		assert(normal_events(destroy_ctx).length === 1, "event delivered before reentrant destroy");
		assert(destroy_ctx.state.notes.join(",") === "2", "callback continued after reentrant destroy");
		assert(destroy_provider.activeListenerCount() === 0, "destroy callback detaches listeners");
		assert(call(destroy_ctx, "evm_events_test_open", 1, 0, 0) === 10,
			"open after destroy Not_Configured");
		assert(call(destroy_ctx, "evm_events_test_close") === 0, "close after destroy safe");
		destroy_provider.emit("connect", { chainId: "0x1" });
		assert(destroy_ctx.state.events.length === 1, "no callback after adapter destroy");

		// 9. Adapter destroy outside callback detaches listeners immediately.
		const adapter_provider = create_dummy_provider();
		const adapter_ctx = instantiate(wasm_bytes, adapter_provider);
		assert(call(adapter_ctx, "evm_events_test_init_provider") === 0, "adapter destroy provider init");
		assert(call(adapter_ctx, "evm_events_test_open", 1 | 2, 0, 0) === 0, "adapter destroy open");
		assert(adapter_provider.activeListenerCount() === 2, "listeners active before destroy");
		const remove_before_destroy = adapter_provider.stats.removeCalls.length;
		assert(call(adapter_ctx, "evm_events_test_destroy_provider") === 0,
			"destroy adapter outside callback");
		assert(adapter_provider.activeListenerCount() === 0,
			"adapter destroy detaches listeners immediately");
		assert(adapter_provider.stats.removeCalls.length >= remove_before_destroy + 2,
			"adapter destroy calls removeListener for both listeners");
		assert(call(adapter_ctx, "evm_events_test_open", 1, 0, 0) === 10,
			"open destroyed adapter Not_Configured");
		adapter_provider.emit("connect", { chainId: "0x1" });
		assert(adapter_ctx.state.events.length === 0, "no callbacks after adapter destroy outside callback");
		assert(call(adapter_ctx, "evm_events_test_close") === 0,
			"close session after adapter destroy safe");

}

function run_nested_and_alloc_failures(wasm_bytes, measure) {
		// 10. Reentrant event dropped and reported iteratively without recursion.
		const nested_provider = create_dummy_provider();
		const nested_ctx = instantiate(wasm_bytes, nested_provider);
		assert(call(nested_ctx, "evm_events_test_init_provider") === 0, "nested emit provider init");
		assert(call(nested_ctx, "evm_events_test_open", 1, 0, 3) === 0, "nested emit open");
		nested_provider.emit("connect", { chainId: "0x1" });
		assert(nested_ctx.state.events.length === 2, "outer event plus one failure report");
		assert(nested_ctx.state.events[0].failure === null &&
			nested_ctx.state.events[0].kind === 0, "outer normal event delivered first");
		assert(nested_ctx.state.events[1].failure === FAILURE_REENTRANT &&
			nested_ctx.state.events[1].kind === 0, "nested emit reported as Reentrant_Dropped");
		assert(nested_ctx.state.notes.join(",") === "3", "nested emit callback completed");
		assert_no_recursion(nested_ctx);
		assert(call(nested_ctx, "evm_events_test_close") === 0, "close nested emit session");

		// 11. Failure callback re-emitting is queued and reported iteratively.
		const failure_nested_provider = create_dummy_provider();
		const failure_nested_ctx = instantiate(wasm_bytes, failure_nested_provider);
		assert(call(failure_nested_ctx, "evm_events_test_init_provider") === 0,
			"failure nested provider init");
		assert(call(failure_nested_ctx, "evm_events_test_open", 1, 0, 4) === 0,
			"failure nested open");
		failure_nested_provider.emit("connect", { chainId: "bad" });
		assert(failure_nested_ctx.state.events.length === 2,
			"invalid failure plus queued reentrant failure");
		assert(failure_nested_ctx.state.events[0].failure === FAILURE_INVALID &&
			failure_nested_ctx.state.events[1].failure === FAILURE_REENTRANT,
			"failure callback re-emit reported sequentially");
		assert(failure_nested_ctx.state.notes.join(",") === "4", "failure callback completed");
		assert_no_recursion(failure_nested_ctx);
		assert(call(failure_nested_ctx, "evm_events_test_close") === 0, "close failure nested session");

		// 12. Host transfer allocation failures reported visibly and without recursion.
		const alloc_provider = create_dummy_provider();
		const alloc_ctx = instantiate(wasm_bytes, alloc_provider);
		assert(call(alloc_ctx, "evm_events_test_init_provider") === 0, "alloc provider init");
		assert(call(alloc_ctx, "evm_events_test_open", 1, 0, 0) === 0, "alloc open");
		reset(alloc_ctx, alloc_provider);
		const real_exports = alloc_ctx.state.real_exports;
		alloc_ctx.wmi.setExports(Object.assign({}, real_exports, {
			onaz_rpc_browser_alloc: () => 0,
		}));
		alloc_provider.emit("connect", { chainId: "0x1" });
		assert(failure_events(alloc_ctx).length === 1 &&
			failure_events(alloc_ctx)[0].failure === FAILURE_ALLOCATION &&
			failure_events(alloc_ctx)[0].kind === 0, "zero allocator reported Allocation_Failed");
		alloc_ctx.wmi.setExports(Object.assign({}, real_exports, {
			onaz_rpc_browser_alloc: () => {
				throw new Error("simulated allocator throw");
			},
		}));
		alloc_provider.emit("connect", { chainId: "0x1" });
		assert(failure_events(alloc_ctx).length === 2 &&
			failure_events(alloc_ctx)[1].failure === FAILURE_ALLOCATION,
			"throwing allocator reported Allocation_Failed");
		const free_calls = [];
		const bounds_ptr = (alloc_ctx.wmi.memory.buffer.byteLength - 4) >>> 0;
		alloc_ctx.wmi.setExports(Object.assign({}, real_exports, {
			onaz_rpc_browser_alloc: () => bounds_ptr,
			onaz_rpc_browser_free: (ptr, total) => {
				free_calls.push([ptr >>> 0, total]);
			},
		}));
		alloc_provider.emit("connect", { chainId: "0x1" });
		assert(free_calls.length === 1 && free_calls[0][0] === bounds_ptr &&
			free_calls[0][1] === 32, "failed transfer bounds check freed allocated buffer");
		assert(failure_events(alloc_ctx).length === 3 &&
			failure_events(alloc_ctx)[2].failure === FAILURE_ALLOCATION,
			"out-of-bounds transfer reported Allocation_Failed");
		alloc_ctx.wmi.setExports(real_exports);
		alloc_provider.emit("connect", { chainId: "0x1" });
		assert(normal_events(alloc_ctx).length === 1, "delivery resumes after allocator restored");
		assert_no_recursion(alloc_ctx);
		assert(call(alloc_ctx, "evm_events_test_close") === 0, "close alloc session");

		assert(alloc_ctx.state.failures.length === 0, "no scratch callback failures");
}

function run_sync_and_stale_reopen(wasm_bytes, measure) {
		// 13. Synchronous emit during on registration ignored.
		const sync_provider = create_dummy_provider({
			emitDuringAttach: { name: "connect", event: { chainId: "0x1" } },
		});
		const sync_ctx = instantiate(wasm_bytes, sync_provider);
		assert(call(sync_ctx, "evm_events_test_init_provider") === 0, "sync emit provider init");
		assert(call(sync_ctx, "evm_events_test_open", 1, 0, 0) === 0, "sync emit open");
		assert(sync_ctx.state.events.length === 0, "emit during on registration ignored");
		sync_provider.emit("connect", { chainId: "0x1" });
		assert(normal_events(sync_ctx).length === 1, "post-open event delivered");
		assert(call(sync_ctx, "evm_events_test_close") === 0, "sync emit close");

		// 13. Reentrant close+open from callback leaves no stale old listener.
		const reopen_provider = create_dummy_provider();
		const reopen_ctx = instantiate(wasm_bytes, reopen_provider);
		assert(call(reopen_ctx, "evm_events_test_init_provider") === 0, "reentrant reopen provider init");
		assert(call(reopen_ctx, "evm_events_test_open", 1 | 2, 0, 5) === 0,
			"reentrant close/open callback open");
		reopen_provider.emit("connect", { chainId: "0x1" });
		assert(normal_events(reopen_ctx).length === 1 &&
			reopen_ctx.state.notes.join(",") === "5", "callback closed and reopened session");
		assert(reopen_provider.activeListenerCount() === 1, "only new session listener remains");
		reopen_provider.emit("connect", { chainId: "0x2" });
		reopen_provider.emit("disconnect", { error: { code: 4900 } });
		assert(normal_events(reopen_ctx).length === 2 &&
			normal_events(reopen_ctx)[1].chain_id === "2" &&
			failure_events(reopen_ctx).length === 0, "reopened session delivers without stale callback");
		assert_no_recursion(reopen_ctx);
		assert(call(reopen_ctx, "evm_events_test_close") === 0, "close reopened session");

		// 14. Stale listener retained by a hostile provider is inert after close/reopen,
		// including synchronous stale emit from removeListener during close.
		const stale_provider = create_dummy_provider({
			removeNoop: true,
			removeEmitsStale: true,
		});
		const stale_ctx = instantiate(wasm_bytes, stale_provider);
		assert(call(stale_ctx, "evm_events_test_init_provider") === 0, "stale provider init");
		assert(call(stale_ctx, "evm_events_test_open", 1, 0, 0) === 0, "stale session open");
		assert(call(stale_ctx, "evm_events_test_close") === 0,
			"close tolerates stale emit during removeListener");
		assert(stale_ctx.state.events.length === 0, "close-time stale emit ignored");
		assert(stale_provider.activeListenerCount() === 1, "hostile provider retained old listener");
		assert(call(stale_ctx, "evm_events_test_open", 1, 0, 0) === 0, "stale reopen");
		stale_provider.emit("connect", { chainId: "0x1" });
		assert(normal_events(stale_ctx).length === 1 &&
			failure_events(stale_ctx).length === 0, "old retained listener inert after reopen");
		assert(stale_provider.activeListenerCount() === 2, "old and new listeners both retained by provider");
		assert(call(stale_ctx, "evm_events_test_close") === 0, "close stale session");
		stale_provider.emit("connect", { chainId: "0x1" });
		assert(stale_ctx.state.events.length === 1, "no callbacks after final close");
		assert_no_recursion(stale_ctx);

}

function run_destroy_during_attach(wasm_bytes) {
	const provider = create_dummy_provider();
	const attach = provider.on;
	let destroyed = false;
	const ctx = instantiate(wasm_bytes, {
		request: provider.request,
		removeListener: provider.removeListener,
		on(name, listener) {
			attach.call(provider, name, listener);
			destroyed = call(ctx, "evm_events_test_destroy_provider") === 0;
		},
	});
	assert(call(ctx, "evm_events_test_init_provider") === 0, "attach race provider init");
	assert(call(ctx, "evm_events_test_open", 31, 0, 0) !== 0, "destroy during attach rejects open");
	assert(destroyed && provider.activeListenerCount() === 0, "partial listener removed on destroy");
	provider.emit("connect", { chainId: "0x1" });
	assert(ctx.state.events.length === 0, "no delivery after interrupted attach");
}

function run_no_global_and_modules(wasm_bytes, measure) {
		// 15. Explicit provider requirement: opt-in wrapper never reads globalThis.ethereum.
		let ethereum_gets = 0;
		Object.defineProperty(globalThis, "ethereum", {
			configurable: true,
			get() {
				ethereum_gets += 1;
				throw new Error("global provider must not be read");
			},
		});
		try {
			const no_provider_ctx = instantiate(wasm_bytes, undefined);
			assert(call(no_provider_ctx, "evm_events_test_init_provider") === 10,
				"opt-in without provider returns Not_Configured");
			assert(ethereum_gets === 0, "opt-in did not access globalThis.ethereum");
		} finally {
			delete globalThis.ethereum;
		}
		const modules = load_host_modules();
		assert(typeof modules.codec.encode_provider_event === "function" &&
			Array.isArray(modules.codec.SUBSCRIPTIONS), "codec module exports encoder");
		const codec_source = fs.readFileSync(CODEC_JS_PATH, "utf8");
		const host_source = fs.readFileSync(PROVIDER_EVENTS_HOST_JS_PATH, "utf8");
		assert(!codec_source.includes("globalThis.ethereum") &&
			!host_source.includes("globalThis.ethereum"), "event JS modules have no global provider fallback");
		assert(fs.existsSync(HOST_JS_PATH), "default host module present");

}

async function main() {
	let wasm_path = null;
	let temp_wasm = null;
	const args = process.argv.slice(2);
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] === "--wasm" && i + 1 < args.length) {
			wasm_path = path.resolve(args[i + 1]);
			i += 1;
		} else if (!args[i].startsWith("--") && !wasm_path) {
			wasm_path = path.resolve(args[i]);
		}
	}
	if (!wasm_path) {
		const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-provider-events-run-"));
		temp_wasm = {
			dir: temp_dir,
			file: path.join(temp_dir, "provider_events_test.wasm"),
		};
		wasm_path = temp_wasm.file;
		build_opt_in_wasm(wasm_path);
	}

	const odin = odin_root();
	globalThis.window = globalThis;
	require(path.join(odin, "core", "sys", "wasm", "js", "odin.js"));
	const wasm_bytes = fs.readFileSync(wasm_path);
	const memory_before = process.memoryUsage();
	const measure = { initial: 0, after: 0 };

	try {
		const first = run_valid_events(wasm_bytes, measure);
		run_invalid_events(wasm_bytes, measure, first.provider, first.ctx);
		run_caps_and_mask(wasm_bytes, measure);
		run_open_and_hostile(wasm_bytes, measure);
		run_reentrant_destroy(wasm_bytes, measure);
		run_nested_and_alloc_failures(wasm_bytes, measure);
		run_sync_and_stale_reopen(wasm_bytes, measure);
		run_no_global_and_modules(wasm_bytes, measure);
		run_destroy_during_attach(wasm_bytes);

		const memory_after = process.memoryUsage();
		assert(measure.after >= measure.initial, "opt-in wasm memory did not shrink");
		console.log(
			`provider_events_wasm_test: passed (${passed} assertions) ` +
			`wasm_size=${wasm_bytes.length} ` +
			`wasm_memory_before=${measure.initial} wasm_memory_after=${measure.after} ` +
			`wasm_growth=${measure.after - measure.initial} ` +
			`process_heap_before=${memory_before.heapUsed} process_heap_after=${memory_after.heapUsed} ` +
			`process_rss_before=${memory_before.rss} process_rss_after=${memory_after.rss}`,
		);
	} finally {
		if (temp_wasm) {
			try {
				fs.unlinkSync(temp_wasm.file);
			} catch (_err) {
				// Already gone.
			}
			try {
				fs.rmdirSync(temp_wasm.dir);
			} catch (_err) {
				// Already gone.
			}
		}
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
