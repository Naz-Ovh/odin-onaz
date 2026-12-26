// Multi-line text area: explicit '\n' lines, vertical scrolling
// with a slim scrollbar, full keyboard/pointer editing (see
// text_edit.odin for the single-line core reused here). Zero
// allocation: every cursor/line scan runs on stack values only.
// Node storage reuses kind-scoped fields to keep Node small:
// rows=c_cols/s_cols, goal-column px=c_gap_x/s_gap_x with its
// valid flag in c_gap_y/s_gap_y, scroll offset=scroll_y, and
// the edit buffer fields shared with text_field.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// Text_Area_Opts for text_area. rows <= 0 defaults to 4 visible
// lines. wrap enables soft word wrap at the interior width:
// Up/Down, Home/End and pointer hits then move over visual
// (wrapped) lines; unwrapped areas keep hard-line behaviour.
Text_Area_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	required: bool,
	placeholder: string,
	rows:        i32,
	wrap:        bool,
	read_only:   bool,
	invalid:     bool,
	disabled:    bool,
	hidden:      bool,
	name:        string,
	grow:        i32,
	align:       Align,
}

ta_norm_rows :: proc(rows: i32) -> i32 {
	if rows <= 0 {
		return 4
	}
	return rows
}

// ta_line_h is the line advance of a text area.
ta_line_h :: proc(ctx: ^Context) -> i32 {
	style := text_style(ctx, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	return max(line_h, scale_px(ctx, TEXT_AREA_LINE_H))
}

// ta_pad_y is the space above and below the text, border included;
// an explicit node pad (logical px, -1 = unset) gives half of it.
ta_pad_y :: proc(ctx: ^Context, pad: i32) -> i32 {
	if pad >= 0 {
		return max(1, scale_px(ctx, pad) / 2)
	}
	return scale_px(ctx, TEXT_AREA_PAD_Y + BORDER_W)
}

// ---- line model: lines split on '\n' (the byte belongs to the
// line it ends, offsets after it start the next line) ----

ta_count_lines :: proc(text: string) -> i32 {
	n: i32 = 1
	for i in 0..<len(text) {
		if text[i] == '\n' {
			n += 1
		}
	}
	return n
}

ta_line_index :: proc(text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	n: i32 = 0
	for i in 0..<int(off) {
		if text[i] == '\n' {
			n += 1
		}
	}
	return n
}

ta_line_start :: proc(text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	for off > 0 && text[off-1] != '\n' {
		off -= 1
	}
	return off
}

ta_line_end :: proc(text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	for off < i32(len(text)) && text[off] != '\n' {
		off += 1
	}
	return off
}

ta_bounds_of_line :: proc(text: string, line_in: i32) -> (start: i32, end: i32) {
	line := clamp(line_in, 0, max(0, ta_count_lines(text)-1))
	start = 0
	for _ in 0..<line {
		for start < i32(len(text)) && text[start] != '\n' {
			start += 1
		}
		start += 1 // step over the '\n' (or past the end)
	}
	if start > i32(len(text)) {
		start = i32(len(text))
	}
	end = ta_line_end(text, start)
	return
}

// ta_col_px measures the pixel column of off within its line.
ta_col_px :: proc(ctx: ^Context, text: string, off: i32, style: Text_Style) -> i32 {
	ls := ta_line_start(text, off)
	off_c := clamp(off, ls, ta_line_end(text, off))
	w, err := measure_w_cached(ctx, text[ls:off_c], style)
	if err != nil {
		return 0
	}
	return w
}

// ta_off_for_px returns the absolute offset in [start,end] whose
// measured width is closest to target_px (nearest boundary,
// ties keep the earlier offset, matching caret_from_x).
ta_off_for_px :: proc(ctx: ^Context, text: string, start: i32, end: i32, target_px: i32, style: Text_Style) -> i32 {
	best := start
	best_d: i32 = -1
	pos := start
	for {
		w, _, err := ctx.text.measure(ctx.text.ctx, text[start:pos], style)
		if err != nil {
			return best
		}
		d := w - target_px
		if d < 0 {
			d = -d
		}
		if best_d < 0 || d < best_d {
			best, best_d = pos, d
		}
		if pos >= end {
			break
		}
		next := next_boundary(ctx, text, pos)
		if next <= pos || next > end {
			break
		}
		pos = next
	}
	return best
}

// ---- committed scroll geometry ----

ta_view_h :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return max(0, sat_i32(i64(n.c_rect.h) - 2*i64(ta_pad_y(ctx, n.c_pad))))
}

