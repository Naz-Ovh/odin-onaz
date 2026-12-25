package evm_indexer

import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
live_test_topic_u256 :: proc(v: u64) -> types.Hash {
	return types.u256_to_be_bytes(types.u256_from_u64(v))
}

@(test)
test_live_init_validation_and_defaults :: proc(t: ^testing.T) {
	live: Live_Indexer
	blocks: [4]Canonical_Block
	seen: [4]Log_Key
	pending: [2]Range_Window
	config := Live_Config{
		max_span               = 4,
		min_span               = 1,
		max_splits             = 2,
		reconnect_max_attempts = 2,
		reconnect_base_ms      = 50,
	}
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], test_block(10, 1, 0), config), Live_Error.None)
	testing.expect_value(t, live.state, Live_State.Streaming)
	testing.expect_value(t, live.cursor.count, 1)
	hot: [4]Canonical_Block
	short_pending: [1]Range_Window
	testing.expect_value(t, live_init(&live, hot[:0], seen[:], pending[:], test_block(1, 1, 0), config), Live_Error.Invalid_Capacity)
	testing.expect_value(t, live_init(&live, hot[:], seen[:], pending[:], test_block(1, 1, 0), config), Live_Error.None)
	bad := config
	bad.min_span = 5
	testing.expect_value(t, live_init(&live, hot[:], seen[:], pending[:], test_block(1, 1, 0), bad), Live_Error.Invalid_Span)
	testing.expect_value(t, live_init(&live, hot[:], seen[:], short_pending[:], test_block(1, 1, 0), config), Live_Error.Buffer_Too_Small)
}

@(test)
test_live_disconnect_backoff_and_max_attempts :: proc(t: ^testing.T) {
	live: Live_Indexer
	blocks: [4]Canonical_Block
	seen: [4]Log_Key
	pending: [2]Range_Window
	config := Live_Config{
		max_span               = 4,
		min_span               = 1,
		max_splits             = 2,
		reconnect_max_attempts = 3,
		reconnect_base_ms      = 100,
	}
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], test_block(10, 1, 0), config), Live_Error.None)
	delay, retry := live_on_disconnect(&live)
	testing.expect(t, retry)
	testing.expect_value(t, delay, u64(100))
	testing.expect_value(t, live.state, Live_State.Reconnecting)
	delay, retry = live_on_disconnect(&live)
	testing.expect(t, retry)
	testing.expect_value(t, delay, u64(200))
	delay, retry = live_on_disconnect(&live)
	testing.expect(t, retry)
	testing.expect_value(t, delay, u64(400))
	delay, retry = live_on_disconnect(&live)
	testing.expect(t, !retry)
	testing.expect_value(t, delay, u64(0))
	testing.expect_value(t, live.state, Live_State.Needs_Resync)
	delay, retry = live_on_disconnect(&live)
	testing.expect(t, !retry)
	testing.expect_value(t, delay, u64(0))
	live_destroy(&live)
	testing.expect_value(t, live.state, Live_State.Idle)
}

