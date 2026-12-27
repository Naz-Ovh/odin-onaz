package ono

@(require) import "base:runtime"
import "core:crypto"
import "core:crypto/siphash"
import "core:mem"
import "core:sync"
import vmem "core:mem/virtual"

// SESSION_MEMORY_SHARDS lets independent readers update different records concurrently.
@(private)
SESSION_MEMORY_SHARDS :: 16

// SESSION_MEMORY_BLOCK_BYTES is the size of one fixed data block.
@(private)
SESSION_MEMORY_BLOCK_BYTES :: 64

// SESSION_MEMORY_SWEEP_PER_SHARD bounds the work of one sweep call.
@(private)
SESSION_MEMORY_SWEEP_PER_SHARD :: 4

// SESSION_MEMORY_ARENA_BLOCK is the virtual block reserved by an owned shard.
@(private)
SESSION_MEMORY_ARENA_BLOCK :: 64 * 1024

when ODIN_DEBUG {
	Session_Tracking :: mem.Tracking_Allocator
} else {
	Session_Tracking :: struct {}
}

// Session_Memory_Record is one live session record in a shard.
@(private)
Session_Memory_Record :: struct {
	id:      [32]u8,
	expires: u64,
	head:    int,
	length:  int,
	prev:    int,
	next:    int,
	slot:    int,
	active:  bool,
}

// Session_Memory_Slot maps one keyed tag to a record index plus one; zero is empty.
@(private)
Session_Memory_Slot :: struct {
	tag:   [2]u64,
	index: int,
}

// Session_Memory_Block holds a fixed piece of one session's data and the next block index.
@(private)
Session_Memory_Block :: struct {
	data: [SESSION_MEMORY_BLOCK_BYTES]u8,
	next: int,
}

// Session_Memory_Shard holds one short-locked partition of the store.
@(private)
Session_Memory_Shard :: struct {
	lock:             sync.Mutex,
	owned:            bool,
	arena:            vmem.Arena,
	arena_ready:      bool,
	tracking:         Session_Tracking,
	allocator:        mem.Allocator,
	records:          []Session_Memory_Record,
	table:            []Session_Memory_Slot,
	blocks:           []Session_Memory_Block,
	free_records:     int,
	free_blocks:      int,
	free_block_count: int,
	lru_head:         int,
	lru_tail:         int,
	active_count:     int,
	used_bytes:       int,
	max_sessions:     int,
	max_bytes:        int,
	allocated:        bool,
}

// session_memory_shard_allocator makes the allocator of a shard on its first use.
@(private, require_results)
session_memory_shard_allocator :: proc(shard: ^Session_Memory_Shard) -> bool {
	if shard.owned && !shard.arena_ready {
		if err := vmem.arena_init_growing(&shard.arena, SESSION_MEMORY_ARENA_BLOCK); err != nil {
			return false
		}
		shard.arena_ready = true
		shard.allocator = vmem.arena_allocator(&shard.arena)
		when ODIN_DEBUG {
			mem.tracking_allocator_init(&shard.tracking, shard.allocator, runtime.heap_allocator())
			shard.allocator = mem.tracking_allocator(&shard.tracking)
		}
	}
	return shard.allocator.procedure != nil
}

// session_memory_table_cap picks a power-of-two table size with load at most one half.
@(private, require_results)
session_memory_table_cap :: proc(records: int) -> (int, bool) {
	if records <= 0 || records > max(int) / 2 {
		return 0, false
	}
	target := records * 2
	capacity := 1
	for capacity < target {
		if capacity > max(int) / 2 {
			return 0, false
		}
		capacity <<= 1
	}
	return capacity, true
}

// session_memory_block_cap bounds blocks for any set within both limits.
@(private, require_results)
session_memory_block_cap :: proc(max_bytes, max_sessions: int) -> int {
	if max_bytes <= 0 || max_sessions <= 0 {
		return 0
	}
	// ceil(len/K) <= len/K + 1, so the total is at most floor(B/K) + S blocks.
	base := max_bytes / SESSION_MEMORY_BLOCK_BYTES
	if base > max(int) - max_sessions {
		return 0
	}
	return base + max_sessions
}

// session_memory_shard_free_locked releases every allocation of a shard.
@(private)
session_memory_shard_free_locked :: proc(shard: ^Session_Memory_Shard) {
	if shard.owned {
		if shard.arena_ready {
			when ODIN_DEBUG {
				if err := mem.free_all(shard.allocator); err != nil {
					panic("session tracking cleanup failed")
				}
				mem.tracking_allocator_destroy(&shard.tracking)
				shard.tracking = {}
			}
			vmem.arena_destroy(&shard.arena)
			shard.arena = {}
			shard.arena_ready = false
		}
		shard.allocator = {}
	} else {
		if shard.records != nil {
			delete(shard.records, shard.allocator)
		}
		if shard.table != nil {
			delete(shard.table, shard.allocator)
		}
		if shard.blocks != nil {
			delete(shard.blocks, shard.allocator)
		}
	}
	shard.records, shard.table, shard.blocks = nil, nil, nil
	shard.free_records, shard.free_blocks, shard.free_block_count = -1, -1, 0
	shard.lru_head, shard.lru_tail = -1, -1
	shard.active_count, shard.used_bytes = 0, 0
	shard.allocated = false
}

