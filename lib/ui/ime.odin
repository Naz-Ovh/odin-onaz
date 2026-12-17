// Typing-method (IME) composition state (U4): one active
// composition at a time, owned by the focused text node.
// The committed edit buffer is never mutated by a preedit:
// paint draws prefix + underlined preedit + suffix, commit
// replaces the captured range [ime_lo, ime_hi) with the
// committed text, cancel drops the preedit untouched. Backends
// deliver the platform contract shapes (onaz:platform
// Ime_Preedit/Ime_Commit): a cleared preedit arrives as empty
// text with -1/-1 cursors, a commit arrives after the clear.
// Context storage only: Node stays 1088 bytes.
package ui

import "onaz:gfx/canvas"

IME_CAP :: 512

@(private, require_results)
ime_eligible_kind :: proc "contextless" (kind: Kind) -> bool {
	return kind == .Text_Field || kind == .Text_Area || kind == .Number_Input || kind == .Combo_Box
}

// ime_focused_node returns the focused node when it may take a
// composition (eligible kind, enabled, not read-only).
@(private, require_results)
ime_focused_node :: proc(ctx: ^Context) -> (^Node, bool) {
	if ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return nil, false
	}
	n := &ctx.nodes[ctx.focus_idx]
	if !ime_eligible_kind(n.kind) || n.c_disabled || n.c_read_only {
		return nil, false
	}
	return n, true
}

// ime_active_node returns the composition owner when idx matches.
@(private, require_results)
ime_active_for :: proc(ctx: ^Context, idx: i32) -> (^Node, bool) {
	if !ctx.ime_active || ctx.ime_idx != idx {
		return nil, false
	}
	if !node_ok(ctx, idx, ctx.ime_gen) {
		return nil, false
	}
	return &ctx.nodes[idx], true
}

ime_text :: proc(ctx: ^Context) -> string {
	if ctx.ime_len <= 0 {
		return ""
	}
	return string(ctx.ime_buf[:ctx.ime_len])
}

// ime_utf8_prefix_len trims b to a valid UTF-8 prefix length.
@(private)
ime_utf8_prefix_len :: proc(b: []u8) -> int {
	n := 0
	for n < len(b) {
		size, ok := rune_len_at(string(b[n:]), 0)
		if !ok {
			break
		}
		n += int(size)
	}
	return n
}

// ime_clear ends the composition (cancel), damaging the owner.
ime_clear :: proc(ctx: ^Context) {
	if !ctx.ime_active {
		return
	}
	if n, ok := ime_active_for(ctx, ctx.ime_idx); ok {
		add_damage(ctx, n.c_rect)
	}
	ctx.ime_active = false
	ctx.ime_len = 0
	ctx.ime_cb = 0
	ctx.ime_ce = 0
	ctx.ime_lo = 0
	ctx.ime_hi = 0
	ctx.ime_idx = -1
	ctx.ime_gen = 0
}

// ime_cancel_for drops the composition when it belongs to n
// (pointer placement, focus-driven edits that end composition).
ime_cancel_for :: proc(ctx: ^Context, n: ^Node) {
	idx := lt_index_of(ctx, n)
	if idx >= 0 && ctx.ime_active && ctx.ime_idx == idx {
		ime_clear(ctx)
	}
}

// ime_snap_off snaps a byte offset to a rune boundary of text.
ime_snap_off :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	return snap_boundary(ctx, text, clamp(off_in, 0, i32(len(text))))
}

// on_ime_preedit applies one composition update to the focused
// text node. Empty text or -1/-1 cursors cancel. Returns whether
// the core consumed the event.
on_ime_preedit :: proc(ctx: ^Context, e: Ime_Preedit) -> bool {
	if len(e.bytes) == 0 || (e.cursor_begin < 0 && e.cursor_end < 0) {
		was := ctx.ime_active
		ime_clear(ctx)
		return was
	}
	n, ok := ime_focused_node(ctx)
	if !ok {
		return false
	}
	idx := ctx.focus_idx
	fresh := !ctx.ime_active || ctx.ime_idx != idx || ctx.ime_gen != ctx.focus_gen
	if fresh {
		lo := min(n.caret, n.anchor)
		hi := max(n.caret, n.anchor)
		ctx.ime_lo = clamp(lo, 0, i32(n.edit_len))
		ctx.ime_hi = clamp(hi, ctx.ime_lo, i32(n.edit_len))
		ctx.ime_idx = idx
		ctx.ime_gen = ctx.focus_gen
	}
	ncopy := ime_utf8_prefix_len(e.bytes)
	if ncopy > IME_CAP {
		ncopy = ime_utf8_prefix_len(e.bytes[:IME_CAP])
	}
	copy(ctx.ime_buf[:], e.bytes[:ncopy])
	ctx.ime_len = ncopy
	text := ime_text(ctx)
	cb := e.cursor_begin
	if cb < 0 {
		cb = i32(len(text))
	}
	ce := e.cursor_end
	if ce < 0 {
		ce = cb
	}
	ctx.ime_cb = ime_snap_off(ctx, text, cb)
	ctx.ime_ce = ime_snap_off(ctx, text, ce)
	if ctx.ime_ce < ctx.ime_cb {
		ctx.ime_ce = ctx.ime_cb
	}
	ctx.ime_active = true
	add_damage(ctx, n.c_rect)
	if n.kind == .Text_Area {
		ta_ensure_caret_visible(ctx, n)
	}
	return true
}

