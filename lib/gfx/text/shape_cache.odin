// Bounded CLOCK cache of shaped one-line runs: measure and draw
// reuse the HarfBuzz/DirectWrite/CoreText result for an exact
// (text bytes, pixel size, bold engine, font-set size) request.
// Storage is a flat chunked arena owned by the engine; chunks
// never move, so borrowed glyph slices stay valid until their
// entry is evicted or the engine unloads. Pinned entries (runs
// a caller is still using) are never evicted or reused. The
// whole cache, including text bytes and metadata, is capped at
// SHAPE_CACHE_BUDGET bytes.
package text

import "base:intrinsics"

// SHAPE_CACHE_BUDGET bounds all bytes held by the line cache per engine.
SHAPE_CACHE_BUDGET :: 512 * 1024

// SHAPE_CACHE_GLYPH_MAX refuses to cache runs longer than this.
SHAPE_CACHE_GLYPH_MAX :: 1024

// SHAPE_CACHE_TABLE_SLOTS is the fixed open-addressing table size.
SHAPE_CACHE_TABLE_SLOTS :: 2048

// SHAPE_CACHE_TABLE_MASK masks a table slot index.
SHAPE_CACHE_TABLE_MASK :: SHAPE_CACHE_TABLE_SLOTS - 1

// SHAPE_CACHE_MAX_ENTRIES keeps the table load at most three quarters.
SHAPE_CACHE_MAX_ENTRIES :: SHAPE_CACHE_TABLE_SLOTS * 3 / 4

// SHAPE_ENTRY_CHUNK entries are allocated per metadata chunk.
SHAPE_ENTRY_CHUNK :: 32

// SHAPE_ENTRY_CHUNK_SHIFT divides an entry id into chunk index.
SHAPE_ENTRY_CHUNK_SHIFT :: 5

// SHAPE_ENTRY_CHUNK_MASK extracts an entry id's offset within its chunk.
SHAPE_ENTRY_CHUNK_MASK :: SHAPE_ENTRY_CHUNK - 1

// SHAPE_ENTRY_CHUNK_MAX bounds metadata chunks (1536 entry slots).
SHAPE_ENTRY_CHUNK_MAX :: 48

// SHAPE_CACHE_TABLE_BYTES reserves the inline table in the budget.
SHAPE_CACHE_TABLE_BYTES :: SHAPE_CACHE_TABLE_SLOTS * size_of(u16)

// SHAPE_SCRATCH_SLOTS holds simultaneous uncached borrowed runs.
SHAPE_SCRATCH_SLOTS :: 2

// CLOCK state bits stored in Shape_Cache_Entry.ref.
SHAPE_REF_OCCUPIED :: u8(0x80)
SHAPE_REF_USED     :: u8(0x01)
SHAPE_REF_HOT      :: u8(0x81)

// Packed meta field limits (24-bit len, 24-bit px, 15-bit fonts, 1-bit bold).
SHAPE_META_MAX_LEN   :: 0xFFFFFF
SHAPE_META_MAX_PX    :: 0xFFFFFF
SHAPE_META_MAX_FONTS :: 0x7FFF

// Shape_Borrow is one borrowed shaped line plus its release token.
Shape_Borrow :: struct {
	glyphs:  []Shaped_Glyph,
	width:   i32,
	advance: i32,
	entry:   i32, // cache entry id, or -1 when borrowed from scratch
	scratch: i32, // scratch slot, or -1 when cached
}

// Shape_Cache_Entry is one cached run's metadata (48 bytes).
// Data bytes live in the cache's arena chunks, never in this struct.
Shape_Cache_Entry :: struct {
	hash:       u64,
	meta:       u64,
	text_ptr:   [^]u8,
	glyph_ref:  i32,
	glyph_len:  i32,
	width:      i32,
	advance:    i32,
	next_free:  i32,
	pins:       u16,
	text_chunk: u8,
	ref:        u8,
}

