#+build linux
// PF2 shaped-run cache tests: hits reuse engine-owned storage,
// fresh shaping matches cached results, byte equality rejects hash
// collisions, budget stays under 512 KiB, repeated and new lines
// allocate nothing after warm-up, and unload frees everything.
#+private
package text

import "core:fmt"
import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"

@(test)
test_shape_cache_borrowed_hit :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	b1, err1 := shape_borrowed(&e, "cached line")
	g1 := b1.glyphs
	testing.expect(t, err1 == nil && len(g1) > 0, "first shaping succeeds")
	if err1 != nil || len(g1) == 0 {
		shape_release(&e, &b1)
		return
	}
	defer shape_release(&e, &b1)
	b2, err2 := shape_borrowed(&e, "cached line")
	g2 := b2.glyphs
	defer shape_release(&e, &b2)
	testing.expect(t, err2 == nil && len(g2) == len(g1), "second shaping succeeds")
	testing.expect(t, rawptr(&g2[0]) == rawptr(&g1[0]), "second shaping is the cached slice")
	// The owning entry point copies: equal glyphs, other storage.
	owned, err3 := shape(&e, "cached line")
	defer delete(owned)
	testing.expect(t, err3 == nil && len(owned) == len(g1), "owning shape copies the cache hit")
	if err3 == nil && len(owned) > 0 {
		testing.expect(t, rawptr(&owned[0]) != rawptr(&g1[0]), "owning shape is independent storage")
		testing.expect_value(t, owned[0].advance, g1[0].advance)
	}
	// Different text and different size miss the cache.
	b3, err4 := shape_borrowed(&e, "other line")
	testing.expect(t, err4 == nil && len(b3.glyphs) > 0, "different text shapes fresh")
	shape_release(&e, &b3)
	w1, merr1 := measure(&e, "cached line")
	w2, merr2 := measure(&e, "cached line")
	testing.expect(t, merr1 == nil && merr2 == nil && w1 == w2 && w1 > 0, "measure stable across cache hits")
	testing.expect_value(t, set_pixel_size(&e, 24), nil)
	b4, err5 := shape_borrowed(&e, "cached line")
	testing.expect(t, err5 == nil && len(b4.glyphs) == len(g1), "resized shaping succeeds")
	if err5 == nil && len(b4.glyphs) > 0 {
		testing.expect(t, rawptr(&b4.glyphs[0]) != rawptr(&g1[0]), "pixel size change re-shapes")
	}
	shape_release(&e, &b4)
	// Paragraph shaping cache: identical clusters/advances on
	// the second layout_paragraph of the same text.
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	cl1, ad1, _, serr1 := shape_paragraph(&e, "wrap me please wrap me", context.temp_allocator)
	testing.expect(t, serr1 == nil && len(cl1) > 0, "paragraph shaping succeeds")
	if serr1 != nil {
		return
	}
	defer delete(cl1, context.temp_allocator)
	defer delete(ad1, context.temp_allocator)
	cl2, ad2, _, serr2 := shape_paragraph(&e, "wrap me please wrap me", context.temp_allocator)
	testing.expect(t, serr2 == nil && len(cl2) == len(cl1) && len(ad2) == len(ad1), "paragraph cache hit shape matches")
	if serr2 != nil {
		return
	}
	defer delete(cl2, context.temp_allocator)
	defer delete(ad2, context.temp_allocator)
	same := len(cl2) == len(cl1)
	for i in 0..<len(cl1) {
		if serr2 == nil && (cl2[i] != cl1[i] || ad2[i] != ad1[i]) {
			same = false
		}
	}
	testing.expect(t, same, "paragraph cache copies are identical")
}

// expect_glyphs_match shapes text fresh on e and compares it to got.
@(private)
expect_glyphs_match :: proc(t: ^testing.T, e: ^Engine, got: []Shaped_Glyph, text: string, what: string) {
	fresh := make([dynamic]Shaped_Glyph, context.allocator)
	defer delete(fresh)
	ferr := shape_fresh_into(e, text, &fresh)
	testing.expect(t, ferr == nil, what)
	if ferr != nil {
		return
	}
	testing.expect_value(t, len(got), len(fresh))
	if len(got) != len(fresh) {
		return
	}
	for i in 0..<len(got) {
		if got[i] != fresh[i] {
			testing.expect(t, false, what)
			return
		}
	}
	testing.expect(t, true, what)
}

