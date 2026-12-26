// Paragraph layout for onaz:ui (U5): word wrap, alignment and
// ellipsis over Text_Iface. When the host supplies the optional
// paragraph procs they win (the playground bridge wires them to
// onaz:gfx/text); otherwise this measure-based fallback wraps
// identically for plain LTR text and keeps the one-line path for
// unwrapped text. Zero allocation: lines go into caller buffers
// or stream one at a time; all widths are device pixels.
package ui

import "onaz:gfx/canvas"

// wrap_measure is the fallback width oracle (host measure proc).
wrap_measure :: proc(ctx: ^Context, text: string, style: Text_Style) -> i32 {
	w, err := measure_w_cached(ctx, text, style)
	if err != nil || w < 0 {
		return 0
	}
	return w
}

para_align_x :: proc(align: Align, max_w: i32, width: i32) -> i32 {
	if max_w <= 0 || width >= max_w {
		return 0
	}
	slack := max_w - width
	switch align {
	case .Center:
		return slack / 2
	case .End:
		return slack
	case .Start, .Stretch:
		return 0
	}
	return 0
}

// Wrap_Scan streams fallback lines without storage. pos is the
// next byte to lay out; seg_end is the current hard segment end
// (its '\n' index, or len(text)); done latches past the last line.
Wrap_Scan :: struct {
	pos:     i32,
	seg_end: i32,
	done:    bool,
}

wrap_scan_init :: proc(sc: ^Wrap_Scan, text: string) {
	sc.pos = 0
	sc.done = false
	sc.seg_end = 0
	for sc.seg_end < i32(len(text)) && text[sc.seg_end] != '\n' {
		sc.seg_end += 1
	}
}

// wrap_scan_more reports whether another raw line follows.
wrap_scan_more :: proc(sc: ^Wrap_Scan, text: string) -> bool {
	if sc.done {
		return false
	}
	if sc.pos > i32(len(text)) {
		return false
	}
	if sc.pos == i32(len(text)) {
		return true // trailing empty line after a final '\n', or empty text
	}
	return sc.pos <= sc.seg_end
}

// wrap_next_line emits the next raw (unclamped, unaligned-width)
// line: greedy word fill inside the hard segment, breaking at the
// last space that fits, else hard-breaking at a cluster boundary.
wrap_next_line :: proc(ctx: ^Context, sc: ^Wrap_Scan, text: string, style: Text_Style, max_w: i32) -> (Para_Line, bool) {
	if !wrap_scan_more(sc, text) {
		return {}, false
	}
	n := i32(len(text))
	if sc.pos == n {
		sc.pos = n + 1
		sc.done = true
		return Para_Line{start = int(n), end = int(n)}, true
	}
	start := sc.pos
	end := sc.seg_end
	next_pos := sc.seg_end + 1 // past the '\n', or len+1 at text end
	hard := true
	if max_w > 0 {
		cur := start
		last_space: i32 = -1
		fit_end := start
		for cur < sc.seg_end {
			nxt := next_boundary(ctx, text, cur)
			if nxt <= cur {
				nxt = cur + 1
			}
			if nxt > sc.seg_end {
				nxt = sc.seg_end
			}
			if text[cur] == ' ' && cur > start {
				last_space = cur
			}
			if wrap_measure(ctx, text[start:nxt], style) > max_w {
				break
			}
			fit_end = nxt
			cur = nxt
		}
		if cur < sc.seg_end {
			hard = false
			if last_space > start {
				end = last_space
				next_pos = last_space + 1
			} else if fit_end > start {
				end = fit_end
				next_pos = fit_end
			} else {
				end = min(sc.seg_end, next_boundary(ctx, text, start))
				if end <= start {
					end = start + 1
				}
				next_pos = end
			}
		}
	}
	line := Para_Line{start = int(start), end = int(end)}
	line.width = wrap_measure(ctx, text[start:end], style)
	line.x = para_align_x(Align.Start, max_w, line.width)
	sc.pos = next_pos
	if hard {
		if sc.seg_end >= n {
			sc.done = true
		} else {
			sc.seg_end = next_pos
			for sc.seg_end < n && text[sc.seg_end] != '\n' {
				sc.seg_end += 1
			}
			if next_pos > n {
				sc.done = true
			}
		}
	}
	return line, true
}

// wrap_trim_ellipsis cuts a line back until content plus the
// ellipsis glyph fits max_w, marking it ellipsized.
wrap_trim_ellipsis :: proc(ctx: ^Context, text: string, style: Text_Style, max_w: i32, line: ^Para_Line) {
	if max_w <= 0 || !line.ellipsized {
		return
	}
	ew := wrap_measure(ctx, "…", style)
	for line.end > line.start && sat_add(line.width, ew) > max_w {
		prev := prev_boundary(ctx, text, i32(line.end))
		if prev <= i32(line.start) || prev >= i32(line.end) {
			break
		}
		line.end = int(prev)
		line.width = wrap_measure(ctx, text[line.start:line.end], style)
	}
}

