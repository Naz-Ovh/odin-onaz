#+build !js
// POLA render-audit regressions (onaz side): scrollbar lane
// reserve, search-field fixed height in a tall toolbar row,
// progress-cell trailing text, segmented active fill.
package ui

import "core:testing"
import "onaz:gfx/canvas"

@(test)
test_pola_scrollbar_lane_reserved_shrinks_content :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, sb_draw)
	view := sb_view(t, r)
	g := sb_geom(t, r)
	content_idx := find_id(&r.ctx, "content")
	testing.expect(t, content_idx >= 0, "scroll content exists")
	vw := r.ctx.nodes[view].c_rect.w
	cw := r.ctx.nodes[content_idx].c_rect.w
	testing.expect(t, cw == vw - g.lane.w, "content width shrinks by the reserved lane")
	testing.expect(t, r.ctx.nodes[content_idx].c_rect.x + cw <= g.lane.x, "content ends at the lane, never under the bar")
}

pola_fits_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_ = scroll_area(&r.ctx, "view", {grow = 1})
	_ = column(&r.ctx, "content", {gap = 4, pad = 0})
	_, _ = button(&r.ctx, "only", "Only", {})
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	_ = end(&r.ctx)
}

@(test)
test_pola_scrollbar_no_lane_when_content_fits :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, pola_fits_draw)
	view := sb_view(t, r)
	_, ok := scrollbar_geom(&r.ctx, view)
	testing.expect(t, !ok, "no scrollbar when content fits")
	content_idx := find_id(&r.ctx, "content")
	testing.expect(t, r.ctx.nodes[content_idx].c_rect.w == r.ctx.nodes[view].c_rect.w, "full-width content when no lane shows")
}

pola_toolbar_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 0, pad = 0})
	_ = row(&r.ctx, "tb", {gap = 4, pad = 0})
	_, _ = button(&r.ctx, "add", "Add", {align = .Center, style = {has_height = true, height = 32}})
	_ = separator(&r.ctx, "sep", {vertical = true, align = .Center})
	_, _ = search_field(&r.ctx, "search", "", {placeholder = "Search", style = {has_width = true, width = 120, has_height = true, height = 32}})
	_ = end(&r.ctx)
	_ = end(&r.ctx)
}

@(test)
test_pola_search_fixed_height_in_tall_row :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, pola_toolbar_draw)
	search_idx := find_id(&r.ctx, "search")
	testing.expect(t, search_idx >= 0, "search field exists")
	sr := r.ctx.nodes[search_idx].c_rect
	testing.expect(t, sr.h == 32, "search keeps its 32px Style height in a taller row")
	row_idx := find_id(&r.ctx, "tb")
	rr := r.ctx.nodes[row_idx].c_rect
	testing.expect(t, rr.h >= sr.h, "row is at least the search height")
	if rr.h > sr.h {
		testing.expect(t, sr.y == rr.y + (rr.h-sr.h)/2, "search centres against sibling buttons")
	}
	add_idx := find_id(&r.ctx, "add")
	testing.expect(t, r.ctx.nodes[add_idx].c_rect.h == 32, "sibling button stays 32px")
}

@(test)
test_pola_progress_text_prefers_pct :: proc(t: ^testing.T) {
	buf: [64]u8
	cell := Table_Cell{kind = .Progress, text = "100%", meta = "100% \u00b7 1.91 GB", frac = 1}
	got := lt_progress_text(nil, cell, buf[:])
	testing.expect(t, got == "100%", "pct text wins over long meta for the trailing label")
	cell2 := Table_Cell{kind = .Progress, meta = "12 MB/s", frac = 0.5}
	got2 := lt_progress_text(nil, cell2, buf[:])
	testing.expect(t, got2 == "12 MB/s", "meta is the fallback trailing label")
	cell3 := Table_Cell{kind = .Progress, frac = 0.42}
	got3 := lt_progress_text(nil, cell3, buf[:])
	testing.expect(t, got3 == "42%", "formatted percent when neither text nor meta is set")
}

pola_seg_labels := [3]string{"1", "4", "8"}

pola_seg_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 0, pad = 8})
	_, _, _ = segmented(&r.ctx, "seg", pola_seg_labels[:], 2, {align = .Start})
	_ = end(&r.ctx)
}

@(test)
test_pola_segmented_active_fill_visible :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, pola_seg_draw)
	seg_idx := find_id(&r.ctx, "seg")
	testing.expect(t, seg_idx >= 0, "segmented exists")
	n := &r.ctx.nodes[seg_idx]
	active_rect, ok := segm_seg_rect(&r.ctx, n, 2)
	testing.expect(t, ok, "active segment rect resolves")
	idle_rect, ok2 := segm_seg_rect(&r.ctx, n, 0)
	testing.expect(t, ok2, "idle segment rect resolves")
	ax := active_rect.x + 3
	ay := active_rect.y + active_rect.h / 2
	ix := idle_rect.x + 3
	iy := idle_rect.y + idle_rect.h / 2
	testing.expect(t, px_at(r, ax, ay) == u32(r.theme.raised), "active segment interior paints the raised fill")
	testing.expect(t, px_at(r, ix, iy) != px_at(r, ax, ay), "idle segment differs from the active fill")
	testing.expect(t, px_at(r, ix, iy) == over(r.theme.surface, r.theme.hover_weak), "idle segment shows the track fill")
	_ = canvas.Rect{}
}