// test_rand64 is a deterministic xorshift generator for tests.
test_rand64 :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(test)
test_shape_cache_random_matches_fresh :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	const_n := 260
	const_stride := 160
	arena := make([]u8, const_n * const_stride, context.allocator)
	defer delete(arena, context.allocator)
	texts: [dynamic]string
	defer delete(texts)
	formats := [5]string{
		"Line %d: the quick brown fox jumps over the lazy dog and keeps running",
		"বাংলা লেখা %d: দ্রুত বাদামী শিয়াল লাফিয়ে যায়",
		"سطر عربي %d: الثعلب البني السريع يقفز فوق الكلب",
		"mix %d  spaces   and\ttabs\x01controls   end",
		"numbers %d 0123456789 9876543210 55555 00000 11111",
	}
	for i in 0..<const_n {
		f := formats[i % len(formats)]
		s := fmt.bprintf(arena[i * const_stride:(i + 1) * const_stride], f, i * 37 + 3)
		append(&texts, s)
	}
	specials := [6]string{"", " ", "   \t  ", "\xff\xfe\xfd", "a\x00b", "…"}
	for s in specials {
		append(&texts, s)
	}
	sizes := [2]i32{13, 21}
	state := u64(0x9e3779b97f4a7c15)
	cur_px: i32 = 13
	testing.expect_value(t, set_pixel_size(&e, cur_px), nil)
	for iter in 0..<900 {
		ti := int(test_rand64(&state) % u64(len(texts)))
		text := texts[ti]
		px := sizes[int(test_rand64(&state) % u64(len(sizes)))]
		if px != cur_px {
			testing.expect_value(t, set_pixel_size(&e, px), nil)
			cur_px = px
		}
		b, berr := shape_borrowed(&e, text)
		testing.expect(t, berr == nil, "cached shape succeeds")
		if berr != nil {
			shape_release(&e, &b)
			return
		}
		expect_glyphs_match(t, &e, b.glyphs, text, "cached glyphs match fresh shaping")
		fresh := make([dynamic]Shaped_Glyph, context.allocator)
		ferr := shape_fresh_into(&e, text, &fresh)
		testing.expect(t, ferr == nil, "fresh shape succeeds")
		if ferr == nil {
			fw := (shape_advance_raw(fresh[:]) + 32) >> 6
			testing.expect_value(t, b.width, fw)
		}
		delete(fresh)
		shape_release(&e, &b)
		if iter % 11 == 0 {
			mw, merr := measure(&e, text)
			testing.expect(t, merr == nil, "measure succeeds")
			if merr == nil {
				fw := i32(0)
				fresh2 := make([dynamic]Shaped_Glyph, context.allocator)
				if shape_fresh_into(&e, text, &fresh2) == nil {
					fw = (shape_advance_raw(fresh2[:]) + 32) >> 6
				}
				delete(fresh2)
				testing.expect_value(t, mw, fw)
			}
		}
		testing.expect(t, shape_cache_bytes(&e.shape_cache) <= SHAPE_CACHE_BUDGET, "cache stays in budget")
	}
	testing.expect(t, e.shape_cache.count > 0, "cache was populated")
}

@(test)
test_shape_cache_equal_hash_text_bytes :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 18), nil)
	a_text := "iiii"
	b_text := "WWWW"
	_, _, _, id, hit := shape_cache_get(&e, a_text)
	if !hit {
		ba, berr := shape_borrowed(&e, a_text)
		testing.expect(t, berr == nil, "first text caches")
		shape_release(&e, &ba)
		_, _, _, id, hit = shape_cache_get(&e, a_text)
	}
	testing.expect(t, hit, "first text is cached")
	if !hit {
		return
	}
	en := shape_entry_at(&e.shape_cache, id)
	en.hash = shape_hash64(b_text)
	_, _, _, _, forged := shape_cache_get(&e, b_text)
	testing.expect(t, !forged, "equal hash and length alone does not hit")
	bb, berr := shape_borrowed(&e, b_text)
	testing.expect(t, berr == nil, "second text shapes")
	expect_glyphs_match(t, &e, bb.glyphs, b_text, "equal-hash text draws its own glyphs")
	shape_release(&e, &bb)
	w, werr := measure(&e, b_text)
	testing.expect(t, werr == nil && w > 0, "second text measures")
	_ = w
}