@(test)
test_live_reconnect_backfill_dedup_to_streaming :: proc(t: ^testing.T) {
	live: Live_Indexer
	blocks: [8]Canonical_Block
	seen: [8]Log_Key
	pending: [4]Range_Window
	config := Live_Config{
		max_span               = 2,
		min_span               = 1,
		max_splits             = 4,
		reconnect_max_attempts = 2,
		reconnect_base_ms      = 25,
	}
	anchor := test_block(10, 10, 9)
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], anchor, config), Live_Error.None)
	_, retry := live_on_disconnect(&live)
	testing.expect(t, retry)
	head := test_block(13, 13, 12)
	testing.expect_value(t, live_on_reconnected(&live, head), Live_Error.None)
	testing.expect_value(t, live.state, Live_State.Backfilling)
	w, ok := live_next_window(&live)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{10, 11})
	event := live_on_header(&live, test_header(test_block(11, 11, 10)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Appended)
	log10 := test_log(anchor.hash, 0)
	testing.expect_value(t, live_on_log(&live, log10).kind, Log_Event_Kind.Accepted)
	testing.expect_value(t, live_complete_window(&live), Planner_Error.None)
	w, ok = live_next_window(&live)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{12, 13})
	event = live_on_header(&live, test_header(test_block(12, 12, 11)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Appended)
	event = live_on_header(&live, test_header(test_block(13, 13, 12)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Appended)
	log13 := test_log(test_hash(13), 0)
	testing.expect_value(t, live_on_log(&live, log13).kind, Log_Event_Kind.Accepted)
	testing.expect_value(t, live_on_log(&live, log13).kind, Log_Event_Kind.Duplicate)
	testing.expect_value(t, live_complete_window(&live), Planner_Error.None)
	testing.expect_value(t, live.state, Live_State.Streaming)
	testing.expect_value(t, live_on_header(&live, test_header(test_block(13, 13, 12))).kind, Block_Event_Kind.Duplicate)
	testing.expect_value(t, live.state, Live_State.Streaming)
}

@(test)
test_live_gap_reorg_and_deep_reorg :: proc(t: ^testing.T) {
	live: Live_Indexer
	blocks: [8]Canonical_Block
	seen: [8]Log_Key
	pending: [2]Range_Window
	config := Live_Config{
		max_span               = 4,
		min_span               = 1,
		max_splits             = 2,
		reconnect_max_attempts = 1,
		reconnect_base_ms      = 10,
	}
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], test_block(20, 20, 19), config), Live_Error.None)
	event := live_on_header(&live, test_header(test_block(24, 24, 23)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Gap)
	testing.expect_value(t, live.state, Live_State.Backfilling)
	w, ok := live_next_window(&live)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{20, 23})

	live2: Live_Indexer
	testing.expect_value(t, live_init(&live2, blocks[:], seen[:], pending[:], test_block(30, 30, 29), config), Live_Error.None)
	for b in ([3]Canonical_Block{
		test_block(31, 61, 30),
		test_block(32, 62, 61),
		test_block(33, 63, 62),
	}) {
		testing.expect_value(t, live_on_header(&live2, test_header(b)).kind, Block_Event_Kind.Appended)
	}
	fork := test_block(32, 90, 61)
	event = live_on_header(&live2, test_header(fork))
	testing.expect_value(t, event.kind, Block_Event_Kind.Reorg)
	testing.expect_value(t, event.rolled_back, 2)
	height, hok := live_rollback_height(event)
	testing.expect(t, hok)
	testing.expect_value(t, height, u64(31))
	testing.expect_value(t, live2.state, Live_State.Streaming)
	deep := test_block(33, 91, 99)
	event = live_on_header(&live2, test_header(deep))
	testing.expect_value(t, event.kind, Block_Event_Kind.Reorg_Too_Deep)
	testing.expect_value(t, live2.state, Live_State.Needs_Resync)
}

@(test)
test_live_split_limit_enters_needs_resync :: proc(t: ^testing.T) {
	live: Live_Indexer
	blocks: [4]Canonical_Block
	seen: [4]Log_Key
	pending: [2]Range_Window
	config := Live_Config{
		max_span               = 8,
		min_span               = 1,
		max_splits             = 1,
		reconnect_max_attempts = 1,
		reconnect_base_ms      = 1,
	}
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], test_block(100, 1, 0), config), Live_Error.None)
	_, retry := live_on_disconnect(&live)
	testing.expect(t, retry)
	testing.expect_value(t, live_on_reconnected(&live, test_block(107, 8, 7)), Live_Error.None)
	w, ok := live_next_window(&live)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{100, 107})
	testing.expect_value(t, live_split_window(&live), Planner_Error.None)
	active, aok := live_active_window(&live)
	testing.expect(t, aok)
	testing.expect_value(t, active, Range_Window{100, 103})
	testing.expect_value(t, live_split_window(&live), Planner_Error.Split_Limit_Reached)
	testing.expect_value(t, live.state, Live_State.Needs_Resync)
}