// para_layout_fallback fills out from the streaming scanner and
// returns the total line count after the max_lines cap.
para_layout_fallback :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, out: []Para_Line) -> int {
	sc: Wrap_Scan
	wrap_scan_init(&sc, text)
	count := 0
	for {
		line, ok := wrap_next_line(ctx, &sc, text, style, opts.max_w)
		if !ok {
			break
		}
		count += 1
		capped := opts.max_lines > 0 && i32(count) >= opts.max_lines
		more := capped && wrap_scan_more(&sc, text)
		if more && opts.ellipsis {
			line.ellipsized = true
			wrap_trim_ellipsis(ctx, text, style, opts.max_w, &line)
		}
		line.x = para_align_x(opts.align, opts.max_w, line.width)
		if count <= len(out) {
			out[count - 1] = line
		}
		if capped {
			break
		}
	}
	return count
}

// para_layout returns the total line count and fills out[0:n].
// A host paragraph proc error falls back to measure wrapping.
para_layout :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, out: []Para_Line) -> int {
	if count, hit := para_cache_get(ctx, text, style, opts, out); hit {
		return count
	}
	if ctx.text.layout != nil {
		n, err := ctx.text.layout(ctx.text.ctx, text, style, opts, out)
		if err == nil && n >= 0 {
			para_cache_put(ctx, text, style, opts, out, n)
			return n
		}
	}
	n := para_layout_fallback(ctx, text, style, opts, out)
	para_cache_put(ctx, text, style, opts, out, n)
	return n
}

// para_count counts lines after the cap without storing them
// beyond this call: it goes through para_layout (and its cache)
// so repeated counts of an unchanged paragraph cost one hash.
para_count :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts) -> int {
	buf: [MAX_PARA_LINES]Para_Line
	return para_layout(ctx, text, style, opts, buf[:])
}

// LINE_SLACK is the spare width for drawing a laid-out line: it can shape a
// pixel wider than its layout, and the engine must not cut it then.
@(private)
LINE_SLACK :: 1

// para_line_height is the uniform line height for a style.
para_line_height :: proc(ctx: ^Context, style: Text_Style) -> i32 {
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	return line_h
}

// para_find_line picks the visual line owning off in a collected
// layout: downstream prefers the later line at a soft break,
// upstream the earlier one. Returns -1 for an empty layout.
para_find_line :: proc(lines: []Para_Line, off: i32, downstream: bool) -> int {
	if len(lines) == 0 {
		return -1
	}
	if downstream {
		best := 0
		for l, i in lines {
			if i32(l.start) <= off {
				best = i
			}
		}
		return best
	}
	for l, i in lines {
		if i32(l.end) >= off {
			return i
		}
	}
	return len(lines) - 1
}

// para_caret_fallback positions the caret from collected lines.
para_caret_fallback :: proc(ctx: ^Context, text: string, style: Text_Style, lines: []Para_Line, off: i32, downstream: bool) -> (x, y, h, line: i32) {
	line_h := para_line_height(ctx, style)
	idx := para_find_line(lines, off, downstream)
	if idx < 0 {
		return 0, 0, line_h, 0
	}
	l := lines[idx]
	off_c := clamp(off, i32(l.start), i32(l.end))
	x = l.x + wrap_measure(ctx, text[l.start:off_c], style)
	return x, i32(idx) * line_h, line_h, i32(idx)
}

// para_caret_pos maps a byte offset to paragraph-relative caret
// geometry (x, y, height, line index). Falls back to streaming
// when the layout exceeds the stack buffer.
para_caret_pos :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, off: i32, downstream: bool) -> (x, y, h, line: i32) {
	if ctx.text.caret != nil {
		cx, cy, ch, cl, err := ctx.text.caret(ctx.text.ctx, text, style, opts, off, downstream)
		if err == nil {
			return cx, cy, ch, cl
		}
	}
	buf: [MAX_PARA_LINES]Para_Line
	n := para_layout(ctx, text, style, opts, buf[:])
	lines := buf[:min(n, len(buf))]
	if n <= len(buf) {
		return para_caret_fallback(ctx, text, style, lines, off, downstream)
	}
	// Streaming: track the same downstream/upstream choice.
	line_h := para_line_height(ctx, style)
	sc: Wrap_Scan
	wrap_scan_init(&sc, text)
	idx: i32 = 0
	best := Para_Line{}
	best_i: i32 = 0
	found := false
	for {
		l, ok := wrap_next_line(ctx, &sc, text, style, opts.max_w)
		if !ok {
			break
		}
		l.x = para_align_x(opts.align, opts.max_w, l.width)
		if downstream {
			if i32(l.start) <= off {
				best, best_i, found = l, idx, true
			}
		} else if !found && i32(l.end) >= off {
			best, best_i, found = l, idx, true
		}
		idx += 1
		if opts.max_lines > 0 && idx >= opts.max_lines {
			break
		}
	}
	if !found {
		return 0, 0, line_h, 0
	}
	off_c := clamp(off, i32(best.start), i32(best.end))
	cx := best.x + wrap_measure(ctx, text[best.start:off_c], style)
	return cx, best_i * line_h, line_h, best_i
}

