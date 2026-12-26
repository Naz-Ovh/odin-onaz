#+build !js
// UIF regression tests: no-selection semantics, selection-row
// style paint, tile/hint baselines, the horizontal scroll
// lane catch-22, text-field icon/radius/heights, and visible
// a11y rows/cells. Shared rigs from ui_test/list_table_test/
// a11y_test (same package).
package ui

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

@(test)
test_uif_clamp_sel_negative_means_none :: proc(t: ^testing.T) {
	testing.expect_value(t, lt_clamp_sel(-1, 5), i32(-1))
	testing.expect_value(t, lt_clamp_sel(-99, 5), i32(-1))
	testing.expect_value(t, lt_clamp_sel(-1, 0), i32(-1))
	testing.expect_value(t, lt_clamp_sel(0, 5), i32(0))
	testing.expect_value(t, lt_clamp_sel(99, 5), i32(4))
}

@(test)
test_uif_no_selection_keyboard_starts_at_edges :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	st.sel = -1
	lt_frame_list(t, r, &st)
	testing.expect_value(t, st.sel, -1)
	idx := lt_idx(t, r, "list")
	testing.expect_value(t, r.ctx.nodes[idx].c_active, i32(-1))
	r.ctx.focus_idx = idx
	r.ctx.focus_gen = r.ctx.nodes[idx].generation
	testing.expect(t, v1_key(t, r, .Down), "Down from no selection handled")
	lt_frame_list(t, r, &st)
	testing.expect(t, st.sel == 0 && st.res.changed, "Down from none selects row 0")
	st.sel = -1
	lt_frame_list(t, r, &st)
	testing.expect_value(t, st.sel, -1)
	testing.expect(t, v1_key(t, r, .Up), "Up from no selection handled")
	lt_frame_list(t, r, &st)
	testing.expect(t, st.sel == 9999 && st.res.changed, "Up from none selects last row")
}

@(test)
test_uif_sel_ink_resolution :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	n: Node
	n.c_active = 2
	wash := canvas.Color(0x33204080)
	testing.expect_value(t, lt_row_color(&r.ctx, &n, 2), r.theme.text)
	testing.expect_value(t, lt_sel_fill(&r.ctx, &n), r.theme.accent_sel)
	n.c_style.bg = wash
	testing.expect_value(t, lt_row_color(&r.ctx, &n, 2), r.theme.text)
	testing.expect_value(t, lt_sel_fill(&r.ctx, &n), wash)
	n.c_style.ink = canvas.Color(0xff102030)
	testing.expect_value(t, lt_row_color(&r.ctx, &n, 2), canvas.Color(0xff102030))
	testing.expect_value(t, lt_row_color(&r.ctx, &n, 1), r.theme.text)
}

uif_frame_table_styled :: proc(t: ^testing.T, r: ^Rig, st: ^LT_App) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "uif table begin")
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	st.tres = table(&r.ctx, st.cols[:], st.rows, &st.sel, st, lt_get_cell, {
		id = "table",
		grow = 1,
		style = {bg = canvas.Color(0xff204080), border = canvas.Color(0xff112233)},
		sel_marker_w = 3,
	})
	end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "uif table commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "uif table ack")
	}
}

@(test)
test_uif_sel_style_paint_pixels :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	st.rows = 3
	st.sel = 1
	st.cols[0].width = 40
	st.cols[1].width = 40
	st.cols[2].width = 40
	uif_frame_table_styled(t, r, &st)
	idx := lt_idx(t, r, "table")
	n := &r.ctx.nodes[idx]
	testing.expect_value(t, u32(n.c_style.bg), u32(canvas.Color(0xff204080)))
	testing.expect_value(t, n.c_mark_w, i32(3))
	rrect := lt_row_rect(&r.ctx, n, 1)
	mid_y := rrect.y + rrect.h / 2
	fill_px := r.pixels[mid_y * 200 + (rrect.x + rrect.w - 2)]
	testing.expect_value(t, fill_px, u32(canvas.Color(0xff204080)))
	marker_px := r.pixels[mid_y * 200 + (rrect.x + 1)]
	testing.expect_value(t, marker_px, u32(canvas.Color(0xff112233)))
}

