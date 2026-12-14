// Rich table-cell painting (UIM M1, paint side): tile /
// thumbnail, two-line name+meta, progress bar and icon+text
// cells inside the visible row range. Text-only tables never
// reach this file (paint_table.odin keeps the old path).
package ui

import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

// lt_rich_name_style is the 13px/550 cell-name request.
lt_rich_name_style :: proc(ctx: ^Context) -> Text_Style {
	st := text_style(ctx, false)
	st.size_px = scale_px(ctx, theme.type_row_of(ctx.theme))
	st.weight = 550
	st.bold = false
	return st
}

// lt_rich_meta_style is the 11.5px muted second-line request.
lt_rich_meta_style :: proc(ctx: ^Context) -> Text_Style {
	st := text_style(ctx, false)
	st.size_px = max(1, (scale_px(ctx, 23) + 1) / 2)
	st.weight = 400
	st.bold = false
	return st
}

// lt_rich_color resolves a cell's text ink: disabled and the
// selected row win, then an explicit cell tint, then row ink.
lt_rich_color :: proc(ctx: ^Context, n: ^Node, row: i32, cell: Table_Cell) -> canvas.Color {
	if n.c_disabled {
		return ctx.theme.disabled
	}
	if row == n.c_active {
		if u32(n.c_style.ink) != 0 {
			return n.c_style.ink
		}
		if u32(n.c_style.bg) != 0 {
			// Custom wash: normal ink (cell tint still applies).
			if u32(cell.tint) != 0 {
				return cell.tint
			}
			return ctx.theme.text
		}
		return primary_ink(ctx, ctx.theme.accent)
	}
	if u32(cell.tint) != 0 {
		return cell.tint
	}
	return ctx.theme.text
}

// lt_rich_icon_color is the grey leading-glyph ink.
lt_rich_icon_color :: proc(ctx: ^Context, n: ^Node, row: i32, cell: Table_Cell) -> canvas.Color {
	if n.c_disabled {
		return ctx.theme.disabled
	}
	if row == n.c_active {
		if u32(n.c_style.ink) != 0 {
			return n.c_style.ink
		}
		if u32(n.c_style.bg) != 0 {
			if u32(cell.tint) != 0 {
				return cell.tint
			}
			return ctx.theme.muted
		}
		return primary_ink(ctx, ctx.theme.accent)
	}
	if u32(cell.tint) != 0 {
		return cell.tint
	}
	return ctx.theme.muted
}

// lt_tile_label_of derives up to 3 upper-case letters from a
// file name extension when the cell carries no tile label.
lt_tile_label_of :: proc(text: string) -> string {
	start := len(text)
	for i := len(text) - 1; i >= 0; i -= 1 {
		if text[i] == '.' {
			start = i + 1
			break
		}
		if text[i] == '/' {
			break
		}
	}
	file_word := "FILE"
	if start >= len(text) {
		if len(text) == 0 {
			return ""
		}
		return file_word[:min(4, len(text))]
	}
	n := min(3, len(text) - start)
	return text[start:start + n]
}

// lt_paint_tile paints the coloured type tile (or the cell
// thumbnail when valid) at the cell's left pad inset and
// returns the x where following text starts.
lt_paint_tile :: proc(ctx: ^Context, n: ^Node, row: i32, cell: Table_Cell, rect: canvas.Rect) -> i32 {
	pad := lt_cell_pad(ctx)
	box_h := clamp(rect.h - scale_px(ctx, 6), scale_px(ctx, 14), scale_px(ctx, 32))
	if rect.h <= scale_px(ctx, 10) {
		box_h = max(1, rect.h - scale_px(ctx, 2))
	}
	box := canvas.Rect{rect.x + pad, rect.y + (rect.h - box_h) / 2, box_h, box_h}
	rad := scale_px(ctx, theme.radius_s_of(ctx.theme))
	rad = min(rad, box_h / 2)
	c := &ctx.surface
	if image_view_valid(cell.img.pixels, cell.img.width, cell.img.height, cell.img.stride) {
		stride := image_eff_stride(cell.img.width, cell.img.stride)
		src := canvas.Rect{0, 0, cell.img.width, cell.img.height}
		canvas.blit_scaled_rounded(c, box, canvas.corners_all(rad), cell.img.pixels,
			cell.img.width, cell.img.height, stride, src, .Bilinear)
	} else {
		fill := cell.tile_color
		if u32(fill) == 0 {
			fill = theme.tile_color(ctx.theme, .General)
		}
		if n.c_bordered {
			bg := blend_color(ctx.theme.surface, fill, 0.15)
			bd := blend_color(ctx.theme.surface, fill, 0.30)
			canvas.fill_rounded_rect(c, box, rad, bg)
			paint_border(ctx, box, rad, bd, bd)
		} else {
			canvas.fill_rounded_rect(c, box, rad, fill)
		}
		label := cell.tile_label
		if len(label) == 0 {
			label = lt_tile_label_of(cell.text)
		}
		lcol := fill if n.c_bordered else canvas.Color(0xffffffff)
		lt_paint_tile_label(ctx, box, label, lcol)
	}
	_ = row
	return box.x + box.w + scale_px(ctx, 8)
}