@(test)
test_shape_cache_ellipsis_while_full :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	arena := make([]u8, 400 * 128, context.allocator)
	defer delete(arena, context.allocator)
	fill_fmt := "%04d aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	for i in 0..<400 {
		s := fmt.bprintf(arena[i * 128:(i + 1) * 128], fill_fmt, i)
		_, merr := measure(&e, s)
		if merr != nil {
			testing.expect(t, false, "fill measure succeeds")
			return
		}
	}
	testing.expect(t, shape_cache_bytes(&e.shape_cache) <= SHAPE_CACHE_BUDGET, "full cache within budget")
	line := "The quick brown fox jumps over the lazy dog again and again"
	lb, lerr := shape_borrowed(&e, line)
	testing.expect(t, lerr == nil, "long line borrow succeeds")
	if lerr != nil {
		return
	}
	eb, eerr := shape_borrowed(&e, "…")
	testing.expect(t, eerr == nil, "ellipsis borrow succeeds")
	if eerr != nil {
		shape_release(&e, &lb)
		return
	}
	expect_glyphs_match(t, &e, lb.glyphs, line, "line glyphs stay valid while ellipsis inserted")
	expect_glyphs_match(t, &e, eb.glyphs, "…", "ellipsis glyphs are valid")
	shape_release(&e, &eb)
	shape_release(&e, &lb)
	pixels: [128 * 32]u32
	cv := canvas.canvas_make(pixels[:], 128, 32, 128)
	dw, derr := draw(&e, &cv, 0, 20, line, canvas.rgba(255, 255, 255, 255), 60)
	testing.expect(t, derr == nil && dw > 0 && dw <= 60, "ellipsized draw while cache full")
	// Lines over 1024 glyphs are not cached but still draw correctly.
	long_buf: [1200]u8
	for &b in long_buf {
		b = 'a'
	}
	long_text := string(long_buf[:])
	before_count := e.shape_cache.count
	bl, blerr := shape_borrowed(&e, long_text)
	testing.expect(t, blerr == nil && len(bl.glyphs) >= 1024, "overlong line borrows")
	testing.expect_value(t, e.shape_cache.count, before_count)
	expect_glyphs_match(t, &e, bl.glyphs, long_text, "overlong line glyphs match fresh")
	shape_release(&e, &bl)
	canvas.clear(&cv, canvas.Color(0))
	lw, lwerr := draw(&e, &cv, 0, 20, long_text, canvas.rgba(255, 255, 255, 255), 50)
	testing.expect(t, lwerr == nil && lw > 0 && lw <= 50, "overlong line draws with ellipsis")
	_, lmerr := measure(&e, long_text)
	testing.expect(t, lmerr == nil, "overlong line measures")
}

@(test)
test_shape_cache_budget_and_unload :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	e: Engine
	err := load(&e, tracked)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	// A few lines use only a few KiB of cache heap.
	base_bytes := track.current_memory_allocated
	_, _ = measure(&e, "one")
	_, _ = measure(&e, "two")
	few := track.current_memory_allocated - base_bytes
	testing.expect(t, few < 32 * 1024, "few lines use few KiB")
	arena := make([]u8, 800 * 128, context.allocator)
	defer delete(arena, context.allocator)
	for i in 0..<800 {
		s := fmt.bprintf(arena[i * 128:(i + 1) * 128], "budget line %04d with some words to shape", i)
		_, merr := measure(&e, s)
		if merr != nil {
			testing.expect(t, false, "budget measure succeeds")
			return
		}
		testing.expect(t, shape_cache_bytes(&e.shape_cache) <= SHAPE_CACHE_BUDGET, "budget respected")
	}
	delta := track.current_memory_allocated - base_bytes
	testing.expect(t, delta <= SHAPE_CACHE_BUDGET, "heap growth stays within 512 KiB")
	// Paragraph cache and all scratch storage are freed by unload.
	cl, ad, _, perr := shape_paragraph(&e, "wrap this paragraph please", context.temp_allocator)
	testing.expect(t, perr == nil, "paragraph shapes")
	if perr == nil {
		delete(cl, context.temp_allocator)
		delete(ad, context.temp_allocator)
	}
	unload(&e)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect(t, !e.loaded, "engine reset")
}

