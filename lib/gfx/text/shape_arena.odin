// Flat chunked byte arena with O(1) boundary-tag coalescing and
// 16-bin segregated free lists for cached glyph and text storage.
package text

import "base:intrinsics"

// SHAPE_ARENA_CHUNK_MAX bounds arena chunks held by one cache.
SHAPE_ARENA_CHUNK_MAX :: 32

// SHAPE_ARENA_MIN_CHUNK is the first arena chunk size.
SHAPE_ARENA_MIN_CHUNK :: 2048

// SHAPE_ARENA_REF_BITS splits chunk index and byte offset in a ref.
SHAPE_ARENA_REF_BITS :: 20

// SHAPE_ARENA_REF_MASK extracts the byte offset from a ref.
SHAPE_ARENA_REF_MASK :: (1 << SHAPE_ARENA_REF_BITS) - 1

// SHAPE_ARENA_HDR_SIZE is the 8-byte boundary tag before each payload.
SHAPE_ARENA_HDR_SIZE :: 8

// SHAPE_ARENA_MIN_BLOCK holds the header plus free-list links.
SHAPE_ARENA_MIN_BLOCK :: 16

// SHAPE_ARENA_LIVE_FLAG marks an allocated block in size_flags.
SHAPE_ARENA_LIVE_FLAG :: u32(1)

// SHAPE_ARENA_NUM_BINS is the number of segregated free-list bins.
SHAPE_ARENA_NUM_BINS :: 16

// SHAPE_ARENA_BUDGET leaves room for the largest metadata set.
SHAPE_ARENA_BUDGET :: SHAPE_CACHE_BUDGET - SHAPE_CACHE_TABLE_BYTES - SHAPE_ENTRY_CHUNK_MAX * SHAPE_ENTRY_CHUNK * size_of(Shape_Cache_Entry)

// SHAPE_BIN_MIN holds the minimum total block size for each bin.
@(private, rodata)
SHAPE_BIN_MIN := [SHAPE_ARENA_NUM_BINS]int{
	16, 24, 32, 48, 64, 96, 128, 192,
	256, 384, 512, 1024, 2048, 4096, 8192, 16384,
}

// Shape_Block_Hdr is the 8-byte boundary tag at every block start.
// Bit 0 of size_flags is 1 for live blocks and 0 for free blocks.
Shape_Block_Hdr :: struct {
	size_flags: u32,
	prev_size:  u32,
}

// Shape_Free_Links stores doubly-linked bin pointers inside free payloads.
Shape_Free_Links :: struct {
	prev: i32,
	next: i32,
}

// Shape_Cache_Arena_Chunk is one immutable-address arena segment.
Shape_Cache_Arena_Chunk :: struct {
	data:      []u8,
	used:      int,
	last_size: u32,
}

@(private)
shape_align8 :: proc(n: int) -> int {
	return ((n + 7) >> 3) << 3
}

@(private)
shape_arena_ref :: proc(chunk, off: int) -> i32 {
	return i32((u32(chunk) << SHAPE_ARENA_REF_BITS) | u32(off))
}

@(private)
shape_arena_chunk_of :: proc(ref: i32) -> int {
	return int(u32(ref) >> SHAPE_ARENA_REF_BITS)
}

@(private)
shape_arena_off_of :: proc(ref: i32) -> int {
	return int(u32(ref) & SHAPE_ARENA_REF_MASK)
}

@(private, require_results)
shape_arena_hdr :: proc(c: ^Shape_Cache, block_ref: i32) -> ^Shape_Block_Hdr {
	ch := shape_arena_chunk_of(block_ref)
	off := shape_arena_off_of(block_ref)
	return cast(^Shape_Block_Hdr)rawptr(&c.chunks[ch].data[off])
}

@(private, require_results)
shape_arena_links :: proc(c: ^Shape_Cache, block_ref: i32) -> ^Shape_Free_Links {
	ch := shape_arena_chunk_of(block_ref)
	off := shape_arena_off_of(block_ref) + SHAPE_ARENA_HDR_SIZE
	return cast(^Shape_Free_Links)rawptr(&c.chunks[ch].data[off])
}

// shape_bin_for_insert returns the largest bin whose minimum <= size.
@(private, require_results)
shape_bin_for_insert :: proc(size: int) -> int {
	b := 0
	for i in 1..<SHAPE_ARENA_NUM_BINS {
		if size >= SHAPE_BIN_MIN[i] {
			b = i
		} else {
			break
		}
	}
	return b
}