// lt_paint_tile_label centres the tile's 2-3 letters in box.
lt_paint_tile_label :: proc(ctx: ^Context, box: canvas.Rect, label: string, col := canvas.Color(0xffffffff)) {
	if len(label) == 0 || box.w <= 0 || box.h <= 0 {
		return
	}
	style := text_style(ctx, false)
	style.size_px = scale_px(ctx, 10)
	style.weight = 600
	style.bold = true
	tw, _ := measure_w_cached(ctx, label, style)
	asc, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	tx := box.x + max(0, (box.w - max(0, tw)) / 2)
	base := box.y + asc + max(0, (box.h - line_h) / 2)
	_ = draw_text(ctx, tx, base, label, style, col, max(0, box.x + box.w - tx))
}

// lt_paint_two_line paints name (13/550) over meta (11.5 muted)
// as a block starting at tx; avail bounds both lines.
lt_paint_two_line :: proc(ctx: ^Context, n: ^Node, row: i32, cell: Table_Cell, tx: i32, avail: i32, rect: canvas.Rect) -> Error {
	name_st := lt_rich_name_style(ctx)
	meta_st := lt_rich_meta_style(ctx)
	nasc, _, nline := ctx.text.metrics(ctx.text.ctx, name_st)
	masc, _, mline := ctx.text.metrics(ctx.text.ctx, meta_st)
	gap := scale_px(ctx, 1)
	total := nline
	if len(cell.meta) > 0 {
		total = sat_add(total, sat_add(gap, mline))
	}
	top := rect.y + max(0, (rect.h - total) / 2)
	ink := lt_rich_color(ctx, n, row, cell)
	err := draw_text(ctx, tx, top + nasc, cell.text, name_st, ink, avail)
	if len(cell.meta) == 0 {
		return err
	}
	mcol := ctx.theme.muted
	if n.c_disabled {
		mcol = ctx.theme.disabled
	} else if row == n.c_active {
		mcol = lt_sel_ink(ctx, n, ctx.theme.muted)
	}
	if merr := draw_text(ctx, tx, top + nline + gap + masc, cell.meta, meta_st, mcol, avail); merr != nil && err == nil {
		err = merr
	}
	return err
}

// lt_two_line_x places a two-line block per column alignment.
lt_two_line_x :: proc(ctx: ^Context, cell: Table_Cell, rect: canvas.Rect, align: Table_Align) -> (i32, i32) {
	pad := lt_cell_pad(ctx)
	nw, _ := measure_w_cached(ctx, cell.text, lt_rich_name_style(ctx))
	mw: i32 = 0
	if len(cell.meta) > 0 {
		mw, _ = measure_w_cached(ctx, cell.meta, lt_rich_meta_style(ctx))
	}
	block := max(0, nw)
	if len(cell.meta) > 0 {
		block = max(block, max(0, mw))
	}
	avail := max(0, rect.w - 2 * pad)
	switch align {
	case .Center:
		return rect.x + pad + max(0, (avail - block) / 2), avail
	case .Right:
		return rect.x + rect.w - pad - block, avail
	case .Left:
		return rect.x + pad, avail
	}
	return rect.x + pad, avail
}

