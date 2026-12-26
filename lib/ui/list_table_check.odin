// Tri-state check cells for rich tables (paint, hit-testing
// and the pending cell-click result): one layout proc feeds
// both paint and input so the painted box/chevron rects are
// exactly the hit rects. The pending click rides the node's
// kind-scoped edit_* ints (dead for List/Table kinds; see the
// note in node.odin) so size_of(Node) does not grow; it is
// set in lt_pointer_down and consumed by table() into
// Table_Result, then cleared at commit (consume_pending).
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

LT_CHECK_BOX :: 16
LT_CHECK_CHEV :: 16
LT_CHECK_GAP :: 4
LT_CHECK_TEXT_GAP :: 6

// lt_check_layout computes the chevron slot, check box and
// text start x for a Check cell inside its column rect, per
// column alignment. Empty rects paint/hit nothing.
lt_check_layout :: proc(ctx: ^Context, cell: Table_Cell, rect: canvas.Rect, align: Table_Align) -> (chev: canvas.Rect, box: canvas.Rect, text_x: i32) {
	pad := lt_cell_pad(ctx)
	chev_w: i32 = 0
	if cell.chevron != .None {
		chev_w = scale_px(ctx, LT_CHECK_CHEV)
	}
	box_sz := scale_px(ctx, LT_CHECK_BOX)
	if max_sz := rect.h - scale_px(ctx, 4); box_sz > max_sz {
		box_sz = max(0, max_sz)
	}
	tw: i32 = 0
	if len(cell.text) > 0 {
		w, _ := measure_w_cached(ctx, cell.text, lt_rich_name_style(ctx))
		tw = max(0, w)
	}
	gap := scale_px(ctx, LT_CHECK_GAP) if chev_w > 0 else 0
	tgap := scale_px(ctx, LT_CHECK_TEXT_GAP) if tw > 0 && box_sz > 0 else 0
	block_w := sat_add(sat_add(chev_w, gap), sat_add(box_sz, sat_add(tgap, tw)))
	avail := max(0, rect.w - 2 * pad)
	x := rect.x + pad
	switch align {
	case .Center:
		x = rect.x + pad + max(0, (avail - block_w) / 2)
	case .Right:
		x = rect.x + rect.w - pad - block_w
		if x < rect.x { x = rect.x }
	case .Left:
	}
	if chev_w > 0 {
		chev_sz := min(scale_px(ctx, LT_CHECK_CHEV), max(0, rect.h))
		chev = canvas.intersect({x, rect.y + (rect.h - chev_sz) / 2, chev_w, chev_sz}, rect)
	}
	bx := sat_add(x, sat_add(chev_w, gap))
	if box_sz > 0 {
		box = canvas.intersect({bx, rect.y + (rect.h - box_sz) / 2, box_sz, box_sz}, rect)
	}
	text_x = sat_add(bx, sat_add(box_sz, tgap))
	return
}

// lt_record_chevron records a right/down/up chevron into l.
lt_record_chevron :: proc(l: ^dl.List, rect: canvas.Rect, st: Chevron_State, col: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 || st == .None {
		return
	}
	w := f32(max(1, rect.w))
	h := f32(max(1, rect.h))
	x0, y0 := f32(rect.x), f32(rect.y)
	pts: [3][2]f32
	switch st {
	case .Right:
		pts = {{x0 + 0.35 * w, y0 + 0.25 * h}, {x0 + 0.65 * w, y0 + 0.5 * h}, {x0 + 0.35 * w, y0 + 0.75 * h}}
	case .Down:
		pts = {{x0 + 0.25 * w, y0 + 0.35 * h}, {x0 + 0.5 * w, y0 + 0.65 * h}, {x0 + 0.75 * w, y0 + 0.35 * h}}
	case .Up:
		pts = {{x0 + 0.25 * w, y0 + 0.65 * h}, {x0 + 0.5 * w, y0 + 0.35 * h}, {x0 + 0.75 * w, y0 + 0.65 * h}}
	case .None:
	}
	dl.stroke_polyline(l, pts[:], 2, col)
}

// lt_paint_chevron strokes a right/down chevron in rect.
lt_paint_chevron :: proc(c: ^canvas.Canvas, rect: canvas.Rect, st: Chevron_State, col: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 || st == .None {
		return
	}
	w := f32(max(1, rect.w))
	h := f32(max(1, rect.h))
	x0, y0 := f32(rect.x), f32(rect.y)
	pts: [3][2]f32
	switch st {
	case .Right:
		pts = {{x0 + 0.35 * w, y0 + 0.25 * h}, {x0 + 0.65 * w, y0 + 0.5 * h}, {x0 + 0.35 * w, y0 + 0.75 * h}}
	case .Down:
		pts = {{x0 + 0.25 * w, y0 + 0.35 * h}, {x0 + 0.5 * w, y0 + 0.65 * h}, {x0 + 0.75 * w, y0 + 0.35 * h}}
	case .Up:
		pts = {{x0 + 0.25 * w, y0 + 0.65 * h}, {x0 + 0.5 * w, y0 + 0.35 * h}, {x0 + 0.75 * w, y0 + 0.65 * h}}
	case .None:
	}
	canvas.stroke_polyline(c, pts[:], 2, col)
}