@(test)
test_uif_tile_label_baseline_centred :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	r.ctx.surface = rig_canvas(r)
	box := canvas.Rect{20, 20, 32, 20}
	dl.begin(&r.dl, 200, 200)
	lt_paint_tile_label(&r.ctx, box, "MP4")
	cb := Ui_Dl_Text_State{ctx = &r.ctx}
	rects := [1]canvas.Rect{box}
	testing.expect(t, dl.paint(&r.dl, &r.ctx.surface, rects[:], ui_dl_text_proc, &cb) == .None)
	dl.commit(&r.dl)
	sty := text_style(&r.ctx, false)
	sty.size_px = scale_px(&r.ctx, 10)
	sty.weight = 600
	sty.bold = true
	asc_t, desc_t, line_t := r.ctx.text.metrics(r.ctx.text.ctx, sty)
	_ = desc_t
	min_y: i32 = -1
	for y in box.y..<box.y + box.h {
		for x in box.x..<box.x + box.w {
			if r.pixels[y * 200 + x] == 0xffffffff {
				if min_y < 0 {
					min_y = y
				}
			}
		}
	}
	// Centred baseline (ascent slot): glyph top = box.y +
	// ascent + (box.h - line) / 2 - glyph_h (fake_draw block).
	exp_top := box.y + asc_t + max(0, (box.h - line_t) / 2) - max(1, sty.size_px * 2 / 3)
	testing.expect_value(t, min_y, exp_top)
}

uif_draw_search_hint :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	query: strings.Builder
	_ = search_field(&r.ctx, &query, {id = "s", placeholder = "Search", hint = "Ctrl K", grow = 1})
	end(&r.ctx)
}

@(test)
test_uif_search_hint_baseline_centred :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, uif_draw_search_hint)
	idx := find_id(&r.ctx, "s")
	testing.expect(t, idx >= 0, "search field exists")
	chip, ok := search_hint_rect(&r.ctx, &r.ctx.nodes[idx])
	testing.expect(t, ok && chip.h > 0, "hint chip rect")
	faint := u32(theme.faint_of(&r.theme))
	min_y: i32 = -1
	for y in chip.y..<chip.y + chip.h {
		for x in chip.x..<chip.x + chip.w {
			if u32(r.pixels[y * 200 + x]) == faint {
				if min_y < 0 {
					min_y = y
				}
			}
		}
	}
	// Chip h 18, 10px style: ascent 8, line 12, glyph 6 tall:
	// top = chip.y + (18 - 12) / 2 + 8 - 6.
	testing.expect_value(t, min_y, chip.y + 5)
}

uif_draw_scroll_narrow :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	scroll_area(&r.ctx, {id = "view", grow = 1})
	column(&r.ctx, {id = "content", gap = 4, pad = 0})
	for _ in 0..<14 {
		label(&r.ctx, "Filler", {align = .Start})
	}
	end(&r.ctx)
	end(&r.ctx)
	end(&r.ctx)
}

uif_draw_scroll_wide :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	scroll_area(&r.ctx, {id = "view", grow = 1})
	column(&r.ctx, {id = "content", gap = 4, pad = 0})
	label(&r.ctx, "Wide", {id = "wide-lab", align = .Start, style = {width = 400}})
	end(&r.ctx)
	end(&r.ctx)
	end(&r.ctx)
}

@(test)
test_uif_scroll_h_lane_only_on_h_overflow :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, uif_draw_scroll_narrow)
	idx := find_id(&r.ctx, "view")
	testing.expect(t, idx >= 0, "scroll view exists")
	_, vok := scrollbar_geom(&r.ctx, idx)
	testing.expect(t, vok, "vertical lane shows on vertical overflow")
	_, hok := h_scrollbar_geom(&r.ctx, idx)
	testing.expect(t, !hok, "no horizontal lane without horizontal overflow")
	testing.expect_value(t, h_max_scroll(&r.ctx, &r.ctx.nodes[idx]), i32(0))
	testing.expect(t, !h_has_lane(&r.ctx, &r.ctx.nodes[idx]), "h_has_lane agrees")

	r2 := rig_make(t)
	defer rig_free(r2)
	rig_frame(t, r2, uif_draw_scroll_wide)
	idx2 := find_id(&r2.ctx, "view")
	_, hok2 := h_scrollbar_geom(&r2.ctx, idx2)
	testing.expect(t, hok2, "horizontal lane shows on genuine width overflow")
}