// lt_progress_text is the trailing progress text: the cell
// text when set (the percent, e.g. "100%"), else the cell
// meta when set, else the formatted percent into buf. The
// short percent sizes the bar track (cell width minus text
// width); a long meta ("100% · 1.91 GB") would squeeze the
// bar to a stub, so it stays secondary text for other kinds.
lt_progress_text :: proc(ctx: ^Context, cell: Table_Cell, buf: []u8) -> string {
	_ = ctx
	if len(cell.text) > 0 {
		return cell.text
	}
	if len(cell.meta) > 0 {
		return cell.meta
	}
	pct := i32(clamp(cell.frac, 0, 1) * 100 + 0.5)
	n := count_format(buf, pct)
	if n < len(buf) {
		buf[n] = '%'
		n += 1
	}
	return string(buf[:n])
}

// lt_paint_progress_stacked paints pct + meta above a full-width 4px bar.
lt_paint_progress_stacked :: proc(ctx: ^Context, n: ^Node, cell: Table_Cell, rect: canvas.Rect, buf: []u8) -> Error {
	pad := lt_cell_pad(ctx)
	pct_st := text_style(ctx, false)
	pct_st.size_px = max(1, scale_px(ctx, 11))
	pct_st.weight = 600
	meta_st := pct_st
	meta_st.weight = 400
	asc, _, line_h := ctx.text.metrics(ctx.text.ctx, pct_st)
	gap := max(1, scale_px(ctx, 4))
	bar_h := min(rect.h, max(1, scale_px(ctx, 4)))
	total_h := sat_add(line_h, sat_add(gap, bar_h))
	top := rect.y + max(0, (rect.h - total_h) / 2)
	inner_w := max(0, rect.w - 2 * pad)
	err: Error = nil
	pct_txt := cell.text
	if len(pct_txt) == 0 && len(cell.meta) == 0 {
		pct_txt = lt_progress_text(ctx, cell, buf)
	}
	pct_col := ctx.theme.disabled if n.c_disabled else ctx.theme.text
	meta_col := ctx.theme.disabled if n.c_disabled else ctx.theme.muted
	if len(pct_txt) > 0 && len(cell.meta) > 0 {
		mw, _ := measure_w_cached(ctx, cell.meta, meta_st)
		mw = max(0, min(mw, inner_w))
		pw := max(0, inner_w - mw - scale_px(ctx, 6))
		err = draw_text(ctx, rect.x + pad, top + asc, pct_txt, pct_st, pct_col, pw)
		if merr := draw_text(ctx, rect.x + rect.w - pad - mw, top + asc, cell.meta, meta_st, meta_col, mw); merr != nil && err == nil {
			err = merr
		}
	} else if len(pct_txt) > 0 {
		err = draw_text(ctx, rect.x + pad, top + asc, pct_txt, pct_st, pct_col, inner_w)
	} else if len(cell.meta) > 0 {
		err = draw_text(ctx, rect.x + pad, top + asc, cell.meta, meta_st, meta_col, inner_w)
	}
	if inner_w > 0 {
		bar := canvas.Rect{rect.x + pad, top + line_h + gap, inner_w, bar_h}
		rad := min(scale_px(ctx, ctx.theme.radius), bar_h / 2)
		canvas.fill_rounded_rect(&ctx.surface, bar, rad, ctx.theme.hover)
		fw := i32(f32(inner_w) * clamp(cell.frac, 0, 1))
		if fw > 0 {
			fr := bar
			fr.w = fw
			fill := cell.tint if u32(cell.tint) != 0 else ctx.theme.accent
			if n.c_disabled {
				fill = ctx.theme.disabled
			}
			canvas.fill_rounded_rect(&ctx.surface, fr, rad, fill)
		}
	}
	return err
}

