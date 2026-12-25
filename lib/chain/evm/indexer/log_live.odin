package evm_indexer

import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"

// Live_State is the caller-driven phase of a live subscription indexer.
Live_State :: enum {
	Idle,
	Backfilling,
	Streaming,
	Reconnecting,
	Needs_Resync,
}

// Live_Error reports initialization and transition failures.
Live_Error :: enum {
	None,
	Invalid_Capacity,
	Invalid_Config,
	Invalid_Range,
	Invalid_Span,
	Buffer_Too_Small,
	Bad_State,
	Not_Initialized,
}

// Live_Decode_Status reports whether an event log was decoded.
Live_Decode_Status :: enum {
	Ok,
	Not_Accepted,
	Abi_Error,
}

// Live_Decode_Result holds decoded values or the reason decoding stopped.
Live_Decode_Result :: struct {
	values:    []abi.Abi_Value,
	status:    Live_Decode_Status,
	abi_error: abi.Error,
}

// Live_Config bounds planner splits and reconnect backoff.
Live_Config :: struct {
	max_span:               u64,
	min_span:               u64,
	max_splits:             u32,
	reconnect_max_attempts: u32,
	reconnect_base_ms:      u64,
}

// Live_Indexer is a sans-I/O live stream state machine. All storage is
// borrowed from the caller: the cursor block ring, dedup keys and planner
// pending windows never allocate.
Live_Indexer :: struct {
	state:                  Live_State,
	cursor:                 Canonical_Cursor,
	planner:                Log_Range_Planner,
	pending:                []Range_Window,
	max_span:               u64,
	min_span:               u64,
	max_splits:             u32,
	reconnect_attempts:     u32,
	reconnect_max_attempts: u32,
	reconnect_base_ms:      u64,
}

// live_tip returns the newest canonical block retained by the cursor.
@(private)
live_tip :: proc(live: ^Live_Indexer) -> (block: Canonical_Block, ok: bool) {
	if live == nil || live.cursor.count == 0 || len(live.cursor.blocks) == 0 {
		return {}, false
	}
	tip := cursor_ring_at(&live.cursor, live.cursor.count - 1)
	return tip^, true
}

// live_backoff_delay computes base * 2^shift, saturating at max(u64).
@(private)
live_backoff_delay :: proc(base_ms: u64, shift: u32) -> u64 {
	if base_ms == 0 {
		return 0
	}
	if shift >= 64 {
		return max(u64)
	}
	factor := u64(1) << shift
	if base_ms > max(u64) / factor {
		return max(u64)
	}
	return base_ms * factor
}

// live_planner_exhausted reports whether all backfill windows are retired.
@(private)
live_planner_exhausted :: proc(planner: ^Log_Range_Planner) -> bool {
	if planner == nil || !planner.initialized {
		return true
	}
	return !planner.has_active && planner.pending_count == 0 && !planner.has_cursor
}

// live_error_from_planner maps a planner validation error to Live_Error.
@(private)
live_error_from_planner :: proc(err: Planner_Error) -> Live_Error {
	#partial switch err {
	case .Invalid_Range:
		return .Invalid_Range
	case .Invalid_Span:
		return .Invalid_Span
	case .Buffer_Too_Small:
		return .Buffer_Too_Small
	case:
		return .Bad_State
	}
}

// live_arm_backfill initializes a bounded backfill range on the planner.
@(private)
live_arm_backfill :: proc(live: ^Live_Indexer, from_block, to_block: u64) -> Live_Error {
	if live == nil {
		return .Not_Initialized
	}
	config := Planner_Config{
		from_block = from_block,
		to_block   = to_block,
		max_span   = live.max_span,
		min_span   = live.min_span,
		max_splits = live.max_splits,
	}
	err := planner_init(&live.planner, config, live.pending)
	if err != .None {
		live.state = .Needs_Resync
		return live_error_from_planner(err)
	}
	live.state = .Backfilling
	return .None
}