// session_memory_shard_allocate_locked allocates the flat arrays and free lists on first use.
@(private, require_results)
session_memory_shard_allocate_locked :: proc(shard: ^Session_Memory_Shard) -> bool {
	if shard.allocated {
		return true
	}
	if !session_memory_shard_allocator(shard) {
		return false
	}
	if shard.records == nil {
		records, rerr := make([]Session_Memory_Record, shard.max_sessions, shard.allocator)
		if rerr != nil {
			return false
		}
		mem.zero(raw_data(records), len(records) * size_of(Session_Memory_Record))
		shard.records = records
	}
	if shard.table == nil {
		capacity, cok := session_memory_table_cap(shard.max_sessions)
		if !cok {
			return false
		}
		table, terr := make([]Session_Memory_Slot, capacity, shard.allocator)
		if terr != nil {
			return false
		}
		mem.zero(raw_data(table), len(table) * size_of(Session_Memory_Slot))
		shard.table = table
	}
	if shard.blocks == nil {
		capacity := session_memory_block_cap(shard.max_bytes, shard.max_sessions)
		if capacity <= 0 {
			return false
		}
		blocks, berr := make([]Session_Memory_Block, capacity, shard.allocator)
		if berr != nil {
			return false
		}
		mem.zero(raw_data(blocks), len(blocks) * size_of(Session_Memory_Block))
		shard.blocks = blocks
	}
	for i in 0 ..< len(shard.records) - 1 {
		shard.records[i].next = i + 1
	}
	shard.records[len(shard.records) - 1].next = -1
	shard.free_records = 0 if len(shard.records) > 0 else -1
	for i in 0 ..< len(shard.blocks) - 1 {
		shard.blocks[i].next = i + 1
	}
	shard.blocks[len(shard.blocks) - 1].next = -1
	shard.free_blocks = 0 if len(shard.blocks) > 0 else -1
	shard.free_block_count = len(shard.blocks)
	shard.lru_head, shard.lru_tail = -1, -1
	shard.active_count, shard.used_bytes = 0, 0
	shard.allocated = true
	return true
}

// session_memory_tag creates a keyed lookup tag; matching ids are still checked in constant time.
@(private)
session_memory_tag :: proc(store: ^Session_Memory, id: ^[32]u8) -> [2]u64 {
	return {
		siphash.sum_bytes_2_4(id[:], store.hash_key[0][:]),
		siphash.sum_bytes_2_4(id[:], store.hash_key[1][:]),
	}
}

// session_memory_tag_hash starts the table probe inside the shard.
@(private)
session_memory_tag_hash :: proc(tag: [2]u64) -> u64 {
	return tag[1] ~ (tag[0] >> 4)
}

// session_memory_table_find probes by tag and verifies the id in constant time.
@(private, require_results)
session_memory_table_find :: proc(shard: ^Session_Memory_Shard, tag: [2]u64, id: ^[32]u8) -> (record, slot: int, found: bool) {
	if !shard.allocated || len(shard.table) == 0 {
		return -1, -1, false
	}
	mask := len(shard.table) - 1
	i := int(session_memory_tag_hash(tag) & u64(mask))
	for _ in 0 ..< len(shard.table) {
		entry := shard.table[i]
		if entry.index == 0 {
			return -1, -1, false
		}
		if entry.tag == tag {
			index := entry.index - 1
			if index >= 0 && index < len(shard.records) {
				rec := &shard.records[index]
				if rec.active && crypto.compare_constant_time(rec.id[:], id[:]) == 1 {
					return index, i, true
				}
			}
		}
		i = (i + 1) & mask
	}
	return -1, -1, false
}

// session_memory_table_insert puts a record index into the first free probe slot.
@(private, require_results)
session_memory_table_insert :: proc(shard: ^Session_Memory_Shard, tag: [2]u64, record: int) -> bool {
	mask := len(shard.table) - 1
	i := int(session_memory_tag_hash(tag) & u64(mask))
	for _ in 0 ..< len(shard.table) {
		if shard.table[i].index == 0 {
			shard.table[i] = Session_Memory_Slot{tag = tag, index = record + 1}
			shard.records[record].slot = i
			return true
		}
		i = (i + 1) & mask
	}
	return false
}

// session_memory_table_remove deletes one slot and backward-shifts the probe cluster.
@(private)
session_memory_table_remove :: proc(shard: ^Session_Memory_Shard, at: int) {
	table := shard.table
	capacity := len(table)
	if capacity == 0 || at < 0 || at >= capacity {
		return
	}
	mask := capacity - 1
	hole := at
	table[hole] = {}
	i := (hole + 1) & mask
	for _ in 0 ..< capacity {
		if table[i].index == 0 {
			break
		}
		home := int(session_memory_tag_hash(table[i].tag) & u64(mask))
		dist_i := (i - home + capacity) & mask
		dist_hole := (hole - home + capacity) & mask
		if dist_hole < dist_i {
			table[hole] = table[i]
			moved := table[hole].index - 1
			if moved >= 0 && moved < len(shard.records) {
				shard.records[moved].slot = hole
			}
			table[i] = {}
			hole = i
		}
		i = (i + 1) & mask
	}
}

