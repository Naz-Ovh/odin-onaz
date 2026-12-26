// The focused single-line input: the text it shows, its sideways scroll
// and its painting. An unfocused input shows from its start and costs
// nothing here.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// FIELD_SCROLL_ROOM is the text kept visible ahead of a moving caret.
FIELD_SCROLL_ROOM :: 16

// Select_Unit is what a selection drag extends by.
Select_Unit :: enum u8 {
	Char,
	Word,
	Line,
}

// Edit_State is what only the one edited input needs. set_focus clears it.
Edit_State :: struct {
	idx:     i32, // node the scroll belongs to
	gen:     u32,
	scroll:  i32, // sideways offset, device px
	seen:    i32, // shown caret at the last paint
	exact:   bool, // the pointer placed the caret: keep no extra room
	auto:    bool, // a drag is past an edge and scrolls by the clock
	unit:    Select_Unit,
	lo, hi:  i32, // the word or line first clicked
	auto_ns: u64, // clock of the last scroll step
}

// edit_own binds the state to node idx, starting unscrolled.
edit_own :: proc(ctx: ^Context, idx: i32, gen: u32) {
	if ctx.edit.idx != idx || ctx.edit.gen != gen {
		ctx.edit = {idx = idx, gen = gen, seen = -1}
	}
}

// field_scroll_of is the sideways offset of n: the edited input's own,
// else the offset that shows the start of its text.
field_scroll_of :: proc(ctx: ^Context, idx: i32, n: ^Node) -> i32 {
	if ctx.edit.idx == idx && ctx.edit.gen == n.generation {
		return ctx.edit.scroll
	}
	return field_rest(ctx, n)
}

// field_rest is the offset of an input nobody scrolled: 0, or for
// right-to-left text wider than the view, the one showing its right end.
field_rest :: proc(ctx: ^Context, n: ^Node) -> i32 {
	text := committed_text(ctx, n)
	if ctx.text.caret == nil || n.c_password || !text_is_rtl(text) {
		return 0
	}
	_, w := field_view(ctx, n)
	return max(0, field_width(ctx, text, committed_style(ctx, n, false)) - w)
}

// draw_field_rest draws an unfocused input's text (or placeholder) at x,
// clipped instead of cut where field_rest scrolls it.
draw_field_rest :: proc(ctx: ^Context, n: ^Node, text: string, x, base: i32, style: Text_Style, color: canvas.Color, max_w: i32) -> Error {
	rest := field_rest(ctx, n)
	if rest <= 0 {
		return draw_text(ctx, x, base, text, style, color, max_w)
	}
	if !dl.push_clip(ctx.dl, {x, n.c_rect.y, max_w, n.c_rect.h}) {
		return nil
	}
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	err := draw_text(ctx, x - rest, base, text, style, color, sat_add(sat_add(rest, max_w), line_h))
	_ = dl.pop_clip(ctx.dl)
	return err
}

// field_view is the horizontal span of the text in a single-line input.
field_view :: proc(ctx: ^Context, n: ^Node) -> (x0, w: i32) {
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	x0 = rect.x + pad + icon_slot_w(ctx, n.c_icon_ref, 16)
	right := rect.x + rect.w - pad
	#partial switch n.kind {
	case .Search_Field:
		if reserve := search_right_w(ctx, n); reserve > 0 {
			right -= reserve + scale_px(ctx, 6)
		}
	case .Combo_Box:
		right -= combo_chevron_rect(ctx, n).w
	}
	return x0, max(0, right - x0)
}

// Field_Text is what an input shows, with offsets into that string.
Field_Text :: struct {
	text:     string,
	caret:    i32,
	lo, hi:   i32, // selection
	ulo, uhi: i32, // underlined preedit
}

// field_display composes the shown string: the preedit in place and one
// '*' per rune for a password. The result views the buffers.
field_display :: proc(ctx: ^Context, n: ^Node, compose, mask: []u8) -> (f: Field_Text) {
	f.text = committed_text(ctx, n)
	f.caret = n.caret
	f.lo, f.hi = min(n.caret, n.anchor), max(n.caret, n.anchor)
	if lo, _, active := ime_range(ctx, n); active {
		f.text = ime_compose_text_area(ctx, n, f.text, compose)
		f.caret = lo + ctx.ime_cb
		f.lo, f.hi = lo + ctx.ime_cb, lo + ctx.ime_ce
		f.ulo, f.uhi = lo, lo + i32(ctx.ime_len)
	}
	n_text := i32(len(f.text))
	f.caret, f.lo, f.hi = clamp(f.caret, 0, n_text), clamp(f.lo, 0, n_text), clamp(f.hi, 0, n_text)
	f.ulo, f.uhi = clamp(f.ulo, 0, n_text), clamp(f.uhi, 0, n_text)
	if n.c_password {
		stars := mask_into(mask, f.text)
		star :: proc(text, stars: string, off: i32) -> i32 {
			count: i32 = 0
			for pos: i32 = 0; pos < off; pos += next_rune_len(text, pos) {
				count += 1
			}
			return min(count, i32(len(stars)))
		}
		f.caret, f.lo, f.hi = star(f.text, stars, f.caret), star(f.text, stars, f.lo), star(f.text, stars, f.hi)
		f.ulo, f.uhi = star(f.text, stars, f.ulo), star(f.text, stars, f.uhi)
		f.text = stars
	}
	return
}