// Shape_Cache is the per-engine line cache state.
Shape_Cache :: struct {
	inited:            bool,
	table:             [SHAPE_CACHE_TABLE_SLOTS]u16,
	entry_chunks:      [SHAPE_ENTRY_CHUNK_MAX][]Shape_Cache_Entry,
	entry_chunk_count: i32,
	free_entry_id:     i32,
	chunks:            [SHAPE_ARENA_CHUNK_MAX]Shape_Cache_Arena_Chunk,
	chunk_count:       i32,
	free_bins:         [SHAPE_ARENA_NUM_BINS]i32,
	free_mask:         u16,
	count:             i32,
	clock_hand:        i32,
}

// shape_hash64 hashes 8-byte chunks with a multiply-and-fold mix;
// short and tail reads stay inside the string and work unaligned.
shape_hash64 :: #force_inline proc(text: string) -> u64 {
	n := len(text)
	h: u64 = 0x243f6a8885a308d3 ~ (u64(n) * 0x9e3779b97f4a7c15)
	if n >= 8 {
		i := 0
		for i + 8 <= n {
			w := intrinsics.unaligned_load(cast(^u64)rawptr(raw_data(text[i:])))
			h = (h ~ w) * 0x9e3779b185ebca87
			h ~= h >> 29
			i += 8
		}
		if i < n {
			w := intrinsics.unaligned_load(cast(^u64)rawptr(raw_data(text[n - 8:])))
			h = (h ~ w) * 0xc2b2ae3d27d4eb4f
			h ~= h >> 31
		}
	} else if n >= 4 {
		a := intrinsics.unaligned_load(cast(^u32)rawptr(raw_data(text)))
		b := intrinsics.unaligned_load(cast(^u32)rawptr(raw_data(text[n - 4:])))
		w := u64(a) | (u64(b) << 32)
		h = (h ~ w) * 0xc2b2ae3d27d4eb4f
		h ~= h >> 31
	} else if n > 0 {
		w := u64(text[0])
		if n > 1 {
			w |= u64(text[1]) << 8
		}
		if n > 2 {
			w |= u64(text[2]) << 16
		}
		h = (h ~ w) * 0xc2b2ae3d27d4eb4f
		h ~= h >> 31
	}
	h ~= h >> 33
	h *= 0xff51afd7ed558ccd
	h ~= h >> 33
	return h
}

// shape_pack_meta packs (text_len, px, fonts, bold) into a u64 key.
@(private, require_results)
shape_pack_meta :: #force_inline proc(text_len: int, px: i32, fonts: int, bold: bool) -> u64 {
	return u64(text_len & SHAPE_META_MAX_LEN) |
		(u64(u32(px) & SHAPE_META_MAX_PX) << 24) |
		(u64(u32(fonts) & SHAPE_META_MAX_FONTS) << 48) |
		(u64(bold) << 63)
}

// shape_entry_text_len extracts the cached text byte length from meta.
@(private, require_results)
shape_entry_text_len :: #force_inline proc(en: ^Shape_Cache_Entry) -> int {
	return int(en.meta & SHAPE_META_MAX_LEN)
}

// shape_text_eq compares text against the cached byte slice at ptr.
// Callers verify en.meta == meta first, so ptr points to exactly
// len(text) bytes inside an immutable arena chunk.
@(private, require_results)
shape_text_eq :: #force_inline proc(ptr: [^]u8, text: string) -> bool {
	n := len(text)
	if n == 0 {
		return true
	}
	if ptr == nil {
		return false
	}
	src := raw_data(text)
	if n == 8 {
		a := intrinsics.unaligned_load(cast(^u64)rawptr(ptr))
		b := intrinsics.unaligned_load(cast(^u64)rawptr(src))
		return a == b
	}
	if n >= 4 && n < 8 {
		a0 := intrinsics.unaligned_load(cast(^u32)rawptr(ptr))
		b0 := intrinsics.unaligned_load(cast(^u32)rawptr(src))
		a1 := intrinsics.unaligned_load(cast(^u32)rawptr(ptr[n - 4:]))
		b1 := intrinsics.unaligned_load(cast(^u32)rawptr(src[n - 4:]))
		return a0 == b0 && a1 == b1
	}
	if n < 4 {
		if ptr[0] != src[0] {
			return false
		}
		if n > 1 && ptr[1] != src[1] {
			return false
		}
		if n > 2 && ptr[2] != src[2] {
			return false
		}
		return true
	}
	return string(ptr[:n]) == text
}