// lt_paint_check_cell paints chevron + tri-state box +
// optional label, mirroring paint_checkbox's box/marks.
lt_paint_check_cell :: proc(ctx: ^Context, n: ^Node, row: i32, cell: Table_Cell, rect: canvas.Rect, align: Table_Align) -> Error {
	chev, box, text_x := lt_check_layout(ctx, cell, rect, align)
	if chev.w > 0 {
		lt_record_chevron(ctx.dl, chev, cell.chevron, lt_rich_icon_color(ctx, n, row, cell))
	}
	if box.w > 0 && box.h > 0 {
		rad := min(scale_px(ctx, theme.radius_s_of(ctx.theme)), min(box.w, box.h) / 2)
		if n.c_disabled {
			dl.fill_rounded_rect(ctx.dl, box, rad, disabled_bg_of(ctx))
			paint_border(ctx, box, rad, ctx.theme.border, ctx.theme.border)
		} else if cell.check != .Unchecked {
			dl.fill_rounded_rect(ctx.dl, box, rad, ctx.theme.accent)
			paint_border(ctx, box, rad, ctx.theme.accent, ctx.theme.accent)
		} else {
			dl.fill_rounded_rect(ctx.dl, box, rad, theme.field_bg_of(ctx.theme))
			line := theme.control_outline_of(ctx.theme)
			paint_border(ctx, box, rad, line, line)
		}
		bw, bh := f32(box.w), f32(box.h)
		bx, by := f32(box.x), f32(box.y)
		mark := primary_ink(ctx, ctx.theme.accent)
		if n.c_disabled {
			mark = ctx.theme.disabled
		}
		lw := f32(max(1, scale_px(ctx, 2)))
		switch cell.check {
		case .Checked:
			pts := [3][2]f32{{bx + 0.22 * bw, by + 0.53 * bh}, {bx + 0.41 * bw, by + 0.72 * bh}, {bx + 0.78 * bw, by + 0.28 * bh}}
			dl.stroke_polyline(ctx.dl, pts[:], lw, mark)
		case .Partial:
			dl.stroke_line(ctx.dl, bx + 0.22 * bw, by + 0.5 * bh, bx + 0.78 * bw, by + 0.5 * bh, lw, mark)
		case .Unchecked:
		}
	}
	if len(cell.text) == 0 {
		return nil
	}
	pad := lt_cell_pad(ctx)
	base := baseline_for(ctx, rect, lt_rich_name_style(ctx))
	return draw_text(ctx, text_x, base, cell.text, lt_rich_name_style(ctx), lt_rich_color(ctx, n, row, cell), max(0, rect.x + rect.w - pad - text_x))
}

// lt_col_at returns the body column under x (scroll-aware
// via lt_col_rect), or -1 when x is past the last column.
lt_col_at :: proc(ctx: ^Context, n: ^Node, x: i32) -> i32 {
	for col: i32 = 0; col < lt_col_count_c(n); col += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, col)
		if ok && x >= cx && x < cx + cw {
			return col
		}
	}
	return -1
}

// lt_cell_click_at classifies a body press at (x,y) in
// (row, col): rich Check cells report .Check/.Chevron hits
// on their painted rects (queried from the committed rich
// callback, the same cell paint drew); everything else is
// a plain .Cell hit.
lt_cell_click_at :: proc(ctx: ^Context, n: ^Node, row: i32, col: i32, x: i32, y: i32) -> (Cell_Click_Part, Check_State) {
	if n.c_get_rich == nil || col < 0 || col >= lt_col_count_c(n) {
		return .Cell, .Unchecked
	}
	buf: [256]u8
	cell := n.c_get_rich(n.c_user, int(row), int(col), buf[:])
	if cell.kind != .Check {
		return .Cell, .Unchecked
	}
	cx, cw, ok := lt_col_rect(ctx, n, col)
	if !ok {
		return .Cell, cell.check
	}
	rrect := lt_row_rect(ctx, n, row)
	cell_rect := canvas.Rect{cx, rrect.y, cw, rrect.h}
	chev, box, _ := lt_check_layout(ctx, cell, cell_rect, n.c_table_cols[col].align)
	if chev.w > 0 && rect_contains(chev, x, y) {
		return .Chevron, cell.check
	}
	if box.w > 0 && rect_contains(box, x, y) {
		return .Check, cell.check
	}
	return .Cell, cell.check
}

// lt_cell_pending_set/get pack the pending cell click into
// the node's kind-scoped edit_* ints (see file header).
lt_cell_pending_set :: proc(n: ^Node, row: i32, col: i32, part: Cell_Click_Part, state: Check_State) {
	n.edit_start = row + 1
	n.edit_len = col
	n.edit_cap = i32(part) + i32(state) * 4
}

lt_cell_pending_get :: proc(n: ^Node) -> (row: int, col: int, part: Cell_Click_Part, state: Check_State, ok: bool) {
	if n.edit_start <= 0 {
		return -1, -1, .None, .Unchecked, false
	}
	return int(n.edit_start) - 1, int(n.edit_len), Cell_Click_Part(n.edit_cap % 4), Check_State(n.edit_cap / 4), true
}