// shape_bin_for_alloc returns the smallest bin whose minimum >= need.
@(private, require_results)
shape_bin_for_alloc :: proc(need: int) -> int {
	for i in 0..<SHAPE_ARENA_NUM_BINS {
		if SHAPE_BIN_MIN[i] >= need {
			return i
		}
	}
	return -1
}

@(private)
shape_bin_push :: proc(c: ^Shape_Cache, block_ref: i32, bsize: u32) {
	b := shape_bin_for_insert(int(bsize))
	old_head := c.free_bins[b]
	ln := shape_arena_links(c, block_ref)
	ln.prev = -1
	ln.next = old_head
	if old_head >= 0 {
		shape_arena_links(c, old_head).prev = block_ref
	}
	c.free_bins[b] = block_ref
	c.free_mask |= u16(1) << u16(b)
}

@(private)
shape_bin_remove :: proc(c: ^Shape_Cache, block_ref: i32, bsize: u32) {
	b := shape_bin_for_insert(int(bsize))
	ln := shape_arena_links(c, block_ref)
	if ln.prev >= 0 {
		shape_arena_links(c, ln.prev).next = ln.next
	} else {
		c.free_bins[b] = ln.next
		if ln.next < 0 {
			c.free_mask &= ~(u16(1) << u16(b))
		}
	}
	if ln.next >= 0 {
		shape_arena_links(c, ln.next).prev = ln.prev
	}
	ln.prev = -1
	ln.next = -1
}

// shape_arena_take_block unlinks a free block, splits any >= 16 byte
// remainder back into its bin, and returns the 8-byte aligned payload ref.
@(private, require_results)
shape_arena_take_block :: proc(c: ^Shape_Cache, block_ref: i32, need: int) -> i32 {
	hdr := shape_arena_hdr(c, block_ref)
	bsize := hdr.size_flags & ~SHAPE_ARENA_LIVE_FLAG
	shape_bin_remove(c, block_ref, bsize)
	ch_idx := shape_arena_chunk_of(block_ref)
	off := shape_arena_off_of(block_ref)
	ch := &c.chunks[ch_idx]
	rem := int(bsize) - need
	if rem >= SHAPE_ARENA_MIN_BLOCK {
		hdr.size_flags = u32(need) | SHAPE_ARENA_LIVE_FLAG
		rem_off := off + need
		if rem_off + rem == ch.used {
			ch.used = rem_off
			ch.last_size = u32(need)
		} else {
			rem_ref := shape_arena_ref(ch_idx, rem_off)
			rh := cast(^Shape_Block_Hdr)rawptr(&ch.data[rem_off])
			rh.size_flags = u32(rem)
			rh.prev_size = u32(need)
			after_off := rem_off + rem
			if after_off < ch.used {
				ah := cast(^Shape_Block_Hdr)rawptr(&ch.data[after_off])
				ah.prev_size = u32(rem)
			}
			shape_bin_push(c, rem_ref, u32(rem))
		}
	} else {
		hdr.size_flags = bsize | SHAPE_ARENA_LIVE_FLAG
	}
	return shape_arena_ref(ch_idx, off + SHAPE_ARENA_HDR_SIZE)
}

// shape_arena_bytes sums allocated arena chunk bytes.
@(private, require_results)
shape_arena_bytes :: proc(c: ^Shape_Cache) -> int {
	total := 0
	for i in 0..<int(c.chunk_count) {
		total += len(c.chunks[i].data)
	}
	return total
}