// on_ime_commit inserts committed IME text at the caret,
// replacing the active preedit's captured range (or the live
// selection when no composition is active), and ends the
// composition. An empty commit only cancels.
on_ime_commit :: proc(ctx: ^Context, e: Ime_Commit) -> bool {
	n, ok := ime_focused_node(ctx)
	if !ok {
		was := ctx.ime_active
		ime_clear(ctx)
		return was
	}
	idx := ctx.focus_idx
	if ctx.ime_active && ctx.ime_idx == idx && ctx.ime_gen == ctx.focus_gen {
		lo := clamp(ctx.ime_lo, 0, i32(n.edit_len))
		hi := clamp(ctx.ime_hi, lo, i32(n.edit_len))
		ime_clear(ctx)
		if len(e.bytes) == 0 {
			n.caret = lo
			n.anchor = lo
			add_damage(ctx, n.c_rect)
			return true
		}
		n.caret = lo
		n.anchor = hi
	} else if len(e.bytes) == 0 {
		return false
	}
	ok2 := edit_insert(ctx, n, string(e.bytes))
	if ok2 && n.kind == .Text_Area {
		ta_after_edit(ctx, n)
	}
	return ok2
}

// on_ime_cancel drops the active composition.
on_ime_cancel :: proc(ctx: ^Context) -> bool {
	was := ctx.ime_active
	ime_clear(ctx)
	return was
}

// ime_range returns the committed range [lo, hi) the active
// preedit replaces on n, clamped to the buffer. Inactive
// compositions report the live selection range instead.
ime_range :: proc(ctx: ^Context, n: ^Node) -> (lo: i32, hi: i32, active: bool) {
	idx := lt_index_of(ctx, n)
	if idx >= 0 && ctx.ime_active && ctx.ime_idx == idx && ctx.ime_gen == n.generation {
		lo = clamp(ctx.ime_lo, 0, i32(n.edit_len))
		hi = clamp(ctx.ime_hi, lo, i32(n.edit_len))
		return lo, hi, true
	}
	return 0, 0, false
}

// ime_disp_caret is the caret offset inside the displayed
// (composed) text for n: lo + cursor_begin when composing.
ime_disp_caret :: proc(ctx: ^Context, n: ^Node) -> i32 {
	lo, _, active := ime_range(ctx, n)
	if !active {
		return n.caret
	}
	return lo + ctx.ime_cb
}

// ime_disp_sel is the selection inside the displayed text:
// the preedit cursor range when composing, else caret/anchor.
ime_disp_sel :: proc(ctx: ^Context, n: ^Node) -> (lo: i32, hi: i32) {
	rlo, _, active := ime_range(ctx, n)
	if !active {
		return min(n.caret, n.anchor), max(n.caret, n.anchor)
	}
	return rlo + ctx.ime_cb, rlo + ctx.ime_ce
}

// ime_compose_text_area builds prefix+preedit+suffix for a
// text area into buf (truncated at a rune boundary) and returns
// the view. buf must outlive the paint only.
ime_compose_text_area :: proc(ctx: ^Context, n: ^Node, text: string, buf: []u8) -> string {
	lo, hi, active := ime_range(ctx, n)
	if !active {
		return text
	}
	lo = clamp(lo, 0, i32(len(text)))
	hi = clamp(hi, lo, i32(len(text)))
	w := 0
	parts := [3]string{text[:lo], ime_text(ctx), text[hi:]}
	for part in parts {
		if w >= len(buf) {
			break
		}
		w += copy(buf[w:], transmute([]u8)part)
	}
	w = ime_utf8_prefix_len(buf[:w])
	return string(buf[:w])
}