ta_total_h :: proc(ctx: ^Context, text: string) -> i32 {
	return sat_i32(i64(ta_count_lines(text)) * i64(ta_line_h(ctx)))
}

ta_max_scroll_text :: proc(ctx: ^Context, n: ^Node, text: string) -> i32 {
	return max(0, sat_i32(i64(ta_total_h_for(ctx, n, text, ta_wrap_flag(ctx, n))) - i64(ta_view_h(ctx, n))))
}

ta_eff_scroll :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return clamp(n.scroll_y, 0, ta_max_scroll_text(ctx, n, committed_text(ctx, n)))
}

ta_ensure_caret_visible :: proc(ctx: ^Context, n: ^Node) {
	text := committed_text(ctx, n)
	line_h := ta_line_h(ctx)
	view := ta_view_h(ctx, n)
	if line_h <= 0 || view <= 0 {
		return
	}
	top64: i64
	if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
		style := text_style(ctx, false)
		_, cy, _, _ := para_caret_pos(ctx, text, style, ta_para_opts(ctx, n, text), n.caret, true)
		top64 = i64(cy)
	} else {
		top64 = i64(ta_line_index(text, n.caret)) * i64(line_h)
	}
	cur := i64(ta_eff_scroll(ctx, n))
	if top64 < cur {
		cur = top64
	} else if top64 + i64(line_h) > cur + i64(view) {
		cur = top64 + i64(line_h) - i64(view)
	}
	n.scroll_y = i32(clamp(cur, 0, i64(ta_max_scroll_text(ctx, n, text))))
}

// ta_after_edit invalidates the goal column and scrolls the
// caret back into view after any buffer mutation.
ta_after_edit :: proc(ctx: ^Context, n: ^Node) {
	n.c_gap_y = 0
	ta_ensure_caret_visible(ctx, n)
}

// ta_goal_reset pins the vertical goal column to the caret's
// current pixel column (any non-vertical move or edit). Wrapped
// areas pin the paragraph-relative x instead.
ta_goal_reset :: proc(ctx: ^Context, n: ^Node) {
	text := committed_text(ctx, n)
	style := text_style(ctx, false)
	if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
		cx, _, _, _ := para_caret_pos(ctx, text, style, ta_para_opts(ctx, n, text), n.caret, true)
		n.c_gap_x = cx
	} else {
		n.c_gap_x = ta_col_px(ctx, text, n.caret, style)
	}
	n.c_gap_y = 1
}

// ta_clamp_scroll_staged clamps scroll_y against the staged
// text at last frame's rect during build (paint/dispatch use
// the effective clamp, so a resize-frame race cannot stick).
ta_clamp_scroll_staged :: proc(ctx: ^Context, n: ^Node, text: string) {
	if !rect_area(n.c_rect) {
		return
	}
	n.scroll_y = clamp(n.scroll_y, 0, ta_max_scroll_text(ctx, n, text))
}

// ---- staging ----

