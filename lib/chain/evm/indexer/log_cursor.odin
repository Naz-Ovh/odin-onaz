package evm_indexer

import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Canonical_Block is one committed block header in the retained window.
Canonical_Block :: struct {
	number:      u64,
	hash:        types.Hash,
	parent_hash: types.Hash,
}

// Log_Key identifies one log within a block for bounded deduplication.
Log_Key :: struct {
	block_hash: types.Hash,
	log_index:  u64,
}

// Cursor_Error reports cursor initialization failures.
Cursor_Error :: enum {
	None,
	Invalid_Capacity,
	Invalid_Anchor,
}

// Block_Event_Kind explains how an observed header affected the cursor.
Block_Event_Kind :: enum {
	Invalid_Header,
	Not_Initialized,
	Gap,
	Duplicate,
	Appended,
	Reorg,
	Reorg_Too_Deep,
	Needs_Resync,
}

// Block_Event reports the canonical transition; Reorg carries the exact
// common ancestor and how many blocks were rolled back.
Block_Event :: struct {
	kind:          Block_Event_Kind,
	block:         Canonical_Block,
	common_ancestor: Canonical_Block,
	rolled_back:   int,
}

// Log_Event_Kind explains whether a log was accepted as a canonical addition.
Log_Event_Kind :: enum {
	Accepted,
	Duplicate,
	Removed,
	Missing_Field,
	Unknown_Block,
	Dedup_Full,
	Not_Initialized,
	Needs_Resync,
}

// Log_Event reports bounded log deduplication and removed-log handling.
Log_Event :: struct {
	kind:       Log_Event_Kind,
	block_hash: types.Hash,
	log_index:  u64,
}

// Canonical_Cursor tracks a bounded canonical chain window and bounded log
// deduplication keys; both backing slices are borrowed from the caller.
Canonical_Cursor :: struct {
	blocks:     []Canonical_Block,
	head:       int,
	count:      int,
	seen:       []Log_Key,
	seen_count: int,
}

// cursor_init_at seeds the cursor with anchor inside the caller-owned ring.
@(require_results)
cursor_init_at :: proc(
	cursor: ^Canonical_Cursor,
	blocks: []Canonical_Block,
	seen: []Log_Key,
	anchor: Canonical_Block,
) -> Cursor_Error {
	if cursor == nil {
		return .Invalid_Capacity
	}
	cursor^ = {}
	if len(blocks) == 0 || len(seen) == 0 {
		return .Invalid_Capacity
	}
	cursor.blocks = blocks
	cursor.seen = seen
	cursor.blocks[0] = anchor
	cursor.count = 1
	return .None
}

// cursor_init extracts the anchor header fields and initializes the cursor.
@(require_results)
cursor_init :: proc(
	cursor: ^Canonical_Cursor,
	blocks: []Canonical_Block,
	seen: []Log_Key,
	anchor: rpc.Block_Header,
) -> Cursor_Error {
	number, has_number := anchor.number.?
	hash, has_hash := anchor.hash.?
	if !has_number || !has_hash {
		return .Invalid_Anchor
	}
	block := Canonical_Block{
		number      = number,
		hash        = hash,
		parent_hash = anchor.parent_hash,
	}
	return cursor_init_at(cursor, blocks, seen, block)
}

// cursor_destroy resets the cursor; backing slices remain caller-owned.
cursor_destroy :: proc(cursor: ^Canonical_Cursor) {
	if cursor == nil {
		return
	}
	cursor^ = {}
}

// cursor_ring_at returns the block at chronological index i.
@(private)
cursor_ring_at :: proc(cursor: ^Canonical_Cursor, index: int) -> ^Canonical_Block {
	slot := (cursor.head + index) % len(cursor.blocks)
	return &cursor.blocks[slot]
}

// cursor_find_number locates a retained block by number.
@(private)
cursor_find_number :: proc(cursor: ^Canonical_Cursor, number: u64) -> (^Canonical_Block, bool) {
	for i in 0 ..< cursor.count {
		block := cursor_ring_at(cursor, i)
		if block.number == number {
			return block, true
		}
	}
	return nil, false
}

// cursor_find_hash locates a retained block by hash.
@(private)
cursor_find_hash :: proc(cursor: ^Canonical_Cursor, hash: types.Hash) -> (^Canonical_Block, bool) {
	for i in 0 ..< cursor.count {
		block := cursor_ring_at(cursor, i)
		if block.hash == hash {
			return block, true
		}
	}
	return nil, false
}

// cursor_append adds b as the new tip, evicting the oldest slot when full.
@(private)
cursor_append :: proc(cursor: ^Canonical_Cursor, block: Canonical_Block) {
	if cursor.count == len(cursor.blocks) {
		cursor.head = (cursor.head + 1) % len(cursor.blocks)
		cursor.count -= 1
	}
	tail := (cursor.head + cursor.count) % len(cursor.blocks)
	cursor.blocks[tail] = block
	cursor.count += 1
}