// para_line_bounds returns the visual line owning off.
para_line_bounds :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, off: i32, downstream: bool) -> (start, end, idx: i32) {
	buf: [MAX_PARA_LINES]Para_Line
	n := para_layout(ctx, text, style, opts, buf[:])
	lines := buf[:min(n, len(buf))]
	if n <= len(buf) {
		i := para_find_line(lines, off, downstream)
		if i < 0 {
			return 0, 0, 0
		}
		return i32(lines[i].start), i32(lines[i].end), i32(i)
	}
	_, _, _, li := para_caret_pos(ctx, text, style, opts, off, downstream)
	// Re-scan to the caret line for its bounds.
	sc: Wrap_Scan
	wrap_scan_init(&sc, text)
	idx = 0
	for {
		l, ok := wrap_next_line(ctx, &sc, text, style, opts.max_w)
		if !ok {
			break
		}
		if idx == li {
			return i32(l.start), i32(l.end), idx
		}
		idx += 1
	}
	return 0, 0, li
}

// para_offset_for_pt maps a paragraph-relative point to the
// nearest caret byte offset on its visual line.
para_offset_for_pt :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, x, y: i32) -> i32 {
	if ctx.text.offset_for_point != nil {
		off, err := ctx.text.offset_for_point(ctx.text.ctx, text, style, opts, x, y)
		if err == nil {
			return clamp(off, 0, i32(len(text)))
		}
	}
	line_h := para_line_height(ctx, style)
	if line_h <= 0 {
		return 0
	}
	buf: [MAX_PARA_LINES]Para_Line
	n := para_layout(ctx, text, style, opts, buf[:])
	lines := buf[:min(n, len(buf))]
	if n > len(buf) {
		// Streaming by line index.
		want := clamp(y / line_h, 0, i32(max(0, n - 1)))
		sc: Wrap_Scan
		wrap_scan_init(&sc, text)
		idx: i32 = 0
		for {
			l, ok := wrap_next_line(ctx, &sc, text, style, opts.max_w)
			if !ok {
				break
			}
			if idx == want {
				return ta_off_for_px(ctx, text, i32(l.start), i32(l.end), x - l.x, style)
			}
			idx += 1
		}
		return i32(len(text))
	}
	li := clamp(y / line_h, 0, i32(max(0, len(lines) - 1)))
	if len(lines) == 0 {
		return 0
	}
	l := lines[li]
	return ta_off_for_px(ctx, text, i32(l.start), i32(l.end), x - l.x, style)
}

// para_selection_rects_fallback intersects [lo, hi] with lines.
para_selection_rects_fallback :: proc(ctx: ^Context, text: string, style: Text_Style, lines: []Para_Line, lo, hi: i32, out: []canvas.Rect) -> int {
	if lo >= hi {
		return 0
	}
	line_h := para_line_height(ctx, style)
	count := 0
	for l, i in lines {
		seg_lo := max(lo, i32(l.start))
		seg_hi := min(hi, i32(l.end))
		spans := hi > i32(l.end) && i32(l.end) >= lo
		if seg_lo >= seg_hi && !spans {
			continue
		}
		x0 := l.x
		if seg_lo > i32(l.start) {
			x0 += wrap_measure(ctx, text[l.start:seg_lo], style)
		}
		x1 := l.x + l.width
		if hi <= i32(l.end) && seg_hi >= seg_lo {
			x1 = l.x + wrap_measure(ctx, text[l.start:seg_hi], style)
		}
		if x1 <= x0 {
			continue
		}
		if count < len(out) {
			out[count] = canvas.Rect{x0, i32(i) * line_h, x1 - x0, line_h}
		}
		count += 1
	}
	return count
}

// para_selection_rects returns one rect per covered line segment,
// paragraph-relative. Count may exceed len(out).
para_selection_rects :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, lo, hi: i32, out: []canvas.Rect) -> int {
	lo_c := clamp(lo, 0, i32(len(text)))
	hi_c := clamp(hi, lo_c, i32(len(text)))
	if ctx.text.selection_rects != nil && lo_c < hi_c {
		n, err := ctx.text.selection_rects(ctx.text.ctx, text, style, opts, lo_c, hi_c, out)
		if err == nil && n >= 0 {
			return n
		}
	}
	buf: [MAX_PARA_LINES]Para_Line
	n := para_layout(ctx, text, style, opts, buf[:])
	return para_selection_rects_fallback(ctx, text, style, buf[:min(n, len(buf))], lo_c, hi_c, out)
}