// text_area is a multi-line editor with the same staged/
// committed semantics as text_field: a pending dispatch edit
// wins over the passed value until a commit acknowledges it,
// and changed reports that pending edit for this frame.
@(require_results)
text_area :: proc(ctx: ^Context, id: string, value: string, opts: Text_Area_Opts = {}) -> (out: string, changed: bool, err: Error) {
	idx, rerr := resolve(ctx, id, .Text_Area)
	if rerr != nil {
		return "", false, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, true)
	verr := set_props(ctx, n, value, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return "", false, verr
	}
	if opts.read_only != n.c_read_only || opts.invalid != n.c_invalid {
		n.prop_changed = true
	}
	if opts.wrap != n.c_value {
		n.prop_changed = true
	}
	n.s_value = opts.wrap // wrap flag rides the kind-scoped value field
	n.s_read_only = opts.read_only
	n.s_invalid = opts.invalid
	n.s_password = false
	ph, perr := pack_string(ctx, opts.placeholder)
	if perr != nil {
		return "", false, latch(ctx, perr)
	}
	if ph != n.c_ph {
		n.prop_changed = true
	}
	n.s_ph = ph
	rows := ta_norm_rows(opts.rows)
	if rows != n.c_cols {
		n.prop_changed = true
	}
	n.s_cols = rows
	n.s_gap_x = n.c_gap_x // goal column survives commits
	n.s_gap_y = n.c_gap_y
	committed_buf := committed_text(ctx, n)
	if !n.staged_new && n.pending_text {
		n.ext_set = false
		if berr := pack_buffer(ctx, n, committed_buf); berr != nil {
			return "", false, berr
		}
	} else if n.staged_new || value != committed_buf {
		n.ext_set = !n.staged_new
		if berr := pack_buffer(ctx, n, value); berr != nil {
			return "", false, berr
		}
	} else {
		n.ext_set = false
		if berr := pack_buffer(ctx, n, committed_buf); berr != nil {
			return "", false, berr
		}
	}
	ta_clamp_scroll_staged(ctx, n, staged_text(ctx, n))
	return staged_text(ctx, n), n.pending_text, nil
}

// ta_line_widths returns the widest line and the widest word
// over all '\n'-separated lines of src.
ta_line_widths :: proc(ctx: ^Context, src: string, style: Text_Style) -> (wide: i32, word: i32, err: Error) {
	start := 0
	for {
		end := start
		for end < len(src) && src[end] != '\n' {
			end += 1
		}
		line := src[start:end]
		w, merr := measure_w_cached(ctx, line, style)
		if merr != nil {
			return 0, 0, Ui_Error.Text_Failed
		}
		wide = max(wide, w)
		lw, werr := longest_word_w(ctx, line, style)
		if werr != nil {
			return 0, 0, werr
		}
		word = max(word, lw)
		if end >= len(src) {
			break
		}
		start = end + 1
	}
	return
}

// measure_text_area_node sizes the area at its visible rows;
// width follows the widest line (placeholder when empty).
measure_text_area_node :: proc(ctx: ^Context, n: ^Node) -> Error {
	style := text_style(ctx, false)
	line_h := ta_line_h(ctx)
	pad := pad_px(ctx, n)
	half_pad := ta_pad_y(ctx, n.s_pad)
	src := staged_text(ctx, n)
	if len(src) == 0 {
		src = n.s_ph
	}
	wide, word, err := ta_line_widths(ctx, src, style)
	if err != nil {
		return err
	}
	two_pad := sat_add(pad, pad)
	n.pref_w = max(0, sat_add(wide, two_pad))
	n.min_w = max(0, sat_add(word, two_pad))
	rows := i64(ta_norm_rows(n.s_cols))
	n.pref_h = max(0, sat_add(sat_i32(rows * i64(line_h)), sat_add(half_pad, half_pad)))
	n.min_h = max(0, sat_add(line_h, sat_add(half_pad, half_pad)))
	return nil
}

// ---- scrollbar (6px painted thumb in the theme hit lane,
// shared by paint, hit-testing and thumb drags) ----

