#+build !js
// PF2 measurement caches: hits skip the host measure proc,
// edits/styles/theme generations miss, errors are never
// cached, and nil Config storage disables caching entirely
// (the pre-PF2 behaviour). Shared Rig from ui_test.odin.
package ui

import "core:testing"

// counting_measure wraps Fake_Text and counts host calls.
counting_measure :: proc(ctx: rawptr, text: string, style: Text_Style) -> (i32, i32, Error) {
	counter := cast(^int)ctx
	counter^ += 1
	return i32(len(text)) * 6, style.size_px, nil
}

@(test)
test_measure_cache_hits_and_invalidation :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	calls := 0
	r.ctx.text.measure = counting_measure
	r.ctx.text.ctx = &calls
	mcache := make([]Measure_Cache_Entry, MEASURE_CACHE_MAX)
	defer delete(mcache)
	r.ctx.mcache = mcache
	style := Text_Style{size_px = 13}
	w, err := measure_w_cached(&r.ctx, "hello world", style)
	testing.expect(t, err == nil && w == 66 && calls == 1, "first measure calls host")
	w, err = measure_w_cached(&r.ctx, "hello world", style)
	testing.expect(t, err == nil && w == 66 && calls == 1, "repeat measure is a cache hit")
	w, err = measure_w_cached(&r.ctx, "hello", style)
	testing.expect(t, err == nil && w == 30 && calls == 2, "edited text re-measures")
	w, err = measure_w_cached(&r.ctx, "hello", Text_Style{size_px = 20})
	testing.expect(t, err == nil && w == 30 && calls == 3, "style size change re-measures")
	r.ctx.theme_gen += 1
	w, err = measure_w_cached(&r.ctx, "hello", Text_Style{size_px = 20})
	testing.expect(t, err == nil && w == 30 && calls == 4, "theme generation change re-measures")
	r.fake.fail_measure = true
	// The counting wrapper ignores fail_measure (it replaces
	// fake_measure), so drive the error path through a nil
	// measure proc instead: errors must not be cached.
	r.ctx.text.measure = nil
	_, err = measure_w_cached(&r.ctx, "uncached", style)
	testing.expect(t, err != nil, "failing measure reports error")
	r.ctx.text.measure = counting_measure
	w, err = measure_w_cached(&r.ctx, "uncached", style)
	testing.expect(t, err == nil && w == 48 && calls == 5, "measure after error calls host again")
}

@(test)
test_ta_line_widths_cached_edited_line_only :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	calls := 0
	r.ctx.text.measure = counting_measure
	r.ctx.text.ctx = &calls
	mcache := make([]Measure_Cache_Entry, MEASURE_CACHE_MAX)
	defer delete(mcache)
	r.ctx.mcache = mcache
	style := Text_Style{size_px = 13}
	wide, word, err := ta_line_widths(&r.ctx, "alpha beta\ngamma delta", style)
	testing.expect(t, err == nil && wide == 66 && word == 30, "line widths from host measure")
	first := calls
	testing.expect(t, first == 6, "two lines plus four words measured once")
	wide, word, err = ta_line_widths(&r.ctx, "alpha beta\ngamma delta", style)
	testing.expect(t, err == nil && wide == 66 && word == 30 && calls == first, "unchanged text fully cached")
	wide, word, err = ta_line_widths(&r.ctx, "alpha beta\ngamma delta!", style)
	testing.expect(t, err == nil && wide == 72 && word == 36, "edited line widths recomputed")
	testing.expect(t, calls == first + 2, "only the edited line and its new word re-measure")
}

counting_layout_ctx :: struct {
	calls: int,
}

// counting_layout returns two fixed lines a host would lay out.
counting_layout :: proc(ctx: rawptr, text: string, style: Text_Style, opts: Para_Opts, out: []Para_Line) -> (int, Error) {
	c := cast(^counting_layout_ctx)ctx
	c.calls += 1
	_ = style
	if len(out) > 0 {
		out[0] = Para_Line{start = 0, end = int(opts.max_w), width = opts.max_w}
	}
	if len(out) > 1 {
		out[1] = Para_Line{start = int(opts.max_w), end = len(text), width = 10}
	}
	return 2, nil
}

