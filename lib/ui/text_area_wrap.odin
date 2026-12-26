// Soft-wrap halves of the text area (U5): visual-line
// geometry, vertical motion and wrapped painting. The hard-
// line core stays in text_area.odin; these procs branch in
// only when the wrap flag is on.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
// ---- soft-wrap geometry (wrap flag in the value field) ----

// ta_wrap_flag reads the effective wrap flag: staged while a
// build/layout runs, committed in dispatch and paint.
ta_wrap_flag :: proc(ctx: ^Context, n: ^Node) -> bool {
	return n.s_value if ctx.in_frame else n.c_value
}

// ta_move_vertical_wrap moves over visual lines: the goal x is
// the paragraph-relative caret x, restored on the target line.
ta_move_vertical_wrap :: proc(ctx: ^Context, n: ^Node, text: string, style: Text_Style, dir: i32, shift: bool) {
	opts := ta_para_opts(ctx, n, text)
	_, _, _, cur_line := para_caret_pos(ctx, text, style, opts, n.caret, true)
	cx, _ := ta_caret_pos_wrap(ctx, text, style, opts, n.caret, ta_line_h(ctx))
	goal := n.c_gap_x
	if n.c_gap_y != 1 {
		goal = cx
	}
	n.c_gap_x = goal
	n.c_gap_y = 1
	line_h := para_line_height(ctx, style)
	count := para_count(ctx, text, style, opts)
	target := clamp(cur_line + dir, 0, max(0, i32(count) - 1))
	if target == cur_line {
		if dir < 0 {
			n.caret = 0
		} else {
			n.caret = i32(len(text))
		}
		n.c_gap_y = 0
		if !shift {
			n.anchor = n.caret
		}
	} else {
		ty := target * line_h + line_h / 2
		n.caret = ta_wrap_off(ctx, n, text, style, opts, goal, target, ty)
		if !shift {
			n.anchor = n.caret
		}
	}
	ta_ensure_caret_visible(ctx, n)
}

// ta_caret_pos_wrap is the caret position in a wrapped area, whose
// lines are line_h apart and not one glyph height as in a paragraph.
ta_caret_pos_wrap :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, off: i32, line_h: i32) -> (x, y: i32) {
	cx, _, _, line := para_caret_pos(ctx, text, style, opts, off, true)
	// Each line is drawn on its own, so mixed text is placed by that line.
	if field_bidi(ctx, text) {
		buf: [MAX_PARA_LINES]Para_Line
		if count := para_layout(ctx, text, style, opts, buf[:]); int(line) < min(count, len(buf)) {
			l := buf[line]
			sub := text[l.start:l.end]
			cx = l.x + field_x(ctx, sub, clamp(off - i32(l.start), 0, i32(len(sub))), style, field_bidi(ctx, sub))
		}
	}
	return cx, sat_i32(i64(line) * i64(line_h))
}

// ta_paint_lines_wrap draws visual lines of a wrapped area. The
// interior width already excludes the scrollbar lane.
ta_paint_lines_wrap :: proc(ctx: ^Context, n: ^Node, display: string, focused: bool, interior: canvas.Rect, style: Text_Style, ascent: i32, line_h: i32, color: canvas.Color) -> Error {
	scroll := ta_eff_scroll(ctx, n)
	// Display coordinates (composed preedit range while IME
	// is active; display is composed then).
	lo, hi := ime_disp_sel(ctx, n)
	caret_off := ime_disp_caret(ctx, n)
	opts := Para_Opts{max_w = interior.w, align = .Start}
	buf: [MAX_PARA_LINES]Para_Line
	count := para_layout(ctx, display, style, opts, buf[:])
	lines := buf[:min(count, len(buf))]
	var_err: Error = nil
	for l, i in lines {
		top := sat_i32(i64(i) * i64(line_h) - i64(scroll))
		if line_h <= 0 || top + line_h <= 0 || top >= interior.h {
			continue
		}
		top_y := interior.y + top
		// A line broken inside a word shares its end offset with the
		// start of the next line, where such a selection begins.
		starts_below := i + 1 < len(lines) && lo >= i32(lines[i + 1].start)
		if focused && len(display) > 0 && !starts_below {
			ta_paint_selection_line(ctx, display, interior, style, i32(l.start), i32(l.end), top_y, line_h, lo, hi, l.x)
		}
		if e := draw_text(ctx, interior.x + l.x, top_y + ascent, display[l.start:l.end], style, color, interior.w - l.x + LINE_SLACK); e != nil && var_err == nil {
			var_err = e
		}
		if _, _, ime_on := ime_range(ctx, n); ime_on {
			ta_paint_ime_line(ctx, display, {interior.x + l.x, interior.y, interior.w, interior.h}, style, i32(l.start), i32(l.end), top_y + ascent, color)
		}
	}
	if focused && len(display) > 0 {
		cx, cy := ta_caret_pos_wrap(ctx, display, style, opts, caret_off, line_h)
		top := sat_i32(i64(cy) - i64(scroll))
		if line_h > 0 && top + line_h > 0 && top < interior.h {
			ta_fill_caret(ctx, display, interior, interior.x + cx, interior.y + top, line_h)
		}
	}
	return var_err
}

