package evm_indexer

import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
test_hash :: proc(tag: u8) -> types.Hash {
	h: types.Hash
	h[0] = tag
	h[31] = tag ~ 0x5a
	return h
}

@(private)
test_block :: proc(number: u64, tag: u8, parent_tag: u8) -> Canonical_Block {
	return Canonical_Block{
		number      = number,
		hash        = test_hash(tag),
		parent_hash = test_hash(parent_tag),
	}
}

@(private)
test_header :: proc(block: Canonical_Block) -> rpc.Block_Header {
	return rpc.Block_Header{
		number      = block.number,
		hash        = block.hash,
		parent_hash = block.parent_hash,
	}
}

@(private)
test_log :: proc(block_hash: types.Hash, index: u64, removed := false) -> rpc.Log {
	return rpc.Log{
		block_hash = block_hash,
		log_index  = index,
		removed    = removed,
	}
}

@(test)
test_cursor_init_and_append_continuity :: proc(t: ^testing.T) {
	blocks: [4]Canonical_Block
	seen: [4]Log_Key
	c: Canonical_Cursor
	anchor := test_block(10, 1, 99)
	testing.expect_value(t, cursor_init_at(&c, blocks[:], seen[:], anchor), Cursor_Error.None)
	event := cursor_observe_header(&c, test_header(test_block(11, 2, 1)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Appended)
	testing.expect_value(t, event.block.number, u64(11))
	event = cursor_observe_header(&c, test_header(test_block(12, 3, 2)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Appended)
	testing.expect_value(t, c.count, 3)
	event = cursor_observe_header(&c, test_header(test_block(12, 3, 2)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Duplicate)
	event = cursor_observe_header(&c, test_header(test_block(14, 5, 3)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Gap)
	testing.expect_value(t, c.count, 3)
	event = cursor_observe_header(&c, rpc.Block_Header{parent_hash = test_hash(3)})
	testing.expect_value(t, event.kind, Block_Event_Kind.Invalid_Header)
	cursor_destroy(&c)
	testing.expect(t, c.count == 0)
}

@(test)
test_cursor_reorg_one_block_and_multiple :: proc(t: ^testing.T) {
	blocks: [8]Canonical_Block
	seen: [4]Log_Key
	c: Canonical_Cursor
	_ = cursor_init_at(&c, blocks[:], seen[:], test_block(100, 1, 90))
	for i in u64(1) ..= 4 {
		b := test_block(100 + i, u8(1 + i), u8(i))
		event := cursor_observe_header(&c, test_header(b))
		testing.expect_value(t, event.kind, Block_Event_Kind.Appended)
	}
	// Competing block at 104 whose parent is canonical 103.
	fork := test_block(104, 20, 4)
	event := cursor_observe_header(&c, test_header(fork))
	testing.expect_value(t, event.kind, Block_Event_Kind.Reorg)
	testing.expect_value(t, event.common_ancestor, test_block(103, 4, 3))
	testing.expect_value(t, event.rolled_back, 1)
	testing.expect_value(t, c.count, 5)
	// Competing block at 102 replaces 102, 103 and the new 104.
	deeper := test_block(102, 30, 2)
	event = cursor_observe_header(&c, test_header(deeper))
	testing.expect_value(t, event.kind, Block_Event_Kind.Reorg)
	testing.expect_value(t, event.common_ancestor, test_block(101, 2, 1))
	testing.expect_value(t, event.rolled_back, 3)
	testing.expect_value(t, c.count, 3)
	tip := cursor_ring_at(&c, c.count - 1)
	testing.expect_value(t, tip.number, u64(102))
	testing.expect_value(t, tip.hash, test_hash(30))
}

@(test)
test_cursor_reorg_too_deep_is_non_mutating :: proc(t: ^testing.T) {
	blocks: [3]Canonical_Block
	seen: [4]Log_Key
	c: Canonical_Cursor
	_ = cursor_init_at(&c, blocks[:], seen[:], test_block(10, 1, 0))
	for i in u64(1) ..= 5 {
		b := test_block(10 + i, u8(1 + i), u8(i))
		_ = cursor_observe_header(&c, test_header(b))
	}
	// Retained window is now 13, 14, 15.
	oldest := cursor_ring_at(&c, 0)
	testing.expect_value(t, oldest.number, u64(13))
	count_before := c.count
	event := cursor_observe_header(&c, test_header(test_block(13, 40, 39)))
	testing.expect_value(t, event.kind, Block_Event_Kind.Reorg_Too_Deep)
	testing.expect_value(t, c.count, count_before)
	testing.expect_value(t, cursor_ring_at(&c, 0).hash, test_hash(4))
}

@(test)
test_cursor_log_dedup_removed_and_rollback :: proc(t: ^testing.T) {
	blocks: [4]Canonical_Block
	seen: [3]Log_Key
	c: Canonical_Cursor
	_ = cursor_init_at(&c, blocks[:], seen[:], test_block(50, 1, 0))
	b51 := test_block(51, 2, 1)
	_ = cursor_observe_header(&c, test_header(b51))
	accepted := cursor_observe_log(&c, test_log(b51.hash, 0))
	testing.expect_value(t, accepted.kind, Log_Event_Kind.Accepted)
	dup := cursor_observe_log(&c, test_log(b51.hash, 0))
	testing.expect_value(t, dup.kind, Log_Event_Kind.Duplicate)
	second := cursor_observe_log(&c, test_log(b51.hash, 1))
	testing.expect_value(t, second.kind, Log_Event_Kind.Accepted)
	removed := cursor_observe_log(&c, test_log(b51.hash, 2, true))
	testing.expect_value(t, removed.kind, Log_Event_Kind.Removed)
	testing.expect_value(t, c.seen_count, 2)
	unknown := cursor_observe_log(&c, test_log(test_hash(77), 0))
	testing.expect_value(t, unknown.kind, Log_Event_Kind.Unknown_Block)
	missing := cursor_observe_log(&c, rpc.Log{})
	testing.expect_value(t, missing.kind, Log_Event_Kind.Missing_Field)
	// Fill the third dedup slot, then roll back b51: keys for 51 are pruned.
	third := cursor_observe_log(&c, test_log(b51.hash, 2))
	testing.expect_value(t, third.kind, Log_Event_Kind.Accepted)
	reorg := test_block(51, 20, 1)
	event := cursor_observe_header(&c, test_header(reorg))
	testing.expect_value(t, event.kind, Block_Event_Kind.Reorg)
	testing.expect_value(t, c.seen_count, 0)
	readded := cursor_observe_log(&c, test_log(reorg.hash, 0))
	testing.expect_value(t, readded.kind, Log_Event_Kind.Accepted)
}

@(test)
test_cursor_dedup_capacity_and_init_errors :: proc(t: ^testing.T) {
	blocks: [2]Canonical_Block
	seen: [1]Log_Key
	c: Canonical_Cursor
	testing.expect_value(t, cursor_init_at(&c, blocks[:0], seen[:], test_block(1, 1, 0)), Cursor_Error.Invalid_Capacity)
	testing.expect_value(t, cursor_init_at(&c, blocks[:], seen[:0], test_block(1, 1, 0)), Cursor_Error.Invalid_Capacity)
	testing.expect_value(t, cursor_init(&c, blocks[:], seen[:], rpc.Block_Header{}), Cursor_Error.Invalid_Anchor)
	_ = cursor_init_at(&c, blocks[:], seen[:], test_block(1, 1, 0))
	first := cursor_observe_log(&c, test_log(test_hash(1), 0))
	testing.expect_value(t, first.kind, Log_Event_Kind.Accepted)
	full := cursor_observe_log(&c, test_log(test_hash(1), 1))
	testing.expect_value(t, full.kind, Log_Event_Kind.Dedup_Full)
	// Rolling the old block out via a newer block prunes its keys.
	b2 := test_block(2, 2, 1)
	_ = cursor_observe_header(&c, test_header(b2))
	testing.expect_value(t, c.seen_count, 1)
	b3 := test_block(3, 3, 2)
	_ = cursor_observe_header(&c, test_header(b3))
	testing.expect_value(t, c.seen_count, 0)
	replaced := cursor_observe_log(&c, test_log(b3.hash, 0))
	testing.expect_value(t, replaced.kind, Log_Event_Kind.Accepted)
}