// live_init validates config, seeds the cursor with anchor and enters
// Streaming. Backing slices must outlive the indexer.
@(require_results)
live_init :: proc(
	live: ^Live_Indexer,
	blocks: []Canonical_Block,
	seen: []Log_Key,
	pending: []Range_Window,
	anchor: Canonical_Block,
	config: Live_Config,
) -> Live_Error {
	if live == nil {
		return .Invalid_Capacity
	}
	live^ = {}
	if len(blocks) == 0 || len(seen) == 0 {
		return .Invalid_Capacity
	}
	if config.max_span == 0 || config.min_span == 0 || config.min_span > config.max_span {
		return .Invalid_Span
	}
	if u64(config.max_splits) > u64(max(int)) || len(pending) < int(config.max_splits) {
		return .Buffer_Too_Small
	}
	cerr := cursor_init_at(&live.cursor, blocks, seen, anchor)
	if cerr != .None {
		return .Invalid_Capacity
	}
	live.pending = pending
	live.max_span = config.max_span
	live.min_span = config.min_span
	live.max_splits = config.max_splits
	live.reconnect_max_attempts = config.reconnect_max_attempts
	live.reconnect_base_ms = config.reconnect_base_ms
	live.state = .Streaming
	return .None
}

// live_destroy resets the indexer and planner; caller slices stay owned.
live_destroy :: proc(live: ^Live_Indexer) {
	if live == nil {
		return
	}
	planner_destroy(&live.planner)
	cursor_destroy(&live.cursor)
	live^ = {}
}

// live_on_disconnect enters Reconnecting and returns a bounded
// exponential backoff delay, or Needs_Resync when attempts are exhausted.
@(require_results)
live_on_disconnect :: proc(live: ^Live_Indexer) -> (delay_ms: u64, retry: bool) {
	if live == nil || live.state == .Idle || live.state == .Needs_Resync {
		return 0, false
	}
	if live.cursor.count == 0 || len(live.cursor.blocks) == 0 {
		live.state = .Needs_Resync
		return 0, false
	}
	if live.reconnect_attempts >= live.reconnect_max_attempts {
		live.state = .Needs_Resync
		return 0, false
	}
	live.reconnect_attempts += 1
	shift := live.reconnect_attempts - 1
	live.state = .Reconnecting
	return live_backoff_delay(live.reconnect_base_ms, shift), true
}

// live_on_reconnected resets backoff attempts and arms backfill from the
// cursor tip through head_block when the head advanced; otherwise resumes
// Streaming directly.
@(require_results)
live_on_reconnected :: proc(live: ^Live_Indexer, head_block: Canonical_Block) -> Live_Error {
	if live == nil || live.state == .Idle {
		return .Not_Initialized
	}
	if live.state != .Reconnecting {
		return .Bad_State
	}
	live.reconnect_attempts = 0
	tip, ok := live_tip(live)
	if !ok {
		return .Not_Initialized
	}
	if head_block.number > tip.number {
		// Include the tip block so logs for it missed before the
		// disconnect are re-fetched and deduplicated by the cursor.
		return live_arm_backfill(live, tip.number, head_block.number)
	}
	live.state = .Streaming
	return .None
}

// live_next_window returns the next inclusive backfill window without
// allocating, or false when not Backfilling or exhausted.
@(require_results)
live_next_window :: proc(live: ^Live_Indexer) -> (window: Range_Window, ok: bool) {
	if live == nil || live.state != .Backfilling {
		return {}, false
	}
	return planner_next_window(&live.planner)
}

// live_active_window returns the currently active split window, if any.
@(require_results)
live_active_window :: proc(live: ^Live_Indexer) -> (window: Range_Window, ok: bool) {
	if live == nil || live.state != .Backfilling {
		return {}, false
	}
	if !live.planner.has_active {
		return {}, false
	}
	return live.planner.active, true
}

