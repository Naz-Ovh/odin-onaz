// js_wasm32 runtime suite for opt-in browser WebSocket subscriptions
// (EVM_WS_SUBSCRIPTIONS=true) against a loopback WebSocket fixture.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const F = require("./fixtures.cjs");
const {
	start_fixture_server,
	TEST_SUB_ID,
	NEW_HEADS_RESULT,
	LOGS_RESULT,
} = require("./fixture_server.cjs");

const ERR_RESPONSE_TOO_LARGE = 13;
const ERR_WS_FAILED = 14;
const ERR_WRONG_TYPE = 22;

let passed = 0;
function assert(condition, message) {
	if (!condition) {
		throw new Error("assertion failed: " + message);
	}
	passed += 1;
}

function assert_event(event, expected, label) {
	assert(event.id === expected.id, `${label}: event id`);
	assert(event.err_present === expected.err_present, `${label}: err presence`);
	if (expected.err_present) {
		assert(event.err_code === expected.err_code, `${label}: error code`);
		assert(event.result === "", `${label}: failed event has empty result`);
	} else {
		assert(event.err_code === 0, `${label}: success has no error code`);
		assert(event.result === expected.result, `${label}: event result`);
	}
}

function assert_note(note, expected, label) {
	assert(note.seq === expected.seq, `${label}: notification sequence`);
	assert(note.err_present === expected.err_present, `${label}: err presence`);
	if (expected.err_present) {
		assert(note.err_code === expected.err_code, `${label}: error code`);
		assert(note.subscription_id === "", `${label}: failed notification id empty`);
		assert(note.result === "", `${label}: failed notification result empty`);
	} else {
		assert(note.err_code === 0, `${label}: success has no error code`);
		assert(note.subscription_id === expected.subscription_id, `${label}: subscription id`);
		assert(note.result === expected.result, `${label}: result raw`);
	}
}

