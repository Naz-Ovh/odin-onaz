#+build linux, windows, darwin
// Shared one-line borrow and owning shape entry points for the
// real shaping backends. Each backend supplies shape_fresh_into.
package text

// Cap_Slot is one kept capital height; engines hold CAP_SLOTS of them,
// picked by pixel size, so a size change does not read the font again.
Cap_Slot :: struct {
	px, height: i32,
}

// CAP_SLOTS is how many sizes keep their capital height.
CAP_SLOTS :: 8

// round_advances turns 26.6 cluster widths into whole pixels. The
// remainder carries on to the next cluster, so that any stretch of a line
// stays within one pixel of its drawn width. Hard breaks are zero.
@(private)
round_advances :: proc(text: string, clusters: []Cluster, raw, advances: []i32) {
	pen: i32
	for c, i in clusters {
		if cluster_is_hard_break(text, c) {
			advances[i], pen = 0, 0
			continue
		}
		before := (pen + 32) >> 6
		pen += max(0, raw[i])
		advances[i] = (pen + 32) >> 6 - before
	}
}

// shape_advance_raw sums raw glyph advances.
@(private, require_results)
shape_advance_raw :: proc(glyphs: []Shaped_Glyph) -> i32 {
	pen: i32
	for g in glyphs {
		pen += g.advance
	}
	return pen
}

// shape_scratch_acquire reserves one engine-owned output buffer.
@(private, require_results)
shape_scratch_acquire :: proc(e: ^Engine) -> (out: ^[dynamic]Shaped_Glyph, slot: i32, ok: bool) {
	for i in 0..<SHAPE_SCRATCH_SLOTS {
		if !e.shape_out_busy[i] {
			e.shape_out_busy[i] = true
			clear(&e.shape_out[i])
			return &e.shape_out[i], i32(i), true
		}
	}
	return nil, -1, false
}

// shape_borrowed returns the shaped run for text as a pinned
// borrowed slice; release it with shape_release. On a cache miss
// it shapes into engine scratch, stores a copy and borrows the
// stored slice; runs that cannot be cached borrow the scratch.
@(private, require_results)
shape_borrowed_miss :: proc(e: ^Engine, text: string) -> (Shape_Borrow, Error) {
	e.shape_fonts = len(e.fonts)
	out, slot, ok := shape_scratch_acquire(e)
	if !ok {
		return {}, Text_Error.Shape_Failed
	}
	serr := shape_fresh_into(e, text, out)
	if serr != nil {
		e.shape_out_busy[slot] = false
		return {}, serr
	}
	fresh_advance := shape_advance_raw(out[:])
	fresh_width := (fresh_advance + 32) >> 6
	stored, stored_width, stored_advance, id, put_ok := shape_cache_put(e, text, out[:])
	if put_ok {
		e.shape_out_busy[slot] = false
		shape_cache_pin(e, id)
		return Shape_Borrow{
			glyphs = stored,
			width = stored_width,
			advance = stored_advance,
			entry = id,
			scratch = -1,
		}, nil
	}
	return Shape_Borrow{glyphs = out[:], width = fresh_width, advance = fresh_advance, entry = -1, scratch = slot}, nil
}

// shape_borrowed returns the shaped run for text as a pinned
// borrowed slice; release it with shape_release.
@(private, require_results)
shape_borrowed :: proc(e: ^Engine, text: string) -> (Shape_Borrow, Error) {
	e.shape_fonts = len(e.fonts)
	if glyphs, width, advance, id, hit := shape_cache_get(e, text); hit {
		shape_cache_pin(e, id)
		return Shape_Borrow{glyphs = glyphs, width = width, advance = advance, entry = id, scratch = -1}, nil
	}
	return shape_borrowed_miss(e, text)
}

// measure returns the advance of one shaped line in device pixels.
@(require_results)
measure :: proc(e: ^Engine, text: string) -> (width: i32, err: Error) {
	if !e.loaded {
		return 0, Text_Error.Shape_Failed
	}
	e.shape_fonts = len(e.fonts)
	if cached_width, hit := shape_cache_get_width(e, text); hit {
		return cached_width, nil
	}
	b, borrow_err := shape_borrowed_miss(e, text)
	if borrow_err != nil {
		return 0, borrow_err
	}
	width = b.width
	shape_release(e, &b)
	return width, nil
}

// shape_release ends a borrow returned by shape_borrowed.
@(private)
shape_release :: proc(e: ^Engine, b: ^Shape_Borrow) {
	if b.entry >= 0 {
		shape_cache_unpin(e, b.entry)
		b.entry = -1
	}
	if b.scratch >= 0 {
		if b.scratch < SHAPE_SCRATCH_SLOTS {
			e.shape_out_busy[b.scratch] = false
		}
		b.scratch = -1
	}
	b.glyphs = nil
}

// shape is the owning entry point: cache hits are copied into a
// fresh caller-owned dynamic (allocated with allocator);
// misses shape fresh exactly as before and populate the cache.
@(private, require_results)
shape :: proc(e: ^Engine, text: string, allocator := context.temp_allocator) -> (out: [dynamic]Shaped_Glyph, err: Error) {
	e.shape_fonts = len(e.fonts)
	if glyphs, _, _, _, hit := shape_cache_get(e, text); hit {
		out = make([dynamic]Shaped_Glyph, allocator)
		append(&out, ..glyphs) or_return
		return out, nil
	}
	out = make([dynamic]Shaped_Glyph, allocator)
	err = shape_fresh_into(e, text, &out)
	if err == nil {
		_, _, _, _, _ = shape_cache_put(e, text, out[:])
	}
	return out, err
}