// session_memory_blocks_needed returns how many fixed blocks data takes.
@(private, require_results)
session_memory_blocks_needed :: proc(length: int) -> int {
	if length <= 0 {
		return 0
	}
	return (length + SESSION_MEMORY_BLOCK_BYTES - 1) / SESSION_MEMORY_BLOCK_BYTES
}

// session_memory_blocks_take pops one block index from the free list.
@(private, require_results)
session_memory_blocks_take :: proc(shard: ^Session_Memory_Shard) -> int {
	index := shard.free_blocks
	if index < 0 {
		return -1
	}
	shard.free_blocks = shard.blocks[index].next
	shard.blocks[index].next = -1
	shard.free_block_count -= 1
	return index
}

// session_memory_blocks_free_chain returns a record's blocks to the free list.
@(private)
session_memory_blocks_free_chain :: proc(shard: ^Session_Memory_Shard, head: int) {
	index := head
	for index >= 0 && index < len(shard.blocks) {
		next := shard.blocks[index].next
		shard.blocks[index].next = shard.free_blocks
		shard.free_blocks = index
		shard.free_block_count += 1
		index = next
	}
}

// session_memory_blocks_write copies data into a new linked chain of fixed blocks.
@(private, require_results)
session_memory_blocks_write :: proc(shard: ^Session_Memory_Shard, data: []u8) -> (head: int, ok: bool) {
	count := session_memory_blocks_needed(len(data))
	if shard.free_block_count < count {
		return -1, false
	}
	first, prev, pos := -1, -1, 0
	for _ in 0 ..< count {
		block := session_memory_blocks_take(shard)
		if block < 0 {
			if first >= 0 {
				session_memory_blocks_free_chain(shard, first)
			}
			return -1, false
		}
		if first < 0 {
			first = block
		} else {
			shard.blocks[prev].next = block
		}
		prev = block
		take := min(SESSION_MEMORY_BLOCK_BYTES, len(data) - pos)
		copy(shard.blocks[block].data[:take], data[pos:pos + take])
		pos += take
	}
	return first, true
}

// session_memory_blocks_read copies a record's chain into out.
@(private, require_results)
session_memory_blocks_read :: proc(shard: ^Session_Memory_Shard, rec: ^Session_Memory_Record, out: []u8) -> bool {
	if rec.length > len(out) {
		return false
	}
	pos := 0
	block := rec.head
	for pos < rec.length {
		if block < 0 || block >= len(shard.blocks) {
			return false
		}
		take := min(SESSION_MEMORY_BLOCK_BYTES, rec.length - pos)
		copy(out[pos:pos + take], shard.blocks[block].data[:take])
		pos += take
		block = shard.blocks[block].next
	}
	return true
}

// session_memory_lru_unlink removes one record from the least-recently-used list.
@(private)
session_memory_lru_unlink :: proc(shard: ^Session_Memory_Shard, index: int) {
	rec := &shard.records[index]
	if rec.prev >= 0 {
		shard.records[rec.prev].next = rec.next
	} else if shard.lru_head == index {
		shard.lru_head = rec.next
	}
	if rec.next >= 0 {
		shard.records[rec.next].prev = rec.prev
	} else if shard.lru_tail == index {
		shard.lru_tail = rec.prev
	}
	rec.prev, rec.next = -1, -1
}

// session_memory_lru_push_head puts one record at the front of the least-recently-used list.
@(private)
session_memory_lru_push_head :: proc(shard: ^Session_Memory_Shard, index: int) {
	rec := &shard.records[index]
	rec.prev, rec.next = -1, shard.lru_head
	if shard.lru_head >= 0 {
		shard.records[shard.lru_head].prev = index
	} else {
		shard.lru_tail = index
	}
	shard.lru_head = index
}

// session_memory_lru_touch marks a record as recently used.
@(private)
session_memory_lru_touch :: proc(shard: ^Session_Memory_Shard, index: int) {
	if shard.lru_head == index {
		return
	}
	session_memory_lru_unlink(shard, index)
	session_memory_lru_push_head(shard, index)
}

// session_memory_remove_locked frees a record's table slot, blocks, bytes and record index.
@(private)
session_memory_remove_locked :: proc(shard: ^Session_Memory_Shard, index: int) {
	if index < 0 || index >= len(shard.records) {
		return
	}
	rec := &shard.records[index]
	if !rec.active {
		return
	}
	session_memory_lru_unlink(shard, index)
	if rec.head >= 0 {
		session_memory_blocks_free_chain(shard, rec.head)
	}
	shard.used_bytes -= rec.length
	shard.active_count -= 1
	slot := rec.slot
	if slot >= 0 && slot < len(shard.table) {
		session_memory_table_remove(shard, slot)
	}
	rec^ = {}
	rec.head, rec.prev, rec.next, rec.slot = -1, -1, -1, -1
	rec.next = shard.free_records
	shard.free_records = index
}