@(test)
test_shape_cache_zero_allocs_after_warmup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	e: Engine
	err := load(&e, tracked)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	// Screen of 1000 seen lines.
	const_seen :: 1000
	seen_buf := make([]u8, const_seen * 16, context.allocator)
	defer delete(seen_buf, context.allocator)
	seen: [const_seen]string
	for i in 0..<const_seen {
		seen[i] = fmt.bprintf(seen_buf[i * 16:(i + 1) * 16], "Item %d", i)
	}
	pixels: [64 * 32]u32
	cv := canvas.canvas_make(pixels[:], 64, 32, 64)
	white := canvas.rgba(255, 255, 255, 255)
	for s in seen {
		_, _ = measure(&e, s)
		_, _ = draw(&e, &cv, 0, 16, s, white, 1000)
	}
	testing.expect_value(t, e.shape_cache.count, const_seen)
	a0 := track.total_allocation_count
	b0 := track.total_memory_allocated
	for _ in 0..<2 {
		for s in seen {
			_, _ = measure(&e, s)
			_, _ = draw(&e, &cv, 0, 16, s, white, 1000)
		}
	}
	testing.expect_value(t, track.total_allocation_count, a0)
	testing.expect_value(t, track.total_memory_allocated, b0)
	// Fill the cache past its budget so later new lines recycle space.
	warm_buf := make([]u8, 320 * 128, context.allocator)
	defer delete(warm_buf, context.allocator)
	warm_fmt := "%04d aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	for i in 0..<320 {
		s := fmt.bprintf(warm_buf[i * 128:(i + 1) * 128], warm_fmt, i)
		_, _ = measure(&e, s)
	}
	_, _ = draw(&e, &cv, 0, 16, "bbbb 0123456789", white, 1000)
	new_buf := make([]u8, 120 * 32, context.allocator)
	defer delete(new_buf, context.allocator)
	new_lines: [120]string
	for i in 0..<120 {
		new_lines[i] = fmt.bprintf(new_buf[i * 32:(i + 1) * 32], "bbbb %04d", i)
	}
	testing.expect(t, shape_cache_bytes(&e.shape_cache) <= SHAPE_CACHE_BUDGET, "cache full in budget")
	a1 := track.total_allocation_count
	b1 := track.total_memory_allocated
	for s in new_lines {
		_, _ = measure(&e, s)
		_, _ = draw(&e, &cv, 0, 16, s, white, 1000)
	}
	testing.expect_value(t, track.total_allocation_count, a1)
	testing.expect_value(t, track.total_memory_allocated, b1)
}

@(test)
test_shape_hash_alignment_and_one_byte :: proc(t: ^testing.T) {
	src: [160]u8
	for i in 0 ..< len(src) {
		src[i] = u8((i * 37 + 11) & 0xff)
	}
	lens := [16]int{0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 64, 100, 129}
	for n in lens {
		base := shape_hash64(string(src[:n]))
		unaligned: [160 + 16]u8
		for off in 0 ..< 16 {
			copy(unaligned[off:off + n], src[:n])
			got := shape_hash64(string(unaligned[off:off + n]))
			testing.expect_value(t, got, base)
		}
	}
	for n in 1 ..< 101 {
		base_buf: [128]u8
		change_buf: [128]u8
		for i in 0 ..< n {
			base_buf[i] = u8((i * 53 + n * 7) & 0xff)
		}
		base := shape_hash64(string(base_buf[:n]))
		for pos in 0 ..< n {
			copy(change_buf[:n], base_buf[:n])
			change_buf[pos] ~= 1
			changed := shape_hash64(string(change_buf[:n]))
			if changed == base {
				testing.expectf(t, false, "hash collision at len %d pos %d", n, pos)
				return
			}
		}
	}
	testing.expect(t, true, "hash differs for every one-byte change up to 100")
}

@(test)
test_para_shape_cache_long_text :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	clusters := [2]Cluster{
		{0, 1, Script_Id(1), 0, Font_Id(0)},
		{1, 2, Script_Id(1), 0, Font_Id(0)},
	}
	advances := [2]i32{10, 20}
	pm := Paragraph_Metrics{ascent = 8, descent = 2, line_height = 10}
	for n in ([2]int{1025, 10000}) {
		buf := make([]u8, n, context.allocator)
		for &b in buf {
			b = 'a'
		}
		text := string(buf)
		para_shape_cache_put(&e, text, clusters[:], advances[:], pm)
		cl, ad, got_pm, hit := para_shape_cache_get(&e, text, context.allocator)
		testing.expect(t, hit && len(cl) == 2 && len(ad) == 2 && got_pm.line_height == 10, "long paragraph cached")
		if hit {
			testing.expect(t, cl[1].end == 2 && ad[1] == 20, "long paragraph copies match")
			delete(cl, context.allocator)
			delete(ad, context.allocator)
		}
		// A differing byte at the tail must not hit.
		buf[n - 1] = 'b'
		_, _, _, miss := para_shape_cache_get(&e, string(buf), context.allocator)
		testing.expect(t, !miss, "long paragraph bytes compared")
		delete(buf, context.allocator)
	}
}

