// Text input routing and cluster stepping for onaz:ui.
// Split from dispatch.odin to keep each file under the line
// cap; behaviour is unchanged.
package ui

import "core:unicode/utf8"

on_text_input :: proc(ctx: ^Context, e: Text_Input) -> bool {
	if ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return false
	}
	n := &ctx.nodes[ctx.focus_idx]
	if n.kind == .Canvas_View && !n.c_disabled {
		return canvas_deliver(ctx, ctx.focus_idx, Canvas_Event{kind = .Text_Input, bytes = e.bytes})
	}
	if (!is_text_edit_kind(n.kind) && n.kind != .Text_Area) || n.c_disabled || n.c_read_only {
		return false
	}
	// Plain typing during a composition ends it first (the
	// platform contract delivers IME text as Ime_Commit, so a
	// Text_Input here is non-IME text racing the composition).
	if ctx.ime_active && ctx.ime_idx == ctx.focus_idx {
		ime_clear(ctx)
	}
	if n.kind == .Number_Input && !number_text_allowed(string(e.bytes)) {
		return false
	}
	ok := edit_insert(ctx, n, string(e.bytes))
	if ok && n.kind == .Combo_Box {
		combo_after_text_edit(ctx, n)
	}
	if ok && n.kind == .Text_Area {
		ta_after_edit(ctx, n)
	}
	return ok
}

// ---- grapheme cluster stepping (host cluster stepping overrides it) ----

rune_len_at :: proc(s: string, off: i32) -> (i32, bool) {
	if off < 0 || off >= i32(len(s)) {
		return 0, false
	}
	b := s[off]
	if b < 0x80 {
		return 1, true
	}
	size: i32 = 0
	switch {
	case b >= 0xc2 && b <= 0xdf:
		size = 2
	case b >= 0xe0 && b <= 0xef:
		size = 3
	case b >= 0xf0 && b <= 0xf4:
		size = 4
	case:
		return 0, false
	}
	if off + size > i32(len(s)) {
		return 0, false
	}
	for i: i32 = 1; i < size; i += 1 {
		if s[off + i] < 0x80 || s[off + i] > 0xbf {
			return 0, false
		}
	}
	return size, true
}

valid_utf8 :: proc(s: string) -> bool {
	for off: i32 = 0; off < i32(len(s)); {
		size, ok := rune_len_at(s, off)
		if !ok {
			return false
		}
		off += size
	}
	return true
}

next_boundary :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	if ctx.text.step_cluster != nil {
		r := ctx.text.step_cluster(ctx.text.ctx, text, off, 1)
		if r > off && r <= i32(len(text)) {
			return r
		}
	}
	if off >= i32(len(text)) {
		return i32(len(text))
	}
	// Two ASCII bytes always break between them, except CR LF.
	if int(off) + 1 >= len(text) || (text[off] < 0x80 && text[off + 1] < 0x80 && text[off] != '\r') {
		return off + next_rune_len(text, off)
	}
	it := utf8.decode_grapheme_iterator_make(text[off:])
	cluster, _, _ := utf8.decode_grapheme_iterate(&it)
	return off + max(1, i32(len(cluster)))
}

prev_boundary :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	if ctx.text.step_cluster != nil {
		r := ctx.text.step_cluster(ctx.text.ctx, text, off, -1)
		if r >= 0 && r < off {
			return r
		}
	}
	if off <= 0 {
		return 0
	}
	if text[off - 1] < 0x80 && (off < 2 || (text[off - 2] < 0x80 && !(text[off - 2] == '\r' && text[off - 1] == '\n'))) {
		return off - 1
	}
	// A line break is always a boundary, so the walk starts at the line.
	pos := off - 1
	for pos > 0 && text[pos - 1] != '\n' {
		pos -= 1
	}
	for pos < off {
		next := next_boundary(ctx, text, pos)
		if next >= off {
			break
		}
		pos = next
	}
	return pos
}

// next_rune_len is the byte length of the rune at off, 0 past the end.
next_rune_len :: proc(text: string, off: i32) -> i32 {
	if off >= i32(len(text)) {
		return 0
	}
	size, ok := rune_len_at(text, off)
	return size if ok else 1
}

// snap_boundary returns the largest rune/cluster boundary <= off.
snap_boundary :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	pos: i32 = 0
	for pos < off {
		pos = next_boundary(ctx, text, pos)
	}
	if pos == off {
		return off
	}
	// pos overshot or equals len: walk back via prev steps.
	prev := off
	for prev > 0 && prev_boundary(ctx, text, prev) >= prev {
		prev -= 1
	}
	// prev_boundary from off gives the boundary at-or-below off when
	// stepping by clusters; use it directly as the snap result.
	if off == i32(len(text)) {
		return off
	}
	return prev_boundary(ctx, text, off)
}