@(test)
test_para_layout_cache :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	lctx := counting_layout_ctx{}
	r.ctx.text.layout = counting_layout
	r.ctx.text.ctx = &lctx
	style := Text_Style{size_px = 13}
	opts := Para_Opts{max_w = 100}
	buf: [4]Para_Line
	n := para_layout(&r.ctx, "abcdefghij", style, opts, buf[:])
	testing.expect(t, n == 2 && lctx.calls == 1, "first layout calls host")
	n = para_layout(&r.ctx, "abcdefghij", style, opts, buf[:])
	testing.expect(t, n == 2 && lctx.calls == 2, "nil para cache storage disables caching")
	pcache := make([]Para_Cache_Entry, PARA_CACHE_MAX)
	defer delete(pcache)
	r.ctx.pcache = pcache
	n = para_layout(&r.ctx, "abcdefghij", style, opts, buf[:])
	testing.expect(t, n == 2 && lctx.calls == 3 && buf[1].end == 10, "cached layout populates on miss")
	n = para_layout(&r.ctx, "abcdefghij", style, opts, buf[:])
	testing.expect(t, n == 2 && lctx.calls == 3 && buf[0].width == 100, "repeat layout is a cache hit")
	opts2 := Para_Opts{max_w = 50}
	n = para_layout(&r.ctx, "abcdefghij", style, opts2, buf[:])
	testing.expect(t, n == 2 && lctx.calls == 4 && buf[0].width == 50, "wrap width change re-lays out")
	n = para_layout(&r.ctx, "abc", style, opts2, buf[:])
	testing.expect(t, n == 2 && lctx.calls == 5 && buf[1].end == 3, "edited text re-lays out")
	n = para_count(&r.ctx, "abc", style, opts2)
	testing.expect(t, n == 2 && lctx.calls == 5, "para_count reuses the cached layout")
}

@(test)
test_measure_cache_storage_lengths :: proc(t: ^testing.T) {
	caps := [8]int{0, 1, 2, 3, 5, 8, 16, 64}
	for cap in caps {
		r := rig_make(t)
		calls := 0
		r.ctx.text.measure = counting_measure
		r.ctx.text.ctx = &calls
		mcache := make([]Measure_Cache_Entry, cap)
		r.ctx.mcache = mcache
		style := Text_Style{size_px = 13}
		texts := [10]string{"aa", "bb", "cc", "dd", "ee", "ff", "gg", "hh", "ii", "jj"}
		for s in texts {
			w, err := measure_w_cached(&r.ctx, s, style)
			testing.expect(t, err == nil && w == i32(len(s)) * 6, "first measure correct")
		}
		first_calls := calls
		testing.expect_value(t, len(r.ctx.mcache), cap)
		for s in texts {
			w, err := measure_w_cached(&r.ctx, s, style)
			testing.expect(t, err == nil && w == i32(len(s)) * 6, "repeat measure correct")
		}
		testing.expect_value(t, len(r.ctx.mcache), cap)
		if cap >= len(texts) {
			testing.expect_value(t, calls, first_calls)
		} else if cap == 0 {
			testing.expect_value(t, calls, first_calls * 2)
		} else {
			testing.expect(t, calls > first_calls && calls <= first_calls * 2, "bounded cache misses stay bounded")
		}
		long_text := "this key is longer than the old inline key limit aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
		long_before := calls
		lw1, lerr1 := measure_w_cached(&r.ctx, long_text, style)
		lw2, lerr2 := measure_w_cached(&r.ctx, long_text, style)
		testing.expect(t, lerr1 == nil && lerr2 == nil && lw1 == i32(len(long_text)) * 6 && lw2 == lw1, "long key measured correctly")
		if cap > 0 {
			testing.expect_value(t, calls - long_before, 1)
		}
		delete(mcache)
		rig_free(r)
	}
}