@(test)
test_ellipsis_pinned_until_released :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	// Fill the cache so evictions happen while the ellipsis is used.
	arena := make([]u8, 500 * 128, context.allocator)
	defer delete(arena, context.allocator)
	for i in 0 ..< 500 {
		s := fmt.bprintf(arena[i * 128:(i + 1) * 128], "%04d aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", i)
		_, _ = measure(&e, s)
	}
	eb, eerr := shape_borrowed(&e, "…")
	testing.expect(t, eerr == nil && eb.entry >= 0, "ellipsis cached borrow")
	if eerr != nil || eb.entry < 0 {
		shape_release(&e, &eb)
		return
	}
	en := shape_entry_at(&e.shape_cache, eb.entry)
	testing.expect_value(t, en.pins, u16(1))
	// Churn other entries through the full cache while keeping the ellipsis borrowed.
	for i in 0 ..< 300 {
		s := fmt.bprintf(arena[i * 128:(i + 1) * 128], "churn %04d bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", i)
		_, _ = measure(&e, s)
	}
	testing.expect(t, shape_entry_at(&e.shape_cache, eb.entry) == en && en.pins == 1, "borrowed ellipsis stays pinned")
	expect_glyphs_match(t, &e, eb.glyphs, "…", "pinned ellipsis glyphs stay valid")
	shape_release(&e, &eb)
	testing.expect_value(t, en.pins, u16(0))
	// Drawing an ellipsized line releases all borrows afterwards.
	pixels: [128 * 32]u32
	cv := canvas.canvas_make(pixels[:], 128, 32, 128)
	_, derr := draw(&e, &cv, 0, 20, "The quick brown fox jumps over the lazy dog", canvas.rgba(255, 255, 255, 255), 60)
	testing.expect(t, derr == nil, "ellipsized draw succeeds")
	for ci in 0 ..< int(e.shape_cache.entry_chunk_count) {
		for &cand in e.shape_cache.entry_chunks[ci] {
			if cand.pins != 0 {
				testing.expect_value(t, cand.pins, u16(0))
				return
			}
		}
	}
	testing.expect(t, true, "no pins remain after draw")
}

@(test)
test_shape_cache_struct_sizes :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(Shaped_Glyph), 24)
	testing.expect_value(t, size_of(Shape_Cache_Entry), 48)
}

@(test)
test_shape_cache_1500_short_then_1000_glyph :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	const_short :: 1500
	short_buf := make([]u8, const_short * 16, context.allocator)
	defer delete(short_buf, context.allocator)
	for i in 0 ..< const_short {
		s := fmt.bprintf(short_buf[i * 16:(i + 1) * 16], "s%04d abc", i)
		_, merr := measure(&e, s)
		if merr != nil {
			testing.expect(t, false, "short line measure succeeds")
			return
		}
	}
	testing.expect(t, shape_cache_bytes(&e.shape_cache) <= SHAPE_CACHE_BUDGET, "short fill stays in budget")
	long_buf: [1000]u8
	for &b in long_buf {
		b = 'a'
	}
	long_text := string(long_buf[:])
	bl, berr := shape_borrowed(&e, long_text)
	testing.expect(t, berr == nil, "1000-glyph insert succeeds")
	if berr != nil {
		return
	}
	defer shape_release(&e, &bl)
	testing.expect(t, len(bl.glyphs) == 1000, "1000 glyphs returned")
	testing.expect(t, bl.entry >= 0, "1000-glyph run was cached")
	testing.expect(t, shape_cache_bytes(&e.shape_cache) <= SHAPE_CACHE_BUDGET, "post-insert cache stays in budget")
	expect_glyphs_match(t, &e, bl.glyphs, long_text, "1000-glyph cached slice matches fresh shaping")
}