// live_complete_window retires the active window, advances the planner,
// and returns to Streaming once the backfill range is exhausted.
@(require_results)
live_complete_window :: proc(live: ^Live_Indexer) -> Planner_Error {
	if live == nil || live.state != .Backfilling {
		return .No_Active_Window
	}
	err := planner_complete_window(&live.planner)
	if err != .None {
		return err
	}
	if live_planner_exhausted(&live.planner) {
		live.state = .Streaming
	}
	return .None
}

// live_split_window halves the active window after a provider limit
// error; a split or minimum-span limit forces Needs_Resync.
@(require_results)
live_split_window :: proc(live: ^Live_Indexer) -> Planner_Error {
	if live == nil || live.state != .Backfilling {
		return .No_Active_Window
	}
	err := planner_split_window(&live.planner)
	#partial switch err {
	case .Split_Limit_Reached, .Min_Span_Reached, .Buffer_Too_Small:
		live.state = .Needs_Resync
	case:
	}
	return err
}

// live_on_header routes a header through the canonical cursor. Gap arms
// backfill, Reorg reports its rollback height via common_ancestor.number,
// Reorg_Too_Deep forces Needs_Resync, and Needs_Resync rejects without
// mutating the cursor.
@(require_results)
live_on_header :: proc(live: ^Live_Indexer, header: rpc.Block_Header) -> Block_Event {
	if live == nil {
		return Block_Event{kind = .Not_Initialized}
	}
	if live.state == .Needs_Resync {
		return Block_Event{kind = .Needs_Resync}
	}
	event := cursor_observe_header(&live.cursor, header)
	#partial switch event.kind {
	case .Gap:
		if live.state == .Streaming || live.state == .Backfilling || live.state == .Reconnecting {
			tip, ok := live_tip(live)
			if ok && event.block.number > tip.number {
				if err := live_arm_backfill(live, tip.number, event.block.number); err != .None {
					live.state = .Needs_Resync
				}
			}
		}
	case .Reorg_Too_Deep:
		live.state = .Needs_Resync
	case:
	}
	return event
}

// live_rollback_height extracts the common-ancestor height from a Reorg.
@(require_results)
live_rollback_height :: proc(event: Block_Event) -> (height: u64, ok: bool) {
	if event.kind != .Reorg {
		return 0, false
	}
	return event.common_ancestor.number, true
}

// live_on_log routes a log through canonical deduplication and removed
// handling; only Accepted logs are new canonical additions. Needs_Resync
// rejects without recording the key so a later resync can accept it once.
@(require_results)
live_on_log :: proc(live: ^Live_Indexer, log: rpc.Log) -> Log_Event {
	if live == nil {
		return Log_Event{kind = .Not_Initialized}
	}
	if live.state == .Needs_Resync {
		event := Log_Event{kind = .Needs_Resync}
		if block_hash, has_hash := log.block_hash.?; has_hash {
			event.block_hash = block_hash
		}
		if log_index, has_index := log.log_index.?; has_index {
			event.log_index = log_index
		}
		return event
	}
	return cursor_observe_log(&live.cursor, log)
}

// live_decode_event_log decodes a typed ABI event only for an Accepted
// canonical log matching the event's block hash and log index.
@(require_results)
live_decode_event_log :: proc(
	event: Log_Event,
	ev: abi.Abi_Event,
	log: rpc.Log,
	allocator := context.allocator,
) -> Live_Decode_Result {
	if event.kind != .Accepted || log.removed {
		return Live_Decode_Result{status = .Not_Accepted}
	}
	block_hash, has_hash := log.block_hash.?
	log_index, has_index := log.log_index.?
	if !has_hash || !has_index {
		return Live_Decode_Result{status = .Not_Accepted}
	}
	if block_hash != event.block_hash || log_index != event.log_index {
		return Live_Decode_Result{status = .Not_Accepted}
	}
	values, err := abi.decode_event_log(ev, log.topics, log.data, allocator)
	if err != .None {
		return Live_Decode_Result{status = .Abi_Error, abi_error = err}
	}
	return Live_Decode_Result{values = values, status = .Ok}
}