// cursor_rollback_above drops blocks newer than ancestor_number.
@(private)
cursor_rollback_above :: proc(cursor: ^Canonical_Cursor, ancestor_number: u64) -> int {
	removed := 0
	for cursor.count > 0 {
		tip := cursor_ring_at(cursor, cursor.count - 1)
		if tip.number <= ancestor_number {
			break
		}
		cursor.count -= 1
		removed += 1
	}
	return removed
}

// cursor_prune_seen drops dedup keys whose block left the canonical window.
@(private)
cursor_prune_seen :: proc(cursor: ^Canonical_Cursor) {
	write := 0
	for i in 0 ..< cursor.seen_count {
		key := cursor.seen[i]
		if _, ok := cursor_find_hash(cursor, key.block_hash); !ok {
			continue
		}
		cursor.seen[write] = key
		write += 1
	}
	cursor.seen_count = write
}

// cursor_seen_has reports whether key is already recorded.
@(private)
cursor_seen_has :: proc(cursor: ^Canonical_Cursor, key: Log_Key) -> bool {
	for i in 0 ..< cursor.seen_count {
		if cursor.seen[i] == key {
			return true
		}
	}
	return false
}

// cursor_apply_reorg validates the fork ancestor and applies the rollback.
@(private)
cursor_apply_reorg :: proc(cursor: ^Canonical_Cursor, block: Canonical_Block) -> Block_Event {
	event := Block_Event{block = block}
	if block.number == 0 {
		event.kind = .Reorg_Too_Deep
		return event
	}
	ancestor, found := cursor_find_hash(cursor, block.parent_hash)
	if !found || ancestor.number == max(u64) || ancestor.number + 1 != block.number {
		event.kind = .Reorg_Too_Deep
		return event
	}
	event.common_ancestor = ancestor^
	event.rolled_back = cursor_rollback_above(cursor, ancestor.number)
	cursor_append(cursor, block)
	cursor_prune_seen(cursor)
	event.kind = .Reorg
	return event
}

// cursor_apply_block enforces strict continuity, emitting Appended or Reorg.
@(require_results)
cursor_apply_block :: proc(cursor: ^Canonical_Cursor, block: Canonical_Block) -> Block_Event {
	event := Block_Event{block = block}
	if cursor == nil || cursor.count == 0 || len(cursor.blocks) == 0 {
		event.kind = .Not_Initialized
		return event
	}
	if existing, found := cursor_find_number(cursor, block.number); found {
		if existing.hash == block.hash {
			event.kind = .Duplicate
			event.common_ancestor = existing^
			return event
		}
		return cursor_apply_reorg(cursor, block)
	}
	tip := cursor_ring_at(cursor, cursor.count - 1)^
	if block.number < tip.number {
		return cursor_apply_reorg(cursor, block)
	}
	if block.number > tip.number {
		if block.number - tip.number > 1 {
			event.kind = .Gap
			return event
		}
		if block.parent_hash == tip.hash {
			event.common_ancestor = tip
			cursor_append(cursor, block)
			cursor_prune_seen(cursor)
			event.kind = .Appended
			return event
		}
		return cursor_apply_reorg(cursor, block)
	}
	return cursor_apply_reorg(cursor, block)
}

// cursor_observe_header extracts header fields and applies the block.
@(require_results)
cursor_observe_header :: proc(cursor: ^Canonical_Cursor, header: rpc.Block_Header) -> Block_Event {
	number, has_number := header.number.?
	hash, has_hash := header.hash.?
	if !has_number || !has_hash {
		return Block_Event{kind = .Invalid_Header}
	}
	block := Canonical_Block{
		number      = number,
		hash        = hash,
		parent_hash = header.parent_hash,
	}
	return cursor_apply_block(cursor, block)
}

// cursor_observe_log deduplicates canonical logs by (block_hash, log_index)
// and explicitly reports removed logs without adding them.
@(require_results)
cursor_observe_log :: proc(cursor: ^Canonical_Cursor, log: rpc.Log) -> Log_Event {
	event := Log_Event{}
	if cursor == nil || cursor.count == 0 || len(cursor.blocks) == 0 || len(cursor.seen) == 0 {
		event.kind = .Not_Initialized
		return event
	}
	block_hash, has_hash := log.block_hash.?
	log_index, has_index := log.log_index.?
	if has_hash {
		event.block_hash = block_hash
	}
	if has_index {
		event.log_index = log_index
	}
	if log.removed {
		event.kind = .Removed
		return event
	}
	if !has_hash || !has_index {
		event.kind = .Missing_Field
		return event
	}
	if _, found := cursor_find_hash(cursor, block_hash); !found {
		event.kind = .Unknown_Block
		return event
	}
	key := Log_Key{block_hash = block_hash, log_index = log_index}
	if cursor_seen_has(cursor, key) {
		event.kind = .Duplicate
		return event
	}
	// Dedup keys are pruned when a block enters or leaves the canonical
	// window, so accepting a log never scans the block ring.
	if cursor.seen_count >= len(cursor.seen) {
		event.kind = .Dedup_Full
		return event
	}
	cursor.seen[cursor.seen_count] = key
	cursor.seen_count += 1
	event.kind = .Accepted
	return event
}