async function run_suite(wasm_bytes, fixture) {
	F.install_runtime();
	const ctx = F.instantiate(wasm_bytes, fixture.wsUrl);
	const stats = fixture.stats;
	const json_string = (value) => JSON.stringify(value);
	let events = 0;
	let notes = 0;

	async function wait_events(count, label) {
		await ctx.signal.wait_for(
			() => ctx.reports.events.length >= count,
			3000,
			`${label} event #${count}`,
		);
	}

	async function wait_notes(count, label) {
		await ctx.signal.wait_for(
			() => ctx.reports.notifications.length >= count,
			3000,
			`${label} notification #${count}`,
		);
	}

	function begin(kind) {
		const id = Number(ctx.call("ws_sub_test_begin", kind));
		assert(id > 0, `begin kind ${kind} returns request id`);
		return id;
	}

	assert(Number(ctx.call("ws_sub_test_init", 1024)) === 0, "init subscription-capable adapter");
	assert(Number(ctx.call("ws_sub_test_pending")) === 0, "init starts idle");

	// 1. newHeads subscribe response and notification.
	let id = begin(0);
	events += 1;
	await wait_events(events, "subscribe newHeads response");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: json_string(TEST_SUB_ID),
	}, "subscribe newHeads response");
	notes += 1;
	await wait_notes(notes, "newHeads notification");
	assert_note(ctx.reports.notifications[notes - 1], {
		seq: notes - 1,
		err_present: false,
		err_code: 0,
		subscription_id: TEST_SUB_ID,
		result: NEW_HEADS_RESULT,
	}, "newHeads notification");

	// 2. logs subscribe response and notification.
	id = begin(1);
	events += 1;
	await wait_events(events, "subscribe logs response");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: json_string(TEST_SUB_ID),
	}, "subscribe logs response");
	notes += 1;
	await wait_notes(notes, "logs notification");
	assert_note(ctx.reports.notifications[notes - 1], {
		seq: notes - 1,
		err_present: false,
		err_code: 0,
		subscription_id: TEST_SUB_ID,
		result: LOGS_RESULT,
	}, "logs notification");

	// 3. Unsubscribe sends the exact subscription id and stops fixture delivery.
	id = begin(2);
	events += 1;
	await wait_events(events, "unsubscribe response");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: "true",
	}, "unsubscribe response");
	assert(stats.unsubscribeParams.length === 1 &&
		stats.unsubscribeParams[0] === TEST_SUB_ID, "unsubscribe params exact");
	id = begin(10);
	events += 1;
	await wait_events(events, "notify after unsubscribe");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: json_string("0x1"),
	}, "notify after unsubscribe response");
	assert(ctx.reports.notifications.length === notes, "unsubscribed fixture sent no notification");

	// 4. Malformed subscription payload reports via callback without closing channel.
	id = begin(8);
	events += 1;
	notes += 1;
	await wait_notes(notes, "bad subscription payload");
	await wait_events(events, "bad subscription response");
	assert_note(ctx.reports.notifications[notes - 1], {
		seq: notes - 1,
		err_present: true,
		err_code: ERR_WRONG_TYPE,
	}, "bad subscription payload");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: json_string("0x1"),
	}, "bad subscription response");
	assert(stats.connections === 1, "bad subscription payload kept channel open");

	// 5. Oversized notification reports Response_Too_Large without closing channel.
	id = begin(9);
	events += 1;
	notes += 1;
	await wait_notes(notes, "oversize notification");
	await wait_events(events, "oversize notification response");
	assert_note(ctx.reports.notifications[notes - 1], {
		seq: notes - 1,
		err_present: true,
		err_code: ERR_RESPONSE_TOO_LARGE,
	}, "oversize notification");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: json_string("0x1"),
	}, "oversize notification response");
	assert(stats.connections === 1, "oversize notification kept channel open");

	// 6. Server close fails pending request, next request reconnects and keeps callback.
	id = begin(4);
	events += 1;
	await wait_events(events, "server close");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: true,
		err_code: ERR_WS_FAILED,
	}, "server close fails pending");

	id = begin(3);
	events += 1;
	await wait_events(events, "reconnect chainId");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: json_string("0x7a69"),
	}, "reconnect chainId");
	assert(stats.connections === 2, "reconnect opened a new socket");

	id = begin(0);
	events += 1;
	notes += 1;
	await wait_events(events, "resubscribe newHeads response");
	await wait_notes(notes, "resubscribe newHeads notification");
	assert_event(ctx.reports.events[events - 1], {
		id,
		err_present: false,
		err_code: 0,
		result: json_string(TEST_SUB_ID),
	}, "resubscribe newHeads response");
	assert_note(ctx.reports.notifications[notes - 1], {
		seq: notes - 1,
		err_present: false,
		err_code: 0,
		subscription_id: TEST_SUB_ID,
		result: NEW_HEADS_RESULT,
	}, "resubscribe newHeads notification");
	assert(stats.connections === 2, "resubscribe reused reconnected socket");

	// 7. Malformed raw frames close/unregister the channel, fail pending request,
	// then the next request reconnects cleanly.
	let connections = 2;
	const malformed = [
		[5, "invalid JSON frame"],
		[6, "id-less non-string method frame"],
		[7, "id-less object missing method"],
		[11, "response with both result and error"],
	];
	for (const [kind, label] of malformed) {
		id = begin(kind);
		events += 1;
		await wait_events(events, label);
		assert_event(ctx.reports.events[events - 1], {
			id,
			err_present: true,
			err_code: ERR_WS_FAILED,
		}, label);
		assert(stats.connections === connections, `${label}: no reconnect before next request`);

		id = begin(3);
		events += 1;
		connections += 1;
		await wait_events(events, `${label} reconnect`);
		assert_event(ctx.reports.events[events - 1], {
			id,
			err_present: false,
			err_code: 0,
			result: json_string("0x7a69"),
		}, `${label} reconnect chainId`);
		assert(stats.connections === connections, `${label}: reconnect opened a new socket`);
	}

	// 8. Pure decode helpers match native subscription vectors.
	assert(Number(ctx.call("ws_sub_test_decode_new_heads")) === 0, "decode newHeads helper");
	assert(Number(ctx.call("ws_sub_test_decode_log")) === 0, "decode logs helper");
	assert(Number(ctx.call("ws_sub_test_pending")) === 0, "all requests settled");
	assert(ctx.reports.failures.length === 0,
		`no exported test failures: ${ctx.reports.failures.join("; ")}`);
	assert(ctx.reports.events.length === 17, "seventeen adapter events");
	assert(ctx.reports.notifications.length === 5, "five notifications");
	assert(stats.messages === 17, "fixture saw seventeen requests");
	assert(stats.connections === 6, "fixture saw six connections");
	assert(stats.serverCloses === 1, "fixture server close once");
	assert(stats.subscribeParams.length === 3 &&
		stats.subscribeParams[0] === "newHeads" &&
		stats.subscribeParams[1] === "logs" &&
		stats.subscribeParams[2] === "newHeads", "subscribe params sequence");
	assert(stats.unsubscribeParams.length === 1 &&
		stats.unsubscribeParams[0] === TEST_SUB_ID, "unsubscribe params recorded");
	assert(Number(ctx.call("ws_sub_test_destroy")) === 0, "destroy adapter");
	assert(Number(ctx.call("ws_sub_test_pending")) === 0, "destroy leaves no pending");
	console.log(`ws_subscription_test: passed ${passed} assertions`);
}

async function main() {
	let wasm_path = null;
	const args = process.argv.slice(2);
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] === "--wasm" && i + 1 < args.length) {
			wasm_path = path.resolve(args[i + 1]);
			i += 1;
		} else if (!args[i].startsWith("--") && !wasm_path) {
			wasm_path = path.resolve(args[i]);
		}
	}
	let temp_dir = null;
	if (!wasm_path) {
		temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-ws-subscription-run-"));
		wasm_path = path.join(temp_dir, "ws_subscription_test.wasm");
		F.build_opt_in_wasm(wasm_path);
	}
	const fixture = await start_fixture_server();
	try {
		await run_suite(fs.readFileSync(wasm_path), fixture);
	} finally {
		await fixture.close();
		if (temp_dir) {
			try {
				fs.unlinkSync(wasm_path);
			} catch (_err) {
				// Already gone.
			}
			try {
				fs.rmdirSync(temp_dir);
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