// shape_arena_alloc takes a block from segregated bins, chunk bump
// space, or a new chunk within SHAPE_ARENA_BUDGET, returning a payload ref.
@(private, require_results)
shape_arena_alloc :: proc(c: ^Shape_Cache, e: ^Engine, requested: int) -> (i32, bool) {
	if requested <= 0 {
		return -1, true
	}
	need := max(SHAPE_ARENA_MIN_BLOCK, shape_align8(requested) + SHAPE_ARENA_HDR_SIZE)
	b := shape_bin_for_alloc(need)
	if b >= 0 {
		mask := c.free_mask & (~u16(0) << u16(b))
		if mask != 0 {
			pick := int(intrinsics.count_trailing_zeros(mask))
			return shape_arena_take_block(c, c.free_bins[pick], need), true
		}
	} else {
		ref := c.free_bins[SHAPE_ARENA_NUM_BINS - 1]
		for ref >= 0 {
			hdr := shape_arena_hdr(c, ref)
			bsize := int(hdr.size_flags & ~SHAPE_ARENA_LIVE_FLAG)
			if bsize >= need {
				return shape_arena_take_block(c, ref, need), true
			}
			ref = shape_arena_links(c, ref).next
		}
	}
	for i in 0..<int(c.chunk_count) {
		ch := &c.chunks[i]
		if ch.used + need <= len(ch.data) {
			off := ch.used
			hdr := cast(^Shape_Block_Hdr)rawptr(&ch.data[off])
			hdr.size_flags = u32(need) | SHAPE_ARENA_LIVE_FLAG
			hdr.prev_size = ch.last_size
			ch.used += need
			ch.last_size = u32(need)
			return shape_arena_ref(i, off + SHAPE_ARENA_HDR_SIZE), true
		}
	}
	if int(c.chunk_count) >= SHAPE_ARENA_CHUNK_MAX {
		return -1, false
	}
	hint := SHAPE_ARENA_MIN_CHUNK
	for _ in 0..<min(int(c.chunk_count), 8) {
		hint *= 2
	}
	target := max(hint, need)
	remaining := SHAPE_ARENA_BUDGET - shape_arena_bytes(c)
	if remaining < need {
		return -1, false
	}
	if target > remaining {
		target = (remaining >> 3) << 3
	}
	if target < need {
		return -1, false
	}
	data, merr := make([]u8, target, e.allocator)
	if merr != nil {
		return -1, false
	}
	idx := int(c.chunk_count)
	hdr := cast(^Shape_Block_Hdr)rawptr(&data[0])
	hdr.size_flags = u32(need) | SHAPE_ARENA_LIVE_FLAG
	hdr.prev_size = 0
	c.chunks[idx] = Shape_Cache_Arena_Chunk{
		data = data,
		used = need,
		last_size = u32(need),
	}
	c.chunk_count += 1
	return shape_arena_ref(idx, SHAPE_ARENA_HDR_SIZE), true
}

// shape_arena_free returns a payload block, coalesces adjacent free
// blocks in O(1), and returns the resulting free or chunk-tail span.
@(private)
shape_arena_free :: proc(c: ^Shape_Cache, payload_ref: i32) -> int {
	if payload_ref < 0 {
		return 0
	}
	ch_idx := shape_arena_chunk_of(payload_ref)
	payload_off := shape_arena_off_of(payload_ref)
	if payload_off < SHAPE_ARENA_HDR_SIZE {
		return 0
	}
	block_off := payload_off - SHAPE_ARENA_HDR_SIZE
	ch := &c.chunks[ch_idx]
	hdr := cast(^Shape_Block_Hdr)rawptr(&ch.data[block_off])
	bsize := hdr.size_flags & ~SHAPE_ARENA_LIVE_FLAG
	prev_size := hdr.prev_size
	next_off := block_off + int(bsize)
	if next_off < ch.used {
		nh := cast(^Shape_Block_Hdr)rawptr(&ch.data[next_off])
		if (nh.size_flags & SHAPE_ARENA_LIVE_FLAG) == 0 {
			nsize := nh.size_flags & ~SHAPE_ARENA_LIVE_FLAG
			shape_bin_remove(c, shape_arena_ref(ch_idx, next_off), nsize)
			bsize += nsize
		}
	}
	if prev_size > 0 {
		prev_off := block_off - int(prev_size)
		ph := cast(^Shape_Block_Hdr)rawptr(&ch.data[prev_off])
		if (ph.size_flags & SHAPE_ARENA_LIVE_FLAG) == 0 {
			psize := ph.size_flags & ~SHAPE_ARENA_LIVE_FLAG
			shape_bin_remove(c, shape_arena_ref(ch_idx, prev_off), psize)
			block_off = prev_off
			bsize += psize
			hdr = ph
			prev_size = ph.prev_size
		}
	}
	if block_off + int(bsize) == ch.used {
		ch.used = block_off
		ch.last_size = prev_size if block_off > 0 else 0
		return len(ch.data) - ch.used
	}
	hdr.size_flags = bsize
	hdr.prev_size = prev_size
	after_off := block_off + int(bsize)
	if after_off < ch.used {
		ah := cast(^Shape_Block_Hdr)rawptr(&ch.data[after_off])
		ah.prev_size = bsize
	}
	shape_bin_push(c, shape_arena_ref(ch_idx, block_off), bsize)
	return int(bsize)
}