ta_scrollbar_geom :: proc(ctx: ^Context, idx: i32) -> (Scrollbar_Geom, bool) {
	g: Scrollbar_Geom
	if idx <= 0 || int(idx) >= len(ctx.nodes) {
		return g, false
	}
	n := &ctx.nodes[idx]
	rect := n.c_rect
	if !n.used || n.staged_new || n.kind != .Text_Area || !n.c_visible || n.c_disabled || rect.w <= 0 || rect.h <= 0 {
		return g, false
	}
	view := ta_view_h(ctx, n)
	total := ta_total_h_for(ctx, n, committed_text(ctx, n), ta_wrap_flag(ctx, n))
	if view <= 0 || total <= view {
		return g, false
	}
	sw := scale_px(ctx, ctx.theme.scrollbar_w)
	if sw <= 0 || rect.w <= sw {
		return g, false
	}
	lane_y := sat_add(rect.y, ta_pad_y(ctx, n.c_pad))
	max64 := i64(total) - i64(view)
	thumb64 := i64(view) * i64(view) / i64(total)
	if min_thumb := i64(scale_px(ctx, 12)); thumb64 < min_thumb {
		thumb64 = min_thumb
	}
	if thumb64 > i64(view) {
		thumb64 = i64(view)
	}
	if thumb64 < 1 {
		thumb64 = 1
	}
	travel64 := i64(view) - thumb64
	scroll64 := clamp(i64(ta_eff_scroll(ctx, n)), 0, max64)
	thumb_off := i32((travel64 * scroll64 + max64 / 2) / max64)
	lane_x := sat_i32(i64(rect.x) + i64(rect.w) - i64(sw))
	paint_w := scrollbar_thumb_w(ctx, sw)
	paint_x := sat_i32(i64(lane_x) + i64(sw - paint_w) / 2)
	thumb_y := sat_i32(i64(lane_y) + i64(thumb_off))
	g.lane = {lane_x, lane_y, sw, view}
	g.track = {paint_x, lane_y, paint_w, view}
	g.thumb = {paint_x, thumb_y, paint_w, i32(thumb64)}
	g.thumb_lane = {lane_x, thumb_y, sw, i32(thumb64)}
	g.travel = i32(travel64)
	g.max_scroll = i32(max64)
	visible := rect_inter(rect, rect_inter(n.c_clip, ancestor_clip_of(ctx, idx)))
	g.hit_lane = rect_inter(g.lane, visible)
	return g, true
}
// ---- painting (dispatched from paint.odin) ----

ta_paint_lines :: proc(ctx: ^Context, n: ^Node, idx: i32, display: string, focused: bool, interior: canvas.Rect, style: Text_Style, ascent: i32, line_h: i32, color: canvas.Color) -> Error {
	scroll := ta_eff_scroll(ctx, n)
	// Display coordinates: the committed caret/selection, or
	// the composed preedit range while an IME composition is
	// active (display is the composed string then).
	lo, hi := ime_disp_sel(ctx, n)
	caret_off := ime_disp_caret(ctx, n)
	_, _, ime_on := ime_range(ctx, n)
	var_err: Error = nil
	pos: i32 = 0
	line: i32 = 0
	for {
		end := pos
		for end < i32(len(display)) && display[end] != '\n' {
			end += 1
		}
		top := sat_i32(i64(line) * i64(line_h) - i64(scroll))
		if line_h > 0 && top + line_h > 0 && top < interior.h {
			top_y := interior.y + top
			if focused && len(display) > 0 {
				ta_paint_selection_line(ctx, display, interior, style, pos, end, top_y, line_h, lo, hi)
			}
			if e := draw_text(ctx, interior.x, top_y + ascent, display[pos:end], style, color, interior.w); e != nil && var_err == nil {
				var_err = e
			}
			if ime_on {
				ta_paint_ime_line(ctx, display, interior, style, pos, end, top_y + ascent, color)
			}
		}
		if end >= i32(len(display)) {
			break
		}
		pos = end + 1
		line += 1
	}
	if focused {
		ta_paint_caret(ctx, n, display, caret_off, interior, style, line_h, scroll)
	}
	return var_err
}

// ta_paint_ime_line underlines the preedit segment of one
// display line (display offsets; the committed range is
// lo..hi with the preedit inserted at lo).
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
	x0 := interior.x + text_w_or(ctx, display[line_start:seg_lo], style)
	x1 := interior.x + text_w_or(ctx, display[line_start:seg_hi], style)
	_, descent, _ := ctx.text.metrics(ctx.text.ctx, style)
	ime_paint_underline(ctx, x0, base, descent, x1 - x0, color)
}

