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