// field_bidi reports that screen order needs the host's shaped layout.
field_bidi :: proc(ctx: ^Context, text: string) -> bool {
	return ctx.text.caret != nil && text_has_rtl(text)
}

// field_x is the x of offset off from the start of the drawn line.
field_x :: proc(ctx: ^Context, text: string, off: i32, style: Text_Style, bidi: bool) -> i32 {
	if bidi {
		if x, _, _, _, err := ctx.text.caret(ctx.text.ctx, text, style, {}, off, true); err == nil {
			return x
		}
	}
	w, err := measure_w_cached(ctx, text[:clamp(off, 0, i32(len(text)))], style)
	return max(0, w) if err == nil else 0
}

// field_width is the width of the whole line.
field_width :: proc(ctx: ^Context, text: string, style: Text_Style) -> i32 {
	w, err := measure_w_cached(ctx, text, style)
	return max(0, w) if err == nil else 0
}

// field_scroll_sync keeps the caret at x inside a view of width w and
// leaves no gap after the end of the text.
field_scroll_sync :: proc(ctx: ^Context, idx: i32, n: ^Node, caret, x, total, w: i32) -> i32 {
	edit_own(ctx, idx, n.generation)
	e := &ctx.edit
	room: i32 = 0
	if !e.exact && e.seen != caret {
		room = min(scale_px(ctx, FIELD_SCROLL_ROOM), w / 4)
	}
	e.seen, e.exact = caret, false
	e.scroll = min(e.scroll, x - room)
	e.scroll = max(e.scroll, x - w + room)
	e.scroll = clamp(e.scroll, 0, max(0, total - w))
	return e.scroll
}

// paint_field_edit draws selection, text, preedit underline and caret of
// the focused input, clipped only when the text is wider than the view.
paint_field_edit :: proc(ctx: ^Context, idx: i32, n: ^Node, style: Text_Style, color_in: canvas.Color) -> Error {
	rect := n.c_rect
	compose: [4096]u8
	mask: [1024]u8
	f := field_display(ctx, n, compose[:], mask[:])
	x0, w := field_view(ctx, n)
	_, descent, line_h := ctx.text.metrics(ctx.text.ctx, style)
	bidi := !n.c_password && field_bidi(ctx, f.text)
	caret_x := field_x(ctx, f.text, f.caret, style, bidi)
	total := field_width(ctx, f.text, style)
	scroll := field_scroll_sync(ctx, idx, n, f.caret, caret_x, total, w)
	text, color := f.text, color_in
	if len(text) == 0 {
		text, color = n.c_ph, ctx.theme.muted
	}
	bw := max(1, scale_px(ctx, 1))
	clip := canvas.Rect{x0, rect.y + bw, w + bw, max(0, rect.h - 2 * bw)}
	max_w := w
	clipped := total > w
	if clipped {
		if !dl.push_clip(ctx.dl, clip) {
			return nil
		}
		max_w = sat_add(total, line_h) // wide enough that nothing is cut to "…"
	}
	x := x0 - scroll
	if f.hi > f.lo && len(f.text) > 0 {
		band_y, band_h := field_band(rect, line_h)
		rects: [16]canvas.Rect
		count := 1
		if bidi && ctx.text.selection_rects != nil {
			found, err := ctx.text.selection_rects(ctx.text.ctx, f.text, style, {}, f.lo, f.hi, rects[:])
			count = min(found, len(rects)) if err == nil else 0
		} else {
			lx := field_x(ctx, f.text, f.lo, style, false)
			rects[0] = {lx, 0, field_x(ctx, f.text, f.hi, style, false) - lx, 0}
		}
		for r in rects[:count] {
			sel := rect_inter({x + r.x, band_y, r.w, band_h}, clip)
			if rect_area(sel) {
				dl.fill_rect(ctx.dl, sel, ctx.theme.selection)
			}
		}
	}
	err := draw_text(ctx, x, baseline_for(ctx, rect, style), text, style, color, max_w)
	if f.uhi > f.ulo {
		ux0 := field_x(ctx, f.text, f.ulo, style, bidi)
		ux1 := field_x(ctx, f.text, f.uhi, style, bidi)
		ime_paint_underline(ctx, x + min(ux0, ux1), baseline_for(ctx, rect, style), descent, abs(ux1 - ux0), color)
	}
	line_top := rect.y + max(0, (rect.h - line_h) / 2)
	dl.fill_rect(ctx.dl, {x + caret_x, line_top, bw, line_h}, ctx.theme.focus)
	if clipped {
		_ = dl.pop_clip(ctx.dl)
	}
	return err
}

// field_caret_x is the device x of the shown caret, for the IME window.
field_caret_x :: proc(ctx: ^Context, n: ^Node) -> i32 {
	compose: [4096]u8
	mask: [1024]u8
	f := field_display(ctx, n, compose[:], mask[:])
	x0, w := field_view(ctx, n)
	style := committed_style(ctx, n, false)
	x := field_x(ctx, f.text, f.caret, style, !n.c_password && field_bidi(ctx, f.text))
	return sat_add(x0, clamp(x - field_scroll_of(ctx, ctx.focus_idx, n), 0, w))
}