ta_paint_caret :: proc(ctx: ^Context, n: ^Node, text: string, caret_off: i32, interior: canvas.Rect, style: Text_Style, line_h: i32, scroll: i32) {
	col := ta_col_px(ctx, text, caret_off, style)
	top := sat_i32(i64(ta_line_index(text, caret_off)) * i64(line_h) - i64(scroll))
	if line_h <= 0 || top + line_h <= 0 || top >= interior.h {
		return
	}
	x := interior.x + col
	if x >= interior.x && x < interior.x + interior.w {
		dl.fill_rect(ctx.dl, {x, interior.y + top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.focus)
	}
}

paint_text_area :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	focused := idx == ctx.focus_idx && n.generation == ctx.focus_gen && !n.c_disabled
	ta_paint_border(ctx, n, focused)
	pad := cpad_px(ctx, n)
	half_pad := ta_pad_y(ctx, n.c_pad)
	style := text_style(ctx, false)
	ascent, _, glyph_h := ctx.text.metrics(ctx.text.ctx, style)
	line_h := ta_line_h(ctx)
	ascent += (line_h - glyph_h) / 2
	text := committed_text(ctx, n)
	display := text
	comp_buf: [4096]u8
	color := ctx.theme.text
	if _, _, ime_on := ime_range(ctx, n); ime_on {
		// Composed display (prefix + preedit + suffix); the
		// placeholder only shows with no composition active.
		display = ime_compose_text_area(ctx, n, text, comp_buf[:])
	} else if len(text) == 0 {
		display = n.c_ph
		color = ctx.theme.muted
	}
	lane_w: i32 = 0
	g, has_bar := ta_scrollbar_geom(ctx, idx)
	if has_bar {
		lane_w = g.lane.w
	}
	interior := canvas.Rect{rect.x + pad, rect.y + half_pad, max(0, rect.w - 2*pad - lane_w), max(0, rect.h - 2*half_pad)}
	err: Error = nil
	ta_layer := has_bar && rect_area(interior) && dl.push_layer_screen(ctx.dl, scroll_layer_key(idx, n.generation), interior, {0, -ta_eff_scroll(ctx, n)})
	if ta_layer || dl.push_clip(ctx.dl, interior) {
		if ta_wrap_flag(ctx, n) {
			err = ta_paint_lines_wrap(ctx, n, display, focused, interior, style, ascent, line_h, color)
		} else {
			err = ta_paint_lines(ctx, n, idx, display, focused, interior, style, ascent, line_h, color)
		}
		if ta_layer {
			_ = dl.pop_layer(ctx.dl)
		} else {
			_ = dl.pop_clip(ctx.dl)
		}
	}
	if has_bar {
		paint_thumb(ctx, g.thumb)
	}
	return err
}

// ---- dispatch: pointer, wheel and keyboard ----

ta_caret_from_xy :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	text := committed_text(ctx, n)
	style := text_style(ctx, false)
	line_h := ta_line_h(ctx)
	if line_h <= 0 {
		return clamp(n.caret, 0, i32(len(text)))
	}
	pad := cpad_px(ctx, n)
	half_pad := ta_pad_y(ctx, n.c_pad)
	rel := i64(y) - i64(n.c_rect.y) - i64(half_pad) + i64(ta_eff_scroll(ctx, n))
	if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
		rx := i64(x) - i64(n.c_rect.x) - i64(pad)
		// The paragraph layout works in glyph-line heights.
		glyph_h := para_line_height(ctx, style)
		ry := i32(max(0, rel) / i64(line_h)) * glyph_h + glyph_h / 2
		return para_offset_for_pt(ctx, text, style, ta_para_opts(ctx, n, text), i32(rx), ry)
	}
	line := clamp(i32(rel / i64(line_h)), 0, max(0, ta_count_lines(text)-1))
	start, end := ta_bounds_of_line(text, line)
	target := x - (n.c_rect.x + pad)
	return ta_off_for_px(ctx, text, start, end, target, style)
}