disabled_ghost_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 8, pad = 8})
	_, _ = button(&r.ctx, "ghost-btn", "Disabled", {kind = .Ghost, disabled = true})
	_, _ = icon_button(&r.ctx, "ghost-ico", .Play, "Play", {kind = .Ghost, disabled = true, style = {has_width = true, width = 32, has_height = true, height = 32}})
	_, _ = button(&r.ctx, "def-btn", "Default", {disabled = true})
	_ = end(&r.ctx)
}

@(test)
test_disabled_ghost_button_no_fill_or_border :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, disabled_ghost_draw)
	bg := u32(r.theme.surface)
	for id in ([2]string{"ghost-btn", "ghost-ico"}) {
		idx := find_id(&r.ctx, id)
		testing.expect(t, idx >= 0, "disabled ghost widget exists")
		rc := r.ctx.nodes[idx].c_rect
		testing.expect(t, px_at(r, rc.x + rc.w / 2, rc.y) == bg, "disabled ghost has no top border")
		testing.expect(t, px_at(r, rc.x, rc.y + rc.h / 2) == bg, "disabled ghost has no left border")
		testing.expect(t, px_at(r, rc.x + 2, rc.y + 2) == bg, "disabled ghost interior stays transparent")
	}
	def_idx := find_id(&r.ctx, "def-btn")
	testing.expect(t, def_idx >= 0, "disabled default button exists")
	dr := r.ctx.nodes[def_idx].c_rect
	testing.expect(t, px_at(r, dr.x + dr.w / 2, dr.y) == over(r.theme.surface, faded(r.theme.line_strong)), "disabled default button keeps border")
	testing.expect(t, px_at(r, dr.x + dr.w / 2, dr.y + 2) == over(r.theme.surface, faded(r.theme.control_bg)), "disabled default button keeps its faded fill")
}

flat_table_cols := [2]Table_Column{
	{title = "A", width = 80, min_width = 40},
	{title = "B", width = 80, min_width = 40},
}

flat_table_cell :: proc(user: rawptr, row, col: int, buf: []u8) -> Table_Cell {
	_ = user
	_ = row
	_ = col
	_ = buf
	return Table_Cell{kind = .Text, text = ""}
}

flat_and_border_draw :: proc(r: ^Rig) {
	custom := canvas.rgba(0xaa, 0x33, 0x44, 0xff)
	_ = column(&r.ctx, "root", {gap = 4, pad = 4})
	_ = container(&r.ctx, "cbox", {bordered = true, pad = 4, style = {border = custom, has_height = true, height = 20}})
	_ = end(&r.ctx)
	_ = separator(&r.ctx, "csep", {style = {border = custom}})
	_, _ = table_rich(&r.ctx, "ftbl", flat_table_cols[:], 1, -1, nil, flat_table_cell, {flat = true, row_height = 44, grow = 1})
	_ = end(&r.ctx)
}

@(test)
test_flat_table_and_style_borders :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, flat_and_border_draw)
	custom := u32(canvas.rgba(0xaa, 0x33, 0x44, 0xff))
	cr := r.ctx.nodes[find_id(&r.ctx, "cbox")].c_rect
	sr := r.ctx.nodes[find_id(&r.ctx, "csep")].c_rect
	tr := r.ctx.nodes[find_id(&r.ctx, "ftbl")].c_rect
	testing.expect(t, px_at(r, cr.x + cr.w / 2, cr.y) == custom, "container uses style.border")
	testing.expect(t, px_at(r, sr.x + sr.w / 2, sr.y) == custom, "separator uses style.border")
	testing.expect(t, px_at(r, tr.x, tr.y) == u32(r.theme.surface), "flat table omits outer border")
	testing.expect(t, px_at(r, tr.x + 80, tr.y + 4) == u32(r.theme.surface), "flat table omits vertical header divider")
}

search_icon_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = search_field(&r.ctx, "sf", "", {placeholder = "Search", icon_ref = icon_ref_builtin(.Search), style = {has_width = true, width = 180, has_height = true, height = 32}})
	_ = end(&r.ctx)
}

@(test)
test_search_field_leading_icon :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, search_icon_draw)
	sr := r.ctx.nodes[find_id(&r.ctx, "sf")].c_rect
	bg := u32(r.theme.surface)
	ink_px := 0
	for y in sr.y + 6 ..< sr.y + sr.h - 6 {
		for x in sr.x + 6 ..< sr.x + 24 {
			if px_at(r, x, y) != bg {
				ink_px += 1
			}
		}
	}
	testing.expect(t, ink_px > 0, "search_field paints leading icon in left slot")
}

icon_inset_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = icon_button(&r.ctx, "ib", .Play, "Play", {kind = .Ghost, style = {has_width = true, width = 32, has_height = true, height = 32, has_pad_x = true, pad_x = 8, ink = r.theme.muted}})
	_ = end(&r.ctx)
}

@(test)
test_icon_button_pad_x_inset :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, icon_inset_draw)
	ir := r.ctx.nodes[find_id(&r.ctx, "ib")].c_rect
	bg := u32(r.theme.surface)
	// With pad_x = 8 on a 32x32 button, the outer 6px margin stays clear.
	testing.expect(t, px_at(r, ir.x + 5, ir.y + ir.h / 2) == bg, "outer margin clear with pad_x=8")
	ink_px := 0
	for y in ir.y + 8 ..< ir.y + ir.h - 8 {
		for x in ir.x + 8 ..< ir.x + ir.w - 8 {
			if px_at(r, x, y) != bg {
				ink_px += 1
			}
		}
	}
	testing.expect(t, ink_px > 0, "16px icon paints inside padded 32x32 button")
}