uif_draw_fields :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	buf: [3][8]u8
	texts: [3]strings.Builder
	for &b, i in texts {
		b = strings.builder_from_bytes(buf[i][:])
		strings.write_string(&b, "abc")
	}
	_ = text_field(&r.ctx, &texts[0], {id = "f-icon", placeholder = "Name", icon = canvas.Icon.Search})
	_ = text_field(&r.ctx, &texts[1], {id = "f-plain", placeholder = "Name"})
	_ = text_field(&r.ctx, &texts[2], {id = "f-square", placeholder = "Name", style = {radius = 0}})
	_ = select_button(&r.ctx, "Downloads", {id = "sel"})
	_ = button(&r.ctx, "Go", {id = "btn"})
	end(&r.ctx)
}

@(test)
test_uif_text_field_icon_radius_heights :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	r.theme.radius_m = 14
	rig_frame(t, r, uif_draw_fields)
	fi := find_id(&r.ctx, "f-icon")
	fp := find_id(&r.ctx, "f-plain")
	fs := find_id(&r.ctx, "f-square")
	sel := find_id(&r.ctx, "sel")
	btn := find_id(&r.ctx, "btn")
	testing.expect(t, fi >= 0 && fp >= 0 && fs >= 0 && sel >= 0 && btn >= 0, "field specimens exist")
	testing.expect(t, r.ctx.nodes[fi].c_icon_ref == canvas.Icon.Search, "icon ref committed")
	slot := icon_slot_w(&r.ctx, r.ctx.nodes[fi].c_icon_ref, 16)
	testing.expect(t, slot > 0, "icon slot reserved")
	testing.expect_value(t, r.ctx.nodes[fi].pref_w - r.ctx.nodes[fp].pref_w, slot)
	fh := r.ctx.nodes[fi].c_rect.h
	testing.expect_value(t, r.ctx.nodes[fp].c_rect.h, fh)
	testing.expect_value(t, r.ctx.nodes[sel].c_rect.h, fh)
	testing.expect_value(t, r.ctx.nodes[btn].c_rect.h, scale_px(&r.ctx, 24))
	testing.expect_value(t, fh, scale_px(&r.ctx, 28))
	// Radius: the default field paints the radius_m token (14px
	// corner stays clear of the border), a radius-0 style field
	// has a square border corner.
	frect := r.ctx.nodes[fp].c_rect
	corner := r.pixels[frect.y * 200 + frect.x]
	testing.expect(t, corner != u32(r.theme.border), "default field corner clear at radius_m")
	srect := r.ctx.nodes[fs].c_rect
	scorn := r.pixels[srect.y * 200 + srect.x]
	testing.expect_value(t, scorn, u32(r.theme.line_strong))
}

uif_get_row :: proc(user: rawptr, row: int, buf: []u8) -> string {
	_ = user
	return lt_fmt(buf, "Row", row, "", 0, false)
}

uif_get_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string {
	_ = user
	return lt_fmt(buf, "R", row, "C", col, true)
}

uif_draw_a11y_lt :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 4})
	list_sel, table_sel := 2, 1
	_ = list(&r.ctx, 5, &list_sel, nil, uif_get_row, {id = "lst"})
	_ = table(&r.ctx, a11y_cols[:], 5, &table_sel, nil, uif_get_cell, {id = "tbl"})
	end(&r.ctx)
}

uif_a11y_rows_of :: proc(ctx: ^Context, parent: A11y_Id) -> (count: int, first_row: i32) {
	first_row = -1
	for e in a11y_snapshot(ctx) {
		if e.parent == parent && e.role == .Row {
			count += 1
			if first_row < 0 {
				first_row = e.sub_index
			}
		}
	}
	return
}