// lt_paint_progress_cell paints the thin bar plus trailing text.
lt_paint_progress_cell :: proc(ctx: ^Context, n: ^Node, row: i32, cell: Table_Cell, rect: canvas.Rect, buf: []u8) -> Error {
	if n.c_bordered && rect.h >= scale_px(ctx, 36) {
		return lt_paint_progress_stacked(ctx, n, cell, rect, buf)
	}
	pad := lt_cell_pad(ctx)
	style := lt_rich_name_style(ctx)
	text := lt_progress_text(ctx, cell, buf)
	tw: i32 = 0
	if len(text) > 0 {
		w, _ := measure_w_cached(ctx, text, style)
		tw = max(0, w)
	}
	gap := scale_px(ctx, 8)
	bar_w := max(0, rect.w - 2 * pad - tw - gap)
	if tw == 0 {
		bar_w = max(0, rect.w - 2 * pad)
	}
	bar_h := min(rect.h, max(1, scale_px(ctx, 4)))
	bar := canvas.Rect{rect.x + pad, rect.y + (rect.h - bar_h) / 2, bar_w, bar_h}
	c := &ctx.surface
	if bar_w > 0 {
		rad := min(scale_px(ctx, ctx.theme.radius), bar_h / 2)
		canvas.fill_rounded_rect(c, bar, rad, ctx.theme.track)
		fw := i32(f32(bar_w) * clamp(cell.frac, 0, 1))
		if fw > 0 {
			fr := bar
			fr.w = fw
			fill := ctx.theme.accent
			if n.c_disabled {
				fill = ctx.theme.disabled
			} else if row == n.c_active {
				fill = lt_sel_ink(ctx, n, ctx.theme.accent)
			}
			canvas.fill_rounded_rect(c, fr, rad, fill)
		}
	}
	if tw == 0 {
		return nil
	}
	tx := rect.x + rect.w - pad - tw
	base := baseline_for(ctx, rect, style)
	return draw_text(ctx, tx, base, text, style, lt_rich_color(ctx, n, row, cell), tw)
}

// lt_paint_rich_cell paints one structured cell.
lt_paint_rich_cell :: proc(ctx: ^Context, n: ^Node, row: i32, cell: Table_Cell, rect: canvas.Rect, align: Table_Align, buf: []u8) -> Error {
	pad := lt_cell_pad(ctx)
	switch cell.kind {
	case .Text:
		return lt_draw_cell(ctx, rect, cell.text, lt_rich_name_style(ctx), lt_rich_color(ctx, n, row, cell), align)
	case .Progress:
		return lt_paint_progress_cell(ctx, n, row, cell, rect, buf)
	case .Check:
		return lt_paint_check_cell(ctx, n, row, cell, rect, align)
	case .Icon_Text:
		size := min(scale_px(ctx, 16), max(0, rect.h - 2 * scale_px(ctx, 2)))
		tx := rect.x + pad
		if size > 0 && !icon_ref_empty(cell.icon_ref) {
			draw_icon_ref(&ctx.surface, cell.icon_ref, tx, rect.y + (rect.h - size) / 2, size, lt_rich_icon_color(ctx, n, row, cell))
			tx += size + scale_px(ctx, 6)
		}
		base := baseline_for(ctx, rect, lt_rich_name_style(ctx))
		return draw_text(ctx, tx, base, cell.text, lt_rich_name_style(ctx), lt_rich_color(ctx, n, row, cell), max(0, rect.x + rect.w - pad - tx))
	case .Two_Line:
		tx, avail := lt_two_line_x(ctx, cell, rect, align)
		return lt_paint_two_line(ctx, n, row, cell, tx, avail, rect)
	case .Tile:
		tx := lt_paint_tile(ctx, n, row, cell, rect)
		avail := max(0, rect.x + rect.w - pad - tx)
		if len(cell.meta) > 0 {
			return lt_paint_two_line(ctx, n, row, cell, tx, avail, rect)
		}
		base := baseline_for(ctx, rect, lt_rich_name_style(ctx))
		return draw_text(ctx, tx, base, cell.text, lt_rich_name_style(ctx), lt_rich_color(ctx, n, row, cell), avail)
	}
	return nil
}

// lt_paint_rich_row_cells paints one visible row's rich cells.
lt_paint_rich_row_cells :: proc(ctx: ^Context, n: ^Node, row: i32, rrect: canvas.Rect, buf: ^[256]u8) -> Error {
	var_err: Error = nil
	count := lt_col_count_c(n)
	for col: i32 = 0; col < count; col += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, col)
		if !ok {
			continue
		}
		cell := canvas.Rect{cx, rrect.y, cw, rrect.h}
		rich := n.c_get_rich(n.c_user, int(row), int(col), buf[:])
		if e := lt_paint_rich_cell(ctx, n, row, rich, cell, n.c_table_cols[col].align, buf[:]); e != nil && var_err == nil {
			var_err = e
		}
	}
	return var_err
}