// ta_inner_w is the text width inside the padding at the last
// committed rect, minus the scrollbar lane when content
// overflows the view (one refinement pass over the count).
ta_inner_w :: proc(ctx: ^Context, n: ^Node, text: string) -> i32 {
	pad := cpad_px(ctx, n)
	w := max(0, sat_i32(i64(n.c_rect.w) - 2 * i64(pad)))
	if !ta_wrap_flag(ctx, n) || w <= 0 || !rect_area(n.c_rect) {
		return w
	}
	style := text_style(ctx, false)
	count := para_count(ctx, text, style, Para_Opts{max_w = w})
	view := ta_view_h(ctx, n)
	if sat_i32(i64(count) * i64(ta_line_h(ctx))) > view {
		lane := scale_px(ctx, ctx.theme.scrollbar_w)
		if lane > 0 && lane < w {
			w -= lane
		}
	}
	return w
}

ta_para_opts :: proc(ctx: ^Context, n: ^Node, text: string) -> Para_Opts {
	return Para_Opts{max_w = ta_inner_w(ctx, n, text), align = .Start}
}

// ta_total_h_for is the full content height: visual lines when
// wrapping, hard lines otherwise.
ta_total_h_for :: proc(ctx: ^Context, n: ^Node, text: string, wrap: bool) -> i32 {
	if wrap && rect_area(n.c_rect) {
		style := text_style(ctx, false)
		count := para_count(ctx, text, style, ta_para_opts(ctx, n, text))
		return sat_i32(i64(count) * i64(ta_line_h(ctx)))
	}
	return ta_total_h(ctx, text)
}

ta_paint_border :: proc(ctx: ^Context, n: ^Node, focused: bool) {
	rect := n.c_rect
	paint_field_border(ctx, n, rect, scale_px(ctx, ctx.theme.radius), focused)
}

// ta_paint_selection_line highlights [lo,hi] on one line that starts
// ox into the area; a selection continuing past the line end extends to
// the interior's right edge.
ta_paint_selection_line :: proc(ctx: ^Context, text: string, interior: canvas.Rect, style: Text_Style, line_start: i32, line_end: i32, top_y: i32, line_h: i32, lo: i32, hi: i32, ox: i32 = 0) {
	if lo == hi || lo > line_end || hi < line_start {
		return
	}
	seg_lo := max(lo, line_start)
	seg_hi := min(hi, line_end)
	if seg_lo >= seg_hi && hi <= line_end {
		return
	}
	if field_bidi(ctx, text[line_start:line_end]) && ctx.text.selection_rects != nil {
		ta_paint_selection_bidi(ctx, text[line_start:line_end], interior, style, ox, top_y, line_h, seg_lo - line_start, seg_hi - line_start, hi > line_end)
		return
	}
	x0 := interior.x + ox
	if seg_lo > line_start {
		w, err := measure_w_cached(ctx, text[line_start:seg_lo], style)
		if err != nil {
			return
		}
		x0 += w
	}
	x1 := interior.x + interior.w
	if hi <= line_end {
		w, err := measure_w_cached(ctx, text[line_start:seg_hi], style)
		if err != nil {
			return
		}
		x1 = interior.x + ox + w
	}
	if x1 > x0 {
		dl.fill_rect(ctx.dl, {x0, top_y, x1 - x0, line_h}, ctx.theme.selection)
	}
}