// shape_cache_bytes counts all persistent bytes owned by the cache.
@(private, require_results)
shape_cache_bytes :: proc(c: ^Shape_Cache) -> int {
	total := SHAPE_CACHE_TABLE_BYTES + shape_arena_bytes(c)
	for i in 0..<int(c.entry_chunk_count) {
		total += len(c.entry_chunks[i]) * size_of(Shape_Cache_Entry)
	}
	return total
}

@(private, require_results)
shape_entry_at :: #force_inline proc(c: ^Shape_Cache, id: i32) -> ^Shape_Cache_Entry {
	ch := int(u32(id) >> SHAPE_ENTRY_CHUNK_SHIFT)
	local := int(u32(id) & SHAPE_ENTRY_CHUNK_MASK)
	return &c.entry_chunks[ch][local]
}

@(private)
shape_cache_ensure :: proc(c: ^Shape_Cache) {
	if c.inited {
		return
	}
	c.free_entry_id = -1
	for &b in c.free_bins {
		b = -1
	}
	c.free_mask = 0
	c.clock_hand = 0
	c.inited = true
}

@(private)
shape_entry_glyphs :: proc(c: ^Shape_Cache, en: ^Shape_Cache_Entry) -> []Shaped_Glyph {
	n := int(en.glyph_len)
	if n == 0 || en.glyph_ref < 0 {
		return nil
	}
	ch := shape_arena_chunk_of(en.glyph_ref)
	off := shape_arena_off_of(en.glyph_ref)
	base := cast([^]Shaped_Glyph)rawptr(&c.chunks[ch].data[off])
	return base[:n]
}

// shape_entry_get returns a free metadata slot, allocating a chunk.
@(private, require_results)
shape_entry_get :: proc(c: ^Shape_Cache, e: ^Engine) -> (en: ^Shape_Cache_Entry, id: i32, ok: bool) {
	if c.free_entry_id >= 0 {
		id = c.free_entry_id
		en = shape_entry_at(c, id)
		c.free_entry_id = en.next_free
		en^ = {}
		en.next_free = -1
		return en, id, true
	}
	if int(c.entry_chunk_count) >= SHAPE_ENTRY_CHUNK_MAX {
		return nil, -1, false
	}
	chunk_bytes := SHAPE_ENTRY_CHUNK * size_of(Shape_Cache_Entry)
	if shape_cache_bytes(c) + chunk_bytes > SHAPE_CACHE_BUDGET {
		return nil, -1, false
	}
	data, merr := make([]Shape_Cache_Entry, SHAPE_ENTRY_CHUNK, e.allocator)
	if merr != nil {
		return nil, -1, false
	}
	idx := int(c.entry_chunk_count)
	c.entry_chunks[idx] = data
	c.entry_chunk_count += 1
	base_id := i32(idx << SHAPE_ENTRY_CHUNK_SHIFT)
	for j := SHAPE_ENTRY_CHUNK - 1; j >= 1; j -= 1 {
		data[j].next_free = c.free_entry_id
		c.free_entry_id = base_id + i32(j)
	}
	data[0].next_free = -1
	return &data[0], base_id, true
}

// shape_entry_free resets an entry and pushes its id onto the free list.
@(private)
shape_entry_free :: proc(c: ^Shape_Cache, en: ^Shape_Cache_Entry, id: i32) {
	en^ = {}
	en.next_free = c.free_entry_id
	c.free_entry_id = id
}