ta_pointer_down :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> bool {
	ime_cancel_for(ctx, n)
	idx := lt_index_of(ctx, n)
	if g, ok := ta_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
		thumb_hit := rect_inter(g.thumb_lane, g.hit_lane)
		if rect_contains(thumb_hit, x, y) {
			start_capture(ctx, idx, true)
			ctx.drag_y = i32(clamp(i64(y) - i64(g.thumb_lane.y), 0, i64(max(1, g.thumb_lane.h - 1))))
			ctx.drag_scroll = n.scroll_y
			ctx.drag_thumb_off = i32(i64(g.thumb_lane.y) - i64(g.lane.y))
			n.pressed = true
			return true
		}
		page_delta := -i64(g.lane.h) if y < g.thumb_lane.y else i64(g.lane.h)
		n.scroll_y = i32(clamp(i64(n.scroll_y) + page_delta, 0, i64(g.max_scroll)))
		return true
	}
	n.caret = ta_caret_from_xy(ctx, n, x, y)
	n.anchor = n.caret
	ta_goal_reset(ctx, n)
	start_capture(ctx, idx, false)
	n.pressed = true
	return true
}

ta_pointer_move :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) {
	if ctx.cap_thumb {
		idx := lt_index_of(ctx, n)
		if g, ok := ta_scrollbar_geom(ctx, idx); ok && g.travel > 0 {
			desired := i64(y) - i64(ctx.drag_y) - i64(g.lane.y)
			if desired == i64(ctx.drag_thumb_off) {
				n.scroll_y = clamp(ctx.drag_scroll, 0, g.max_scroll)
			} else {
				n.scroll_y = scroll_for_thumb_off(g, desired)
			}
		}
		return
	}
	n.caret = ta_caret_from_xy(ctx, n, x, y)
	ta_goal_reset(ctx, n)
}

ta_wheel_scroll :: proc(ctx: ^Context, n: ^Node, dy: i32) -> bool {
	if dy == 0 || n.c_disabled {
		return false
	}
	max_s := ta_max_scroll_text(ctx, n, committed_text(ctx, n))
	if max_s <= 0 {
		return false
	}
	n.scroll_y = clamp(n.scroll_y + dy, 0, max_s)
	return true
}

ta_enter :: proc(ctx: ^Context, n: ^Node) -> bool {
	ok := edit_insert(ctx, n, "\n")
	if ok {
		ta_after_edit(ctx, n)
	}
	return ok
}

ta_move_vertical :: proc(ctx: ^Context, n: ^Node, dir: i32, shift: bool) {
	text := committed_text(ctx, n)
	style := text_style(ctx, false)
	if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
		ta_move_vertical_wrap(ctx, n, text, style, dir, shift)
		return
	}
	line := ta_line_index(text, n.caret)
	goal := n.c_gap_x
	if n.c_gap_y != 1 {
		goal = ta_col_px(ctx, text, n.caret, style)
	}
	n.c_gap_x = goal
	n.c_gap_y = 1
	target := clamp(line + dir, 0, max(0, ta_count_lines(text)-1))
	if target == line {
		n.caret = ta_line_start(text, n.caret) if dir < 0 else ta_line_end(text, n.caret)
		n.c_gap_y = 0
		if !shift {
			n.anchor = n.caret
		}
	} else {
		start, end := ta_bounds_of_line(text, target)
		n.caret = ta_off_for_px(ctx, text, start, end, goal, style)
		if !shift {
			n.anchor = n.caret
		}
	}
	ta_ensure_caret_visible(ctx, n)
}

// ta_edit_key handles the buffer-mutating keys (delete words,
// clipboard), invalidating the goal column on any change.
ta_edit_key :: proc(ctx: ^Context, n: ^Node, e: Key, text: string, lo: i32, hi: i32, has_sel: bool) -> bool {
	ok := false
	#partial switch e.code {
	case .C:
		return clipboard_copy(ctx, n)
	case .X:
		ok = clipboard_cut(ctx, n)
	case .V:
		ok = clipboard_paste(ctx, n)
	case .Backspace:
		if has_sel {
			ok = edit_delete_range(ctx, n, lo, hi)
		} else if e.ctrl {
			ok = edit_delete_range(ctx, n, word_start_left(ctx, text, n.caret), n.caret)
		} else {
			ok = edit_delete_range(ctx, n, prev_boundary(ctx, text, n.caret), n.caret)
		}
	case .Delete:
		if has_sel {
			ok = edit_delete_range(ctx, n, lo, hi)
		} else if e.ctrl {
			ok = edit_delete_range(ctx, n, n.caret, word_end_right(ctx, text, n.caret))
		} else {
			ok = edit_delete_range(ctx, n, n.caret, next_boundary(ctx, text, n.caret))
		}
	case:
	}
	if ok {
		ta_after_edit(ctx, n)
	}
	return ok
}