@(test)
test_uif_a11y_visible_rows_and_cells :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	a11y_frame(t, r, uif_draw_a11y_lt)
	testing.expect(t, !r.ctx.a11y_overflow, "snapshot fits the pool")

	lst, _ := a11y_by_widget(&r.ctx, "lst")
	lfirst, llast := lt_visible_range(&r.ctx, &r.ctx.nodes[find_id(&r.ctx, "lst")])
	lrow_count, _ := uif_a11y_rows_of(&r.ctx, lst.id)
	testing.expect_value(t, lrow_count, int(llast - lfirst))
	lrow2, ok2 := a11y_child_at(&r.ctx, lst.id, 2)
	testing.expect(t, ok2 && lrow2.role == .Row, "list row 2 entry")
	testing.expect_value(t, lrow2.name, "Row2")
	testing.expect(t, lrow2.has_value_num && lrow2.value_num == 2 && lrow2.max_val == 4, "row index/count values")
	testing.expect(t, .Selected in lrow2.states, "selected list row state")
	testing.expect(t, .Press in lrow2.actions, "row press offered")

	tbl, _ := a11y_by_widget(&r.ctx, "tbl")
	h0, _ := a11y_child_at(&r.ctx, tbl.id, 0)
	testing.expect_value(t, h0.role, A11y_Role.Column_Header)
	// sub 1 is also the second header; find the row by scan.
	row1: A11y_Node
	found_row := false
	for e in a11y_snapshot(&r.ctx) {
		if e.parent == tbl.id && e.role == .Row && e.sub_index == 1 {
			row1 = e
			found_row = true
		}
	}
	testing.expect(t, found_row, "table row 1 entry")
	testing.expect_value(t, row1.name, "R1C0, R1C1")
	testing.expect(t, .Selected in row1.states, "selected table row state")
	cells := 0
	cell0_name := ""
	for e in a11y_snapshot(&r.ctx) {
		if e.parent == row1.id && e.role == .Cell {
			cells += 1
			if e.sub_index == 0 {
				cell0_name = e.name
				testing.expect_value(t, e.bounds.w, i32(80))
				testing.expect_value(t, e.bounds.y, row1.bounds.y)
			}
		}
	}
	testing.expect_value(t, cells, 2)
	testing.expect_value(t, cell0_name, "R1C0")

	// Pressing a row entry selects that row on the next frame.
	row3: A11y_Node
	for e in a11y_snapshot(&r.ctx) {
		if e.parent == tbl.id && e.role == .Row && e.sub_index == 3 {
			row3 = e
		}
	}
	okp, _ := a11y_invoke(&r.ctx, row3.id, .Press)
	testing.expect(t, okp, "row press invoked")
	a11y_frame(t, r, uif_draw_a11y_lt)
	tn := &r.ctx.nodes[find_id(&r.ctx, "tbl")]
	testing.expect_value(t, tn.c_active, i32(3))
}

uif_draw_a11y_none :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 4})
	sel := -1
	_ = list(&r.ctx, 5, &sel, nil, uif_get_row, {id = "lst"})
	end(&r.ctx)
}

@(test)
test_uif_a11y_no_selection_parent_quiet :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	a11y_frame(t, r, uif_draw_a11y_none)
	lst, _ := a11y_by_widget(&r.ctx, "lst")
	testing.expect(t, !lst.has_value_num, "no numeric selection without a row")
	count, _ := uif_a11y_rows_of(&r.ctx, lst.id)
	testing.expect(t, count > 0, "rows still materialized")
	for e in a11y_snapshot(&r.ctx) {
		if e.parent == lst.id && e.role == .Row {
			testing.expect(t, .Selected not_in e.states, "no row selected")
		}
	}
}

@(test)
test_uif_selected_table_row_reaches_the_frame :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	st.rows, st.sel = 3, 1
	for &c in st.cols {
		c.width = 40
	}
	uif_frame_table_styled(t, r, &st)
	n := &r.ctx.nodes[lt_idx(t, r, "table")]
	testing.expect(t, h_content_w(&r.ctx, n) < n.c_rect.w - 8, "the columns leave room on the right")
	row := lt_row_rect(&r.ctx, n, 1)
	testing.expect_value(t, row.x + row.w, n.c_rect.x + n.c_rect.w - lt_lane_w(&r.ctx, n))
	bw := scale_px(&r.ctx, BORDER_W)
	y := row.y + row.h / 2
	left := px_at(r, n.c_rect.x + bw + 5, y)
	testing.expect(t, px_at(r, row.x + row.w - bw - 1, y) == left, "the fill ends at the frame, not at the last column")
}