@(test)
test_live_decode_only_accepted_logs :: proc(t: ^testing.T) {
	live: Live_Indexer
	blocks: [4]Canonical_Block
	seen: [4]Log_Key
	pending: [2]Range_Window
	config := Live_Config{
		max_span               = 4,
		min_span               = 1,
		max_splits             = 2,
		reconnect_max_attempts = 1,
		reconnect_base_ms      = 1,
	}
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], test_block(50, 50, 49), config), Live_Error.None)
	block := test_block(51, 51, 50)
	testing.expect_value(t, live_on_header(&live, test_header(block)).kind, Block_Event_Kind.Appended)

	id_type, err0 := abi.parse_type("uint256")
	testing.expect_value(t, err0, abi.Error.None)
	defer abi.type_destroy(&id_type)
	val_type, err1 := abi.parse_type("uint256")
	testing.expect_value(t, err1, abi.Error.None)
	defer abi.type_destroy(&val_type)
	params := [2]abi.Abi_Param{
		{name = "id", type = id_type, indexed = true},
		{name = "value", type = val_type, indexed = false},
	}
	ev := abi.Abi_Event{name = "Ping", inputs = params[:]}
	topic0, terr := abi.event_topic_from_abi(ev)
	testing.expect_value(t, terr, abi.Error.None)
	data_types := [1]abi.Abi_Type{val_type}
	data_values := [1]abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(99)}}
	data, derr := abi.encode_params(data_types[:], data_values[:])
	testing.expect_value(t, derr, abi.Error.None)
	defer delete(data)
	topics := [2]types.Hash{topic0, live_test_topic_u256(7)}
	log := test_log(block.hash, 0)
	log.topics = topics[:]
	log.data = data
	accepted := live_on_log(&live, log)
	testing.expect_value(t, accepted.kind, Log_Event_Kind.Accepted)
	result := live_decode_event_log(accepted, ev, log)
	testing.expect_value(t, result.status, Live_Decode_Status.Ok)
	testing.expect_value(t, result.abi_error, abi.Error.None)
	testing.expect_value(t, len(result.values), 2)
	if len(result.values) == 2 {
		u0, ok0 := result.values[0].(abi.Val_Uint)
		u1, ok1 := result.values[1].(abi.Val_Uint)
		testing.expect(t, ok0 && u0.value == types.u256_from_u64(7))
		testing.expect(t, ok1 && u1.value == types.u256_from_u64(99))
	}
	abi.values_destroy(result.values)

	duplicate := live_on_log(&live, log)
	testing.expect_value(t, duplicate.kind, Log_Event_Kind.Duplicate)
	rejected := live_decode_event_log(duplicate, ev, log)
	testing.expect_value(t, rejected.status, Live_Decode_Status.Not_Accepted)
	testing.expect_value(t, len(rejected.values), 0)

	removed_log := test_log(block.hash, 0, true)
	removed_log.topics = topics[:]
	removed_log.data = data
	removed := live_on_log(&live, removed_log)
	testing.expect_value(t, removed.kind, Log_Event_Kind.Removed)
	rejected = live_decode_event_log(removed, ev, removed_log)
	testing.expect_value(t, rejected.status, Live_Decode_Status.Not_Accepted)

	bad_log := test_log(block.hash, 1)
	bad_log.topics = topics[:]
	bad_log.data = data
	bad_topics := [2]types.Hash{topic0, live_test_topic_u256(7)}
	bad_topics[0] = {}
	bad_log.topics = bad_topics[:]
	bad_accepted := live_on_log(&live, bad_log)
	testing.expect_value(t, bad_accepted.kind, Log_Event_Kind.Accepted)
	bad_result := live_decode_event_log(bad_accepted, ev, bad_log)
	testing.expect_value(t, bad_result.status, Live_Decode_Status.Abi_Error)
	testing.expect_value(t, bad_result.abi_error, abi.Error.Selector_Mismatch)
	testing.expect_value(t, len(bad_result.values), 0)
}

@(test)
test_live_needs_resync_does_not_mutate_or_deliver :: proc(t: ^testing.T) {
	live: Live_Indexer
	blocks: [4]Canonical_Block
	seen: [4]Log_Key
	pending: [2]Range_Window
	config := Live_Config{
		max_span               = 4,
		min_span               = 1,
		max_splits             = 2,
		reconnect_max_attempts = 1,
		reconnect_base_ms      = 1,
	}
	anchor := test_block(10, 1, 0)
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], anchor, config), Live_Error.None)
	// A block at tip+1 with an unknown parent forces Needs_Resync.
	deep := live_on_header(&live, test_header(test_block(11, 50, 49)))
	testing.expect_value(t, deep.kind, Block_Event_Kind.Reorg_Too_Deep)
	testing.expect_value(t, live.state, Live_State.Needs_Resync)
	count_before := live.cursor.count
	tip_before := cursor_ring_at(&live.cursor, live.cursor.count - 1)^
	seen_before := live.cursor.seen_count

	log := test_log(anchor.hash, 0)
	event := live_on_log(&live, log)
	testing.expect_value(t, event.kind, Log_Event_Kind.Needs_Resync)
	testing.expect_value(t, event.block_hash, anchor.hash)
	testing.expect_value(t, event.log_index, u64(0))
	testing.expect_value(t, live.cursor.seen_count, seen_before)
	testing.expect_value(t, live.state, Live_State.Needs_Resync)

	next := live_on_header(&live, test_header(test_block(11, 11, 1)))
	testing.expect_value(t, next.kind, Block_Event_Kind.Needs_Resync)
	testing.expect_value(t, live.cursor.count, count_before)
	testing.expect_value(t, cursor_ring_at(&live.cursor, live.cursor.count - 1).hash, tip_before.hash)

	// Resync by re-initializing: the held log is accepted once, not lost or doubled.
	testing.expect_value(t, live_init(&live, blocks[:], seen[:], pending[:], anchor, config), Live_Error.None)
	testing.expect_value(t, live.state, Live_State.Streaming)
	accepted := live_on_log(&live, log)
	testing.expect_value(t, accepted.kind, Log_Event_Kind.Accepted)
	testing.expect_value(t, live_on_log(&live, log).kind, Log_Event_Kind.Duplicate)
}
