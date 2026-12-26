// Right-to-left and mixed text in a text area. Every line, wrapped or
// not, is drawn on its own, so its caret, selection and hits come from
// the host layout of that line. Left-to-right lines never come here.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// ta_view_w is the text width of an unwrapped area, scrollbar aside.
ta_view_w :: proc(ctx: ^Context, n: ^Node, text: string) -> i32 {
	w := ta_inner_w(ctx, n, text)
	if ta_total_h(ctx, text) > ta_view_h(ctx, n) {
		w -= scale_px(ctx, ctx.theme.scrollbar_w)
	}
	return max(0, w)
}

// ta_line_shift moves an unwrapped right-to-left line wider than the
// area left, so that it shows its start. Every other line gives 0.
ta_line_shift :: proc(ctx: ^Context, n: ^Node, text: string, off: i32, style: Text_Style) -> i32 {
	if ctx.text.caret == nil || ta_wrap_flag(ctx, n) {
		return 0
	}
	start := ta_line_start(text, off)
	// The first test stops at the first letter, so other lines cost no more.
	if !text_is_rtl(text[start:]) {
		return 0
	}
	line := text[start:ta_line_end(text, off)]
	if !text_is_rtl(line) {
		return 0
	}
	return min(0, ta_view_w(ctx, n, text) - field_width(ctx, line, style))
}

// Ta_Span is one drawn line: its bytes and its x inside the area.
Ta_Span :: struct {
	start, end, x: i32,
}

// ta_bidi_span is the drawn line at row, when its screen order needs
// the host layout.
ta_bidi_span :: proc(ctx: ^Context, n: ^Node, text: string, style: Text_Style, opts: Para_Opts, row: i32) -> (Ta_Span, bool) {
	if ctx.text.offset_for_point == nil || ctx.text.caret == nil {
		return {}, false
	}
	if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
		if !text_has_rtl(text) {
			return {}, false
		}
		buf: [MAX_PARA_LINES]Para_Line
		count := para_layout(ctx, text, style, opts, buf[:])
		if count <= 0 || count > len(buf) {
			return {}, false
		}
		l := buf[clamp(int(row), 0, count - 1)]
		return {i32(l.start), i32(l.end), l.x}, true
	}
	start, end := ta_bounds_of_line(text, row)
	if !text_has_rtl(text[start:end]) {
		return {}, false
	}
	return {start, end, ta_line_shift(ctx, n, text, start, style)}, true
}

// ta_wrap_off is the offset at goal x on visual line row.
ta_wrap_off :: proc(ctx: ^Context, n: ^Node, text: string, style: Text_Style, opts: Para_Opts, goal, row, y: i32) -> i32 {
	if span, ok := ta_bidi_span(ctx, n, text, style, opts, row); ok {
		nearest, _ := bidi_hit(ctx, text[span.start:span.end], goal - span.x, style)
		return span.start + nearest
	}
	return para_offset_for_pt(ctx, text, style, opts, goal, y)
}

// ta_visual_key swaps Left and Right on a right-to-left line, so that
// the arrows follow the screen.
ta_visual_key :: proc(text: string, caret: i32, key: Key) -> Key {
	e := key
	if (e.code == .Left || e.code == .Right) && text_is_rtl(text[ta_line_start(text, caret):ta_line_end(text, caret)]) {
		e.code = .Right if key.code == .Left else .Left
	}
	return e
}

// ta_paint_selection_bidi highlights [lo, hi] of one line, which may be
// several pieces on screen. past also marks the line break.
ta_paint_selection_bidi :: proc(ctx: ^Context, line: string, area: canvas.Rect, style: Text_Style, ox, top_y, line_h, lo, hi: i32, past: bool) {
	rects: [16]canvas.Rect
	count, err := ctx.text.selection_rects(ctx.text.ctx, line, style, {}, lo, hi, rects[:])
	if err != nil {
		return
	}
	for r in rects[:min(count, len(rects))] {
		dl.fill_rect(ctx.dl, {area.x + ox + r.x, top_y, r.w, line_h}, ctx.theme.selection)
	}
	if !past {
		return
	}
	// The line ends on the left when it reads right to left.
	x0, x1 := area.x, area.x + ox
	if !text_is_rtl(line) {
		x0, x1 = area.x + ox + field_width(ctx, line, style), area.x + area.w
	}
	if x1 > x0 {
		dl.fill_rect(ctx.dl, {x0, top_y, x1 - x0, line_h}, ctx.theme.selection)
	}
}

// ta_fill_caret paints the caret at x. The start of a right-to-left line
// can sit on the right edge, where it is drawn just inside.
ta_fill_caret :: proc(ctx: ^Context, text: string, area: canvas.Rect, x_in, y, line_h: i32) {
	w := max(1, scale_px(ctx, 1))
	x := x_in
	if x == area.x + area.w && field_bidi(ctx, text) {
		x -= w
	}
	if x >= area.x && x < area.x + area.w {
		dl.fill_rect(ctx.dl, {x, y, w, line_h}, ctx.theme.focus)
	}
}

// ta_paint_ime_line underlines the preedit segment of one display line
// that starts at interior.x (display offsets).
ta_paint_ime_line :: proc(ctx: ^Context, display: string, interior: canvas.Rect, style: Text_Style, line_start: i32, line_end: i32, base: i32, color: canvas.Color) {
	plo: i32 = 0
	if ctx.focus_idx >= 0 {
		ilo, _, _ := ime_range(ctx, &ctx.nodes[ctx.focus_idx])
		plo = ilo
	}
	phi := plo + i32(ctx.ime_len)
	seg_lo := max(plo, line_start)
	seg_hi := min(phi, line_end)
	if seg_lo >= seg_hi {
		return
	}
	line := display[line_start:line_end]
	bidi := field_bidi(ctx, line)
	a := field_x(ctx, line, seg_lo - line_start, style, bidi)
	b := field_x(ctx, line, seg_hi - line_start, style, bidi)
	_, descent, _ := ctx.text.metrics(ctx.text.ctx, style)
	ime_paint_underline(ctx, interior.x + min(a, b), base, descent, abs(b - a), color)
}