// text_x_for_ime_caret is the device x of the display caret in
// a single-line field (committed prefix + preedit prefix). The
// inactive path is exactly text_x_for_field (icon slot and
// password mask included, matching the shipped paint).
text_x_for_ime_caret :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect, pad: i32, style: Text_Style) -> i32 {
	lo, _, active := ime_range(ctx, n)
	if !active {
		return text_x_for_field(ctx, n, rect, pad, n.caret, style)
	}
	x := text_x_for_field(ctx, n, rect, pad, lo, style)
	pre := ime_text(ctx)[:clamp(ctx.ime_cb, 0, i32(ctx.ime_len))]
	if n.c_password {
		mask_buf: [1024]u8
		pre = mask_into(mask_buf[:], pre)
	}
	w, err := measure_w_cached(ctx, pre, style)
	if err != nil {
		return x
	}
	return sat_add(x, max(0, w))
}

// ime_caret_rect reports the focused text caret rectangle in
// device (physical surface) pixels for the host to anchor the
// IME candidate window (platform window_set_ime_area). The
// second result is false when no text node is focused. Hosts
// call it after each committed frame and forward changes;
// no OS calls happen in the core.
ime_caret_rect :: proc(ctx: ^Context) -> (canvas.Rect, bool) {
	if ctx == nil || !ctx.initialized || ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return {}, false
	}
	n := &ctx.nodes[ctx.focus_idx]
	if !ime_eligible_kind(n.kind) || n.c_disabled || !rect_area(n.c_rect) {
		return {}, false
	}
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	style := committed_style(ctx, n, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	if line_h <= 0 {
		line_h = scale_px(ctx, 13)
	}
	if n.kind == .Text_Area {
		return ime_caret_rect_area(ctx, n, rect, pad, style, line_h)
	}
	x := text_x_for_ime_caret(ctx, n, rect, pad, style)
	top := rect.y + max(0, (rect.h-line_h)/2)
	w := max(1, scale_px(ctx, 1))
	return {x, top, w, line_h}, true
}

ime_caret_rect_area :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect, pad: i32, style: Text_Style, line_h: i32) -> (canvas.Rect, bool) {
	text := committed_text(ctx, n)
	half_pad := ta_half_pad(pad)
	interior := canvas.Rect{rect.x + pad, rect.y + half_pad, max(0, rect.w - 2 * pad), max(0, rect.h - 2 * half_pad)}
	scroll := ta_eff_scroll(ctx, n)
	w := max(1, scale_px(ctx, 1))
	if ta_wrap_flag(ctx, n) && rect_area(rect) {
		buf: [4096]u8
		display := ime_compose_text_area(ctx, n, text, buf[:])
		caret := ime_disp_caret(ctx, n)
		opts := Para_Opts{max_w = interior.w, align = .Start}
		cx, cy, ch, _ := para_caret_pos(ctx, display, style, opts, caret, true)
		if ch <= 0 {
			ch = line_h
		}
		top := sat_i32(i64(interior.y) + i64(cy) - i64(scroll))
		return {sat_add(interior.x, cx), top, w, ch}, true
	}
	caret := ime_disp_caret(ctx, n)
	lo, _, active := ime_range(ctx, n)
	line := ta_line_index(text, clamp(lo, 0, i32(len(text)))) if active else ta_line_index(text, caret)
	col_off := caret
	if active {
		// Column = committed prefix to lo + preedit prefix,
		// measured on the composed line segment.
		ls := ta_line_start(text, lo)
		buf: [4096]u8
		comp := ime_compose_text_area(ctx, n, text, buf[:])
		col_off = lo + ctx.ime_cb
		col := ta_col_px(ctx, comp, col_off, style)
		_ = ls
		top := sat_i32(i64(line) * i64(line_h) - i64(scroll))
		return {sat_add(interior.x, col), sat_add(interior.y, top), w, line_h}, true
	}
	col := ta_col_px(ctx, text, col_off, style)
	top := sat_i32(i64(line) * i64(line_h) - i64(scroll))
	return {sat_add(interior.x, col), sat_add(interior.y, top), w, line_h}, true
}

// ime_paint_underline strokes the preedit segment underline.
ime_paint_underline :: proc(ctx: ^Context, x: i32, base: i32, descent: i32, w: i32, col: canvas.Color) {
	if w <= 0 {
		return
	}
	y := sat_add(base, max(1, descent))
	th := max(1, scale_px(ctx, 1))
	canvas.fill_rect(&ctx.surface, {x, y, w, th}, col)
}