@(test)
test_measure_cache_equal_hash_checks_bytes :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	calls := 0
	r.ctx.text.measure = counting_measure
	r.ctx.text.ctx = &calls
	mcache := make([]Measure_Cache_Entry, 8)
	defer delete(mcache)
	r.ctx.mcache = mcache
	style := Text_Style{size_px = 13}
	_, err := measure_w_cached(&r.ctx, "hello", style)
	testing.expect(t, err == nil && calls == 1, "first text calls host")
	hello_a, hello_b := text_key128(&r.ctx, "hello")
	world_a, _ := text_key128(&r.ctx, "world")
	found := false
	for &e in mcache {
		if e.valid && e.len_ == 5 && e.hash == hello_a && e.hash2 == hello_b {
			e.hash = world_a
			found = true
		}
	}
	testing.expect(t, found, "stored entry found")
	_, err = measure_w_cached(&r.ctx, "world", style)
	testing.expect(t, err == nil && calls == 2, "one colliding 64-bit half still misses")
	// Paragraph cache uses the same 128-bit key.
	lctx := counting_layout_ctx{}
	r.ctx.text.layout = counting_layout
	r.ctx.text.ctx = &lctx
	pcache := make([]Para_Cache_Entry, PARA_CACHE_MAX)
	defer delete(pcache)
	r.ctx.pcache = pcache
	buf: [4]Para_Line
	opts := Para_Opts{max_w = 100}
	n := para_layout(&r.ctx, "abcde", style, opts, buf[:])
	testing.expect(t, n > 0 && lctx.calls == 1, "paragraph cached")
	a_a, a_b := text_key128(&r.ctx, "abcde")
	v_a, _ := text_key128(&r.ctx, "vwxyz")
	pfound := false
	for &e in pcache {
		if e.valid && e.len_ == 5 && e.hash == a_a && e.hash2 == a_b {
			e.hash = v_a
			pfound = true
		}
	}
	testing.expect(t, pfound, "paragraph entry found")
	n = para_layout(&r.ctx, "vwxyz", style, opts, buf[:])
	testing.expect(t, n > 0 && lctx.calls == 2, "paragraph one colliding half still misses")
}

@(test)
test_measure_cache_lru_eviction :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	calls := 0
	r.ctx.text.measure = counting_measure
	r.ctx.text.ctx = &calls
	mcache := make([]Measure_Cache_Entry, 4)
	defer delete(mcache)
	r.ctx.mcache = mcache
	style := Text_Style{size_px = 13}
	names := [5]string{"aa", "bb", "cc", "dd", "ee"}
	for i in 0 ..< 4 {
		r.ctx.frame_stamp = u32(i + 1)
		_, err := measure_w_cached(&r.ctx, names[i], style)
		testing.expect(t, err == nil, "fill cache")
	}
	r.ctx.frame_stamp = 5
	_, err := measure_w_cached(&r.ctx, names[0], style)
	testing.expect(t, err == nil && calls == 4, "touch oldest entry")
	r.ctx.frame_stamp = 6
	_, err = measure_w_cached(&r.ctx, names[4], style)
	testing.expect(t, err == nil && calls == 5, "insert fifth evicts least recent")
	r.ctx.frame_stamp = 7
	_, err = measure_w_cached(&r.ctx, names[1], style)
	testing.expect(t, err == nil && calls == 6, "evicted entry misses")
	r.ctx.frame_stamp = 8
	_, err = measure_w_cached(&r.ctx, names[0], style)
	testing.expect(t, err == nil && calls == 6, "touched entry stayed cached")
}