@(private)
shape_table_insert :: proc(c: ^Shape_Cache, id: i32) {
	en := shape_entry_at(c, id)
	idx := int(en.hash & SHAPE_CACHE_TABLE_MASK)
	for _ in 0..<SHAPE_CACHE_TABLE_SLOTS {
		if c.table[idx] == 0 {
			c.table[idx] = u16(id + 1)
			return
		}
		idx = (idx + 1) & SHAPE_CACHE_TABLE_MASK
	}
}

@(private)
shape_table_delete :: proc(c: ^Shape_Cache, target_id: i32, hash: u64) {
	want := u16(target_id + 1)
	idx := int(hash & SHAPE_CACHE_TABLE_MASK)
	found := -1
	for _ in 0..<SHAPE_CACHE_TABLE_SLOTS {
		v := c.table[idx]
		if v == 0 {
			return
		}
		if v == want {
			found = idx
			break
		}
		idx = (idx + 1) & SHAPE_CACHE_TABLE_MASK
	}
	if found < 0 {
		return
	}
	hole := found
	j := (hole + 1) & SHAPE_CACHE_TABLE_MASK
	for _ in 0..<SHAPE_CACHE_TABLE_SLOTS {
		v := c.table[j]
		if v == 0 {
			c.table[hole] = 0
			return
		}
		other := shape_entry_at(c, i32(v) - 1)
		home := int(other.hash & SHAPE_CACHE_TABLE_MASK)
		if ((j - home) & SHAPE_CACHE_TABLE_MASK) >= ((j - hole) & SHAPE_CACHE_TABLE_MASK) {
			c.table[hole] = v
			hole = j
		}
		j = (j + 1) & SHAPE_CACHE_TABLE_MASK
	}
	c.table[hole] = 0
}

// shape_cache_get returns the cached run and width or hit=false.
@(private, require_results)
shape_cache_get :: proc(e: ^Engine, text: string) -> (glyphs: []Shaped_Glyph, width: i32, advance: i32, id: i32, hit: bool) {
	c := &e.shape_cache
	if !c.inited || c.count <= 0 ||
	   len(text) > SHAPE_META_MAX_LEN ||
	   e.px < 0 || e.px > SHAPE_META_MAX_PX ||
	   e.shape_fonts < 0 || e.shape_fonts > SHAPE_META_MAX_FONTS {
		return nil, 0, 0, -1, false
	}
	hash := shape_hash64(text)
	meta := shape_pack_meta(len(text), e.px, e.shape_fonts, e.bold)
	idx := int(hash & SHAPE_CACHE_TABLE_MASK)
	for _ in 0..<SHAPE_CACHE_TABLE_SLOTS {
		v := c.table[idx]
		if v == 0 {
			return nil, 0, 0, -1, false
		}
		en_id := i32(v) - 1
		en := shape_entry_at(c, en_id)
		if en.hash == hash && en.meta == meta && shape_text_eq(en.text_ptr, text) {
			if en.ref == SHAPE_REF_OCCUPIED {
				en.ref = SHAPE_REF_HOT
			}
			return shape_entry_glyphs(c, en), en.width, en.advance, en_id, true
		}
		idx = (idx + 1) & SHAPE_CACHE_TABLE_MASK
	}
	return nil, 0, 0, -1, false
}

// shape_cache_get_width is the measure fast path returning width only.
@(private, require_results)
shape_cache_get_width :: #force_inline proc(e: ^Engine, text: string) -> (width: i32, hit: bool) {
	c := &e.shape_cache
	if !c.inited || c.count <= 0 ||
	   len(text) > SHAPE_META_MAX_LEN ||
	   e.px < 0 || e.px > SHAPE_META_MAX_PX ||
	   e.shape_fonts < 0 || e.shape_fonts > SHAPE_META_MAX_FONTS {
		return 0, false
	}
	hash := shape_hash64(text)
	meta := shape_pack_meta(len(text), e.px, e.shape_fonts, e.bold)
	idx := int(hash & SHAPE_CACHE_TABLE_MASK)
	for _ in 0..<SHAPE_CACHE_TABLE_SLOTS {
		v := c.table[idx]
		if v == 0 {
			return 0, false
		}
		en := shape_entry_at(c, i32(v) - 1)
		if en.hash == hash && en.meta == meta && shape_text_eq(en.text_ptr, text) {
			if en.ref == SHAPE_REF_OCCUPIED {
				en.ref = SHAPE_REF_HOT
			}
			return en.width, true
		}
		idx = (idx + 1) & SHAPE_CACHE_TABLE_MASK
	}
	return 0, false
}

