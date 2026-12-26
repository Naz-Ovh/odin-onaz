// Pointer position to byte offset in a text input. Each hit gives the
// nearest caret boundary and the cluster under the pointer.
package ui

import "onaz:gfx/canvas"

// grapheme_floor is the last boundary at or before off, walking from
// the known boundary from.
grapheme_floor :: proc(ctx: ^Context, text: string, from, off: i32) -> i32 {
	pos := from
	for pos < off {
		next := next_boundary(ctx, text, pos)
		if next > off {
			break
		}
		pos = next
	}
	return pos
}

// line_hit finds target in left-to-right text by halving, so a long line
// is measured a few times only. It allocates nothing.
line_hit :: proc(ctx: ^Context, text: string, target: i32, style: Text_Style) -> (nearest, under: i32) {
	lo, hi := i32(0), i32(len(text))
	for {
		first := next_boundary(ctx, text, lo)
		if first >= hi {
			break
		}
		mid := grapheme_floor(ctx, text, lo, lo + (hi - lo) / 2)
		if mid <= lo {
			mid = first
		}
		if field_x(ctx, text, mid, style, false) <= target {
			lo = mid
		} else {
			hi = mid
		}
	}
	d0 := abs(target - field_x(ctx, text, lo, style, false))
	d1 := abs(field_x(ctx, text, hi, style, false) - target)
	nearest = hi if d1 < d0 else lo
	under = hi if target >= field_x(ctx, text, hi, style, false) else lo
	return
}

// bidi_hit asks the host's layout, which knows the visual order.
bidi_hit :: proc(ctx: ^Context, text: string, target: i32, style: Text_Style) -> (nearest, under: i32) {
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	off, err := ctx.text.offset_for_point(ctx.text.ctx, text, style, {}, target, line_h / 2)
	if err != nil {
		return 0, 0
	}
	off = clamp(off, 0, i32(len(text)))
	nearest = grapheme_floor(ctx, text, 0, off)
	under = nearest
	if ctx.text.selection_rects == nil {
		return
	}
	// The boundary's two neighbours: the one painted under target wins.
	starts := [2]i32{nearest, prev_boundary(ctx, text, nearest)}
	for start in starts {
		rects: [4]canvas.Rect
		count, serr := ctx.text.selection_rects(ctx.text.ctx, text, style, {}, start, next_boundary(ctx, text, start), rects[:])
		if serr != nil {
			continue
		}
		for r in rects[:min(count, len(rects))] {
			if target >= r.x && target < r.x + r.w {
				return nearest, start
			}
		}
	}
	return
}

// field_hit maps device x to offsets in the committed text of a
// single-line input, scrolled as it is painted.
field_hit :: proc(ctx: ^Context, n: ^Node, x: i32) -> (nearest, under: i32) {
	text := committed_text(ctx, n)
	style := committed_style(ctx, n, false)
	x0, _ := field_view(ctx, n)
	target := x - x0 + field_scroll_of(ctx, ctx.focus_idx, n)
	if n.c_password {
		mask: [1024]u8
		stars := mask_into(mask[:], text)
		near_i, under_i := line_hit(ctx, stars, target, style)
		rune_off :: proc(text: string, count: i32) -> (off: i32) {
			for _ in 0 ..< count {
				off += next_rune_len(text, off)
			}
			return
		}
		return snap_boundary(ctx, text, rune_off(text, near_i)), snap_boundary(ctx, text, rune_off(text, under_i))
	}
	if ctx.text.offset_for_point != nil && field_bidi(ctx, text) {
		return bidi_hit(ctx, text, target, style)
	}
	return line_hit(ctx, text, target, style)
}

// ta_hit is field_hit for a text area.
ta_hit :: proc(ctx: ^Context, n: ^Node, x, y: i32) -> (nearest, under: i32) {
	text := committed_text(ctx, n)
	style := text_style(ctx, false)
	if line_h := ta_line_h(ctx); line_h > 0 {
		rel := y - n.c_rect.y - ta_pad_y(ctx, n.c_pad) + ta_eff_scroll(ctx, n)
		if span, ok := ta_bidi_span(ctx, n, text, style, ta_para_opts(ctx, n, text), max(0, rel) / line_h); ok {
			nearest, under = bidi_hit(ctx, text[span.start:span.end], x - n.c_rect.x - cpad_px(ctx, n) - span.x, style)
			return span.start + nearest, span.start + under
		}
	}
	nearest = ta_caret_from_xy(ctx, n, x, y)
	cx: i32
	if ta_wrap_flag(ctx, n) && rect_area(n.c_rect) {
		cx, _, _, _ = para_caret_pos(ctx, text, style, ta_para_opts(ctx, n, text), nearest, true)
	} else {
		cx = ta_col_px(ctx, text, nearest, style)
	}
	under = nearest
	if cx > x - n.c_rect.x - cpad_px(ctx, n) && nearest > ta_line_start(text, nearest) {
		under = prev_boundary(ctx, text, nearest)
	}
	return
}