ta_move_horizontal :: proc(ctx: ^Context, n: ^Node, e: Key, text: string, lo: i32, hi: i32, has_sel: bool) {
	#partial switch e.code {
	case .Left:
		if e.shift {
			n.caret = prev_word_offset(ctx, text, n.caret) if e.ctrl else prev_boundary(ctx, text, n.caret)
		} else if e.ctrl {
			n.caret = prev_word_offset(ctx, text, n.caret)
			n.anchor = n.caret
		} else if has_sel {
			n.caret = lo
			n.anchor = lo
		} else {
			n.caret = prev_boundary(ctx, text, n.caret)
			n.anchor = n.caret
		}
	case .Right:
		if e.shift {
			n.caret = next_word_offset(ctx, text, n.caret) if e.ctrl else next_boundary(ctx, text, n.caret)
		} else if e.ctrl {
			n.caret = next_word_offset(ctx, text, n.caret)
			n.anchor = n.caret
		} else if has_sel {
			n.caret = hi
			n.anchor = hi
		} else {
			n.caret = next_boundary(ctx, text, n.caret)
			n.anchor = n.caret
		}
	case .Home:
		if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
			st, _, _ := para_line_bounds(ctx, text, text_style(ctx, false), ta_para_opts(ctx, n, text), n.caret, true)
			n.caret = st
		} else {
			n.caret = ta_line_start(text, n.caret)
		}
		if !e.shift {
			n.anchor = n.caret
		}
	case .End:
		if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
			_, en, _ := para_line_bounds(ctx, text, text_style(ctx, false), ta_para_opts(ctx, n, text), n.caret, true)
			n.caret = en
		} else {
			n.caret = ta_line_end(text, n.caret)
		}
		if !e.shift {
			n.anchor = n.caret
		}
	case:
	}
	ta_goal_reset(ctx, n)
	ta_ensure_caret_visible(ctx, n)
}

// ta_text_key applies one key to a focused text area: Left/
// Right by cluster (Ctrl by word), Up/Down by line preserving
// the goal column, Home/End at the current line's bounds,
// Shift extends the selection, Ctrl+A selects all.
ta_text_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	text := committed_text(ctx, n)
	lo := min(n.caret, n.anchor)
	hi := max(n.caret, n.anchor)
	has_sel := lo != hi
	if !e.down {
		switch e.code {
		case .Left, .Right, .Up, .Down, .Home, .End:
			return true
		case .A, .C, .X, .V:
			return e.ctrl
		case .Z, .Y:
			return e.ctrl
		case .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .None, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
			return false
		}
	}
	if e.code == .Z || e.code == .Y {
		if undo_key(ctx, n, e) {
			return true
		}
		return false
	}
	switch e.code {
	case .A:
		if !e.ctrl || e.alt {
			return false
		}
		n.anchor = 0
		n.caret = i32(len(text))
		n.c_gap_y = 0
		ta_ensure_caret_visible(ctx, n)
	case .C, .X, .V, .Backspace, .Delete:
		if (e.code == .C || e.code == .X || e.code == .V) && (!e.ctrl || e.alt) {
			return false
		}
		return ta_edit_key(ctx, n, e, text, lo, hi, has_sel)
	case .Left, .Right, .Home, .End:
		ta_move_horizontal(ctx, n, e, text, lo, hi, has_sel)
	case .Up:
		ta_move_vertical(ctx, n, -1, e.shift)
	case .Down:
		ta_move_vertical(ctx, n, 1, e.shift)
	case .Tab, .Escape, .Enter, .Space, .None, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return false
	}
	return true
}