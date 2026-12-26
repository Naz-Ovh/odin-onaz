// v1 polish: center/stack containers, tri-state checkbox and
// indeterminate progress paint helpers, text_field password
// masking, and clipboard copy/cut/paste (ui/dispatch.odin routes
// Ctrl+C/X/V here). Zero allocation: masks and pastes use small
// fixed stack buffers.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// Center_Opts for center. pad below zero clamps to 0 (unlike the
// theme-default containers, an explicit zero pad means flush).
Center_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	pad:    i32,
	hidden: bool,
	grow:   i32,
	align:  Align,
}

// Stack_Opts for stack. pad below zero clamps to 0.
Stack_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	pad:    i32,
	hidden: bool,
	grow:   i32,
	align:  Align,
}

set_center_stack :: proc(ctx: ^Context, n: ^Node, pad: i32, hidden: bool, grow: i32, align: Align) {
	eff_pad := max(0, pad)
	if eff_pad != n.c_pad || !hidden != n.c_visible {
		n.prop_changed = true
	}
	n.s_text, n.s_name = "", ""
	n.s_pad = eff_pad
	n.s_gap = 0
	n.s_min_width = 0
	n.s_visible = !hidden
	n.s_grow = grow
	n.s_align = align
}

// center opens a container that centers its children inside the
// available rect (each visible child at its preferred size,
// centered on both axes); close with end. Paired with stack/end.
@(require_results)
center :: proc(ctx: ^Context, id: string, opts: Center_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Center)
	if rerr != nil {
		return rerr
	}
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_center_stack(ctx, &ctx.nodes[idx], opts.pad, opts.hidden, opts.grow, opts.align)
	return push_container(ctx, idx)
}

// stack opens a container that layers all visible children over
// the same (padded) rect; close with end. Later children paint
// on top and win hit-testing (see hit_test in dispatch.odin).
@(require_results)
stack :: proc(ctx: ^Context, id: string, opts: Stack_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Stack)
	if rerr != nil {
		return rerr
	}
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_center_stack(ctx, &ctx.nodes[idx], opts.pad, opts.hidden, opts.grow, opts.align)
	return push_container(ctx, idx)
}

// measure_center_stack sizes center/stack at the largest visible
// child (both axes) plus padding on both sides.
measure_center_stack :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	min_w: i32 = 0
	min_h: i32 = 0
	pref_w: i32 = 0
	pref_h: i32 = 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if err := measure_node(ctx, c); err != nil {
			return err
		}
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		min_w = max(min_w, ch.min_w)
		min_h = max(min_h, ch.min_h)
		pref_w = max(pref_w, ch.pref_w)
		pref_h = max(pref_h, ch.pref_h)
	}
	two_pad_x := sat_add(pad_x, pad_x)
	two_pad_y := sat_add(pad_y, pad_y)
	n.min_w = max(0, sat_add(min_w, two_pad_x))
	n.min_h = max(0, sat_add(min_h, two_pad_y))
	n.pref_w = max(0, sat_add(pref_w, two_pad_x))
	n.pref_h = max(0, sat_add(pref_h, two_pad_y))
	_ = idx
	return nil
}

// arrange_center centers each visible child at its preferred
// size (clamped to the content rect) on both axes.
arrange_center :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	content := inset_rect_xy(rect, pad_x, pad_y)
	child_clip := rect_inter(clip, rect)
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			ch.s_rect, ch.s_clip = {}, {}
			continue
		}
		w := max(0, min(ch.pref_w, content.w))
		h := max(0, min(ch.pref_h, content.h))
		ch.s_rect = {
			sat_i32(i64(content.x) + (i64(content.w) - i64(w)) / 2),
			sat_i32(i64(content.y) + (i64(content.h) - i64(h)) / 2),
			w, h,
		}
		ch.s_clip = child_clip
		arrange_children(ctx, c, ch.s_rect, child_clip)
	}
}

// arrange_stack gives every visible child the same padded
// content rect, layered in call order (last paints on top).
arrange_stack :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	content := inset_rect_xy(rect, pad_x, pad_y)
	child_clip := rect_inter(clip, rect)
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			ch.s_rect, ch.s_clip = {}, {}
			continue
		}
		ch.s_rect = content
		ch.s_clip = child_clip
		arrange_children(ctx, c, ch.s_rect, child_clip)
	}
}

// prog_phase_wrap wraps a progress phase into [0, 1): non-finite
// and huge values map to 0, negatives wrap up by whole turns.
prog_phase_wrap :: proc(v: f32) -> f32 {
	if !finite_f32(v) || v >= 1e9 || v <= -1e9 {
		return 0
	}
	frac := v - f32(i64(v))
	if frac < 0 {
		frac += 1
	}
	if frac >= 1 {
		frac = 0
	}
	return frac
}

// paint_progress_indeterminate paints the sliding accent segment
// (one third of the track, at least 1px) at the wrapped phase
// position over the already-painted track in paint_progress.
paint_progress_indeterminate :: proc(ctx: ^Context, n: ^Node, bar: canvas.Rect) {
	if bar.w <= 0 || bar.h <= 0 {
		return
	}
	seg_w := max(1, bar.w / 3)
	if seg_w > bar.w {
		seg_w = bar.w
	}
	off := i32(prog_phase_wrap(n.c_phase) * f32(bar.w - seg_w) + 0.5)
	seg := canvas.Rect{sat_i32(i64(bar.x) + i64(off)), bar.y, seg_w, bar.h}
	radius := min(scale_px(ctx, ctx.theme.radius), bar.h / 2)
	accent := ctx.theme.accent
	if n.c_disabled {
		accent = ctx.theme.disabled
	}
	dl.fill_rounded_rect(ctx.dl, seg, radius, accent)
}

// mask_into writes one '*' (0x2a) per rune of text into buf and
// returns it as a string. Invalid bytes count as one rune each.
// Output truncates at len(buf) runes; buf is caller stack scratch.
mask_into :: proc(buf: []u8, text: string) -> string {
	n := 0
	for off := 0; off < len(text) && n < len(buf); {
		size, ok := rune_len_at(text, i32(off))
		if !ok {
			size = 1
		}
		buf[n] = 0x2a
		n += 1
		off += int(size)
	}
	return string(buf[:n])
}

// text_x_for_field is text_x_for for committed text_field nodes:
// password fields measure the masked prefix, so caret and
// selection x positions track the painted '*' run.
text_x_for_field :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect, pad: i32, off: i32, style: Text_Style) -> i32 {
	// Leading-icon slot (text_field icon_ref; zero for search
	// fields, which never stage one).
	xpad := pad + icon_slot_w(ctx, n.c_icon_ref, 16)
	text := committed_text(ctx, n)
	if n.c_password && len(text) > 0 {
		idx := snap_boundary(ctx, text, clamp(off, 0, i32(len(text))))
		mask_buf: [1024]u8
		w, err := measure_w_cached(ctx, mask_into(mask_buf[:], text[:idx]), style)
		if err != nil {
			return rect.x + xpad
		}
		return rect.x + xpad + w
	}
	return text_x_for(ctx, rect, xpad, text, off, style)
}

// clip_sel_range clamps the caret/anchor selection to the buffer.
clip_sel_range :: proc(n: ^Node, text_len: i32) -> (lo: i32, hi: i32) {
	lo = clamp(min(n.caret, n.anchor), 0, text_len)
	hi = clamp(max(n.caret, n.anchor), lo, text_len)
	return
}

// clipboard_copy (Ctrl+C) copies the selection via Config.clipboard:
// blocked for password fields, needs a selection and a set proc.
clipboard_copy :: proc(ctx: ^Context, n: ^Node) -> bool {
	if ctx.clipboard.set == nil || n.c_password {
		return false
	}
	text := committed_text(ctx, n)
	lo, hi := clip_sel_range(n, i32(len(text)))
	if lo == hi {
		return false
	}
	return ctx.clipboard.set(ctx.clipboard.ctx, text[lo:hi])
}

// clipboard_cut (Ctrl+X) copies the selection then deletes it:
// blocked for password and read_only fields.
clipboard_cut :: proc(ctx: ^Context, n: ^Node) -> bool {
	if ctx.clipboard.set == nil || n.c_password || n.c_read_only {
		return false
	}
	text := committed_text(ctx, n)
	lo, hi := clip_sel_range(n, i32(len(text)))
	if lo == hi {
		return false
	}
	if !ctx.clipboard.set(ctx.clipboard.ctx, text[lo:hi]) {
		return false
	}
	return edit_delete_range(ctx, n, lo, hi)
}

// clipboard_paste (Ctrl+V) inserts clipboard text at the caret,
// replacing the selection, via a 1024-byte stack scratch buffer:
// blocked for read_only fields. Over-long clipboard contents are
// clamped to the buffer, trimmed back to a valid UTF-8 boundary.
clipboard_paste :: proc(ctx: ^Context, n: ^Node) -> bool {
	if ctx.clipboard.get == nil || n.c_read_only {
		return false
	}
	buf: [1024]u8
	cnt, ok := ctx.clipboard.get(ctx.clipboard.ctx, buf[:])
	if !ok || cnt <= 0 {
		return false
	}
	if cnt > len(buf) {
		cnt = len(buf)
	}
	for cnt > 0 && !valid_utf8(string(buf[:cnt])) {
		cnt -= 1
	}
	if cnt <= 0 {
		return false
	}
	return edit_insert(ctx, n, string(buf[:cnt]))
}