// shape_cache_pin marks an entry as borrowed by the current caller.
@(private)
shape_cache_pin :: proc(e: ^Engine, id: i32) {
	en := shape_entry_at(&e.shape_cache, id)
	en.pins += 1
}

// shape_cache_unpin releases a borrow taken with shape_cache_pin/get/put.
@(private)
shape_cache_unpin :: proc(e: ^Engine, id: i32) {
	en := shape_entry_at(&e.shape_cache, id)
	if en.pins > 0 {
		en.pins -= 1
	}
}

// Borrow safety: arena chunks are never reallocated, moved or
// compacted, so a returned glyph slice stays at its address until
// unload. Eviction only frees blocks of entries with pins == 0,
// and shape_borrowed pins every borrowed entry. An insert made
// while draw holds a line (shaping the ellipsis) therefore cannot
// evict or reuse that line's block; uncached runs use separate
// engine scratch slots, two covering the line and ellipsis pair.
// shape_cache_evict_one drops one unpinned entry using CLOCK
// (second-chance) replacement and returns the largest freed span.
@(private, require_results)
shape_cache_evict_one :: proc(c: ^Shape_Cache) -> (evicted: bool, max_span: int) {
	total := int(c.entry_chunk_count) << SHAPE_ENTRY_CHUNK_SHIFT
	if total <= 0 || c.count <= 0 {
		return false, 0
	}
	hand := int(c.clock_hand)
	if hand < 0 || hand >= total {
		hand = 0
	}
	for _ in 0 ..< total * 2 {
		id := i32(hand)
		hand += 1
		if hand >= total {
			hand = 0
		}
		en := shape_entry_at(c, id)
		if (en.ref & SHAPE_REF_OCCUPIED) == 0 || en.pins > 0 {
			continue
		}
		if (en.ref & SHAPE_REF_USED) != 0 {
			en.ref = SHAPE_REF_OCCUPIED
			continue
		}
		shape_table_delete(c, id, en.hash)
		if en.glyph_len > 0 && en.glyph_ref >= 0 {
			span := shape_arena_free(c, en.glyph_ref)
			if span > max_span {
				max_span = span
			}
		}
		tlen := shape_entry_text_len(en)
		if tlen > 0 && en.text_ptr != nil {
			ch := int(en.text_chunk)
			off := int(uintptr(rawptr(en.text_ptr)) - uintptr(raw_data(c.chunks[ch].data)))
			span := shape_arena_free(c, shape_arena_ref(ch, off))
			if span > max_span {
				max_span = span
			}
		}
		shape_entry_free(c, en, id)
		c.count -= 1
		c.clock_hand = i32(hand)
		return true, max_span
	}
	c.clock_hand = i32(hand)
	return false, 0
}

// shape_evict_for_span evicts entries until a freed span reaches need.
@(private, require_results)
shape_evict_for_span :: proc(c: ^Shape_Cache, need: int) -> bool {
	evicted_any := false
	for {
		ev, span := shape_cache_evict_one(c)
		if !ev {
			return evicted_any
		}
		evicted_any = true
		if span >= need {
			return true
		}
	}
}