@(test)
test_measure_cache_set_lengths :: proc(t: ^testing.T) {
	caps := [6]int{0, 1, 7, 8, 9, 256}
	for cap in caps {
		r := rig_make(t)
		calls := 0
		r.ctx.text.measure = counting_measure
		r.ctx.text.ctx = &calls
		mcache := make([]Measure_Cache_Entry, cap)
		r.ctx.mcache = mcache
		style := Text_Style{size_px = 13}
		before := calls
		w1, err1 := measure_w_cached(&r.ctx, "alpha", style)
		w2, err2 := measure_w_cached(&r.ctx, "alpha", style)
		testing.expect(t, err1 == nil && err2 == nil && w1 == 30 && w2 == 30, "set lookup width correct")
		if cap == 0 {
			testing.expect_value(t, calls - before, 2)
		} else {
			testing.expect_value(t, calls - before, 1)
		}
		// Fill and re-query distinct strings; storage never grows.
		buf: [24][8]u8
		items: [24]string
		for i in 0 ..< len(items) {
			n := 0
			buf[i][n] = 'i'; n += 1
			buf[i][n] = 't'; n += 1
			buf[i][n] = 'e'; n += 1
			buf[i][n] = 'm'; n += 1
			buf[i][n] = u8('0' + (i / 10) % 10); n += 1
			buf[i][n] = u8('0' + i % 10); n += 1
			items[i] = string(buf[i][:n])
		}
		for s in items {
			w, err := measure_w_cached(&r.ctx, s, style)
			testing.expect(t, err == nil && w == i32(len(s)) * 6, "set miss measured")
		}
		mid := calls
		for s in items {
			w, err := measure_w_cached(&r.ctx, s, style)
			testing.expect(t, err == nil && w == i32(len(s)) * 6, "set repeat measured")
		}
		testing.expect_value(t, len(r.ctx.mcache), cap)
		if cap >= len(items) {
			testing.expect(t, calls - mid < len(items), "set lookup keeps some hits")
		}
		delete(mcache)
		rig_free(r)
	}
}

@(test)
test_text_key128_alignment_and_one_byte :: proc(t: ^testing.T) {
	ctx_a: Context
	ctx_b: Context
	key_a1, key_a2 := text_key128(&ctx_a, "seed check")
	key_b1, key_b2 := text_key128(&ctx_b, "seed check")
	testing.expect(t, key_a1 != key_b1 || key_a2 != key_b2, "key is seeded per Context")
	src: [160]u8
	for i in 0 ..< len(src) {
		src[i] = u8((i * 29 + 7) & 0xff)
	}
	lens := [12]int{0, 1, 2, 3, 4, 5, 7, 8, 9, 31, 64, 100}
	for n in lens {
		base_1, base_2 := text_key128(&ctx_a, string(src[:n]))
		unaligned: [160 + 16]u8
		for off in 0 ..< 16 {
			copy(unaligned[off:off + n], src[:n])
			g1, g2 := text_key128(&ctx_a, string(unaligned[off:off + n]))
			testing.expect(t, g1 == base_1 && g2 == base_2, "hash same at every alignment")
		}
	}
	for n in 1 ..< 101 {
		base_buf: [128]u8
		change_buf: [128]u8
		for i in 0 ..< n {
			base_buf[i] = u8((i * 53 + n * 11) & 0xff)
		}
		base_1, base_2 := text_key128(&ctx_a, string(base_buf[:n]))
		for pos in 0 ..< n {
			copy(change_buf[:n], base_buf[:n])
			change_buf[pos] ~= 1
			c1, c2 := text_key128(&ctx_a, string(change_buf[:n]))
			if c1 == base_1 && c2 == base_2 {
				testing.expectf(t, false, "key128 collision at len %d pos %d", n, pos)
				return
			}
		}
	}
	testing.expect(t, true, "key128 differs for every one-byte change up to 100")
}

@(test)
test_para_cache_long_text :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	lctx := counting_layout_ctx{}
	r.ctx.text.layout = counting_layout
	r.ctx.text.ctx = &lctx
	r.ctx.pcache = make([]Para_Cache_Entry, PARA_CACHE_MAX)
	defer delete(r.ctx.pcache)
	style := Text_Style{size_px = 13}
	opts := Para_Opts{max_w = 100}
	out: [4]Para_Line
	for n in ([2]int{1025, 10000}) {
		for &e in r.ctx.pcache {
			e = {}
		}
		lctx.calls = 0
		buf := make([]u8, n, context.allocator)
		for &b in buf {
			b = 'a'
		}
		n1 := para_layout(&r.ctx, string(buf), style, opts, out[:])
		n2 := para_layout(&r.ctx, string(buf), style, opts, out[:])
		testing.expect(t, n1 == 2 && n2 == 2, "long paragraph lines match")
		testing.expect_value(t, lctx.calls, 1)
		delete(buf, context.allocator)
	}
}

@(test)
test_measure_cache_entry_size :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Measure_Cache_Entry) <= 64, "Measure_Cache_Entry fits in one 64-byte cache line")
}
