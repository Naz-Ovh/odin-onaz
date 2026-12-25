# onaz:chain/evm/indexer

Sans-I/O EVM log and header indexing primitives. The package owns no
sockets, threads, clocks or temporary allocators. Every backing buffer is
borrowed from the caller, so steady-state live indexing is zero-heap.

## Files

- log_range.odin - Log_Range_Planner: bounded eth_getLogs range
  splitting, exponential span widening, and Range_Window filters.
- log_cursor.odin - Canonical_Cursor: bounded canonical block ring,
  strict continuity, fork rollback, bounded log deduplication by
  (block_hash, log_index), and explicit removed-log reporting.
- log_live.odin - Live_Indexer: caller-driven live stream state machine
  (Idle, Backfilling, Streaming, Reconnecting, Needs_Resync),
  reconnect backoff, gap-triggered backfill, reorg rollback reporting,
  and typed ABI log decoding gated on Accepted canonical logs.
- log_range_test.odin, log_cursor_test.odin, log_live_test.odin - unit
  tests (no network or clock access).

## Live_Indexer flow

`live_init` validates capacity, span and split bounds, seeds the cursor
with the caller's anchor block, and enters Streaming. The caller drives
all I/O in response to state transitions:

1. `live_on_disconnect` enters Reconnecting and returns bounded
   exponential backoff (`base_ms * 2^(attempt-1)`, saturating at
   `max(u64)`). When reconnect attempts are exhausted it moves to
   Needs_Resync and returns `retry = false`.
2. `live_on_reconnected(head_block)` resets attempts. If the head is
   ahead of the cursor tip, it arms Log_Range_Planner over the inclusive
   range `[tip.number .. head.number]` (including the tip so missed tip
   logs are refetched and deduplicated) and enters Backfilling;
   otherwise it resumes Streaming.
3. `live_next_window` returns the next inclusive Range_Window for
   eth_getLogs or header backfill. `live_complete_window` retires it and
   returns to Streaming when the planner is exhausted.
   `live_split_window` halves the active window on provider range limits;
   Split_Limit_Reached, Min_Span_Reached or a full split buffer moves to
   Needs_Resync. `live_active_window` exposes the active lower half after
   a split.
4. `live_on_header` routes headers through Canonical_Cursor. Appended,
   Duplicate, Reorg and Reorg_Too_Deep are returned as Block_Event.
   A Reorg carries the rollback height in `common_ancestor.number` (use
   `live_rollback_height`), a Reorg_Too_Deep forces Needs_Resync, and a
   Gap arms a backfill from the tip to the observed header.
5. `live_on_log` routes logs through Canonical_Cursor, returning
   Accepted, Duplicate, Removed, Missing_Field, Unknown_Block,
   Dedup_Full, Not_Initialized or Needs_Resync. While the indexer is in
   Needs_Resync, both `live_on_header` and `live_on_log` return the
   Needs_Resync event kind without mutating the cursor or dedup ring, so
   a resync can accept each refetched log once. Dedup keys are pruned
   only when blocks enter or leave the canonical window, not per log.

## Typed event decoding

`live_decode_event_log(event, abi_event, log, allocator)` calls
`abi.decode_event_log` only when `event.kind == Accepted`, the log is not
removed, and the log's block hash and log index match the Accepted event.
Otherwise it returns status Not_Accepted without touching the allocator.
ABI failures return status Abi_Error with the underlying abi.Error.
Successful values are allocator-owned; release them with
`abi.values_destroy(values, allocator)` using the same allocator.

## Memory and portability

Caller-owned slices passed to `live_init` (`[]Canonical_Block`,
`[]Log_Key`, `[]Range_Window`) must outlive the indexer. The planner and
cursor never allocate; only `live_decode_event_log` allocates, via its
explicit allocator argument. The package is portable native and
`js_wasm32` safe and has no OS-specific files.