// shape_cache_put copies glyphs and text into the arena; ok=false when
// the run is overlong, the budget cannot fit it, or no entry is free.
@(private, require_results)
shape_cache_put :: proc(e: ^Engine, text: string, glyphs: []Shaped_Glyph) -> ([]Shaped_Glyph, i32, i32, i32, bool) {
	if len(glyphs) > SHAPE_CACHE_GLYPH_MAX {
		return nil, 0, 0, -1, false
	}
	if len(text) > SHAPE_CACHE_BUDGET || len(text) > SHAPE_META_MAX_LEN {
		return nil, 0, 0, -1, false
	}
	if e.px < 0 || e.px > SHAPE_META_MAX_PX || e.shape_fonts < 0 || e.shape_fonts > SHAPE_META_MAX_FONTS {
		return nil, 0, 0, -1, false
	}
	glyph_bytes := len(glyphs) * size_of(Shaped_Glyph)
	text_bytes := len(text)
	need_g := max(SHAPE_ARENA_MIN_BLOCK, shape_align8(glyph_bytes) + SHAPE_ARENA_HDR_SIZE) if glyph_bytes > 0 else 0
	need_t := max(SHAPE_ARENA_MIN_BLOCK, shape_align8(text_bytes) + SHAPE_ARENA_HDR_SIZE) if text_bytes > 0 else 0
	if need_g + need_t > SHAPE_ARENA_BUDGET {
		return nil, 0, 0, -1, false
	}
	c := &e.shape_cache
	shape_cache_ensure(c)
	hash := shape_hash64(text)
	meta := shape_pack_meta(text_bytes, e.px, e.shape_fonts, e.bold)
	advance: i32
	for g in glyphs {
		advance += g.advance
	}
	width := (advance + 32) >> 6
	for _ in 0..<SHAPE_CACHE_MAX_ENTRIES + 1 {
		if int(c.count) >= SHAPE_CACHE_MAX_ENTRIES {
			ev, _ := shape_cache_evict_one(c)
			if !ev {
				return nil, 0, 0, -1, false
			}
		}
		en, id, id_ok := shape_entry_get(c, e)
		if !id_ok {
			ev, _ := shape_cache_evict_one(c)
			if !ev {
				return nil, 0, 0, -1, false
			}
			continue
		}
		gref, g_ok := shape_arena_alloc(c, e, glyph_bytes)
		if !g_ok {
			shape_entry_free(c, en, id)
			if !shape_evict_for_span(c, need_g) {
				return nil, 0, 0, -1, false
			}
			continue
		}
		tref, t_ok := shape_arena_alloc(c, e, text_bytes)
		if !t_ok {
			if glyph_bytes > 0 {
				_ = shape_arena_free(c, gref)
			}
			shape_entry_free(c, en, id)
			if !shape_evict_for_span(c, need_t) {
				return nil, 0, 0, -1, false
			}
			continue
		}
		en^ = Shape_Cache_Entry{
			hash = hash,
			meta = meta,
			glyph_ref = gref,
			glyph_len = i32(len(glyphs)),
			width = width,
			advance = advance,
			next_free = -1,
			ref = SHAPE_REF_HOT,
		}
		if glyph_bytes > 0 {
			gch := shape_arena_chunk_of(gref)
			goff := shape_arena_off_of(gref)
			dst := (cast([^]Shaped_Glyph)rawptr(&c.chunks[gch].data[goff]))[:len(glyphs)]
			copy(dst, glyphs)
		}
		if text_bytes > 0 {
			tch := shape_arena_chunk_of(tref)
			toff := shape_arena_off_of(tref)
			copy(c.chunks[tch].data[toff:toff + text_bytes], text)
			en.text_ptr = cast([^]u8)rawptr(&c.chunks[tch].data[toff])
			en.text_chunk = u8(tch)
		}
		c.count += 1
		shape_table_insert(c, id)
		return shape_entry_glyphs(c, en), width, advance, id, true
	}
	return nil, 0, 0, -1, false
}

// shape_cache_clear frees every cached run and its storage (unload).
@(private)
shape_cache_clear :: proc(e: ^Engine) {
	c := &e.shape_cache
	for i in 0..<int(c.entry_chunk_count) {
		if c.entry_chunks[i] != nil {
			delete(c.entry_chunks[i], e.allocator)
		}
	}
	for i in 0..<int(c.chunk_count) {
		if c.chunks[i].data != nil {
			delete(c.chunks[i].data, e.allocator)
		}
	}
	c^ = {}
	e.shape_fonts = 0
}
