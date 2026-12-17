#+build !js
// UIS: per-widget Style overrides (zero = shipped look) and
// the refresh primitives (chip, segmented, select, nav row,
// toggle switch, settings card/row, leading-icon button).
package ui

import "core:testing"
import "onaz:gfx/canvas"

@(test)
test_uis_zero_style_is_shipped_look :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = button(&r.ctx, "plain", "Same")
		_, _ = button(&r.ctx, "zero", "Same", {style = {}})
		_ = label(&r.ctx, "lplain", "Text")
		_ = label(&r.ctx, "lzero", "Text", {style = {}})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	b1 := r.ctx.nodes[find_id(&r.ctx, "plain")].c_rect
	b2 := r.ctx.nodes[find_id(&r.ctx, "zero")].c_rect
	testing.expect(t, b1.w == b2.w && b1.h == b2.h, "zero-style button size equals plain")
	l1 := r.ctx.nodes[find_id(&r.ctx, "lplain")].c_rect
	l2 := r.ctx.nodes[find_id(&r.ctx, "lzero")].c_rect
	testing.expect(t, l1.w == l2.w && l1.h == l2.h, "zero-style label size equals plain")
	// Interior pixels match at the same relative offset.
	testing.expect(t, px_at(r, b1.x + 2, b1.y + 2) == px_at(r, b2.x + 2, b2.y + 2), "zero-style interior matches plain")
}

@(test)
test_uis_style_size_radius_bg :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	custom_bg := canvas.Color(0xff_20_40_80)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = button(&r.ctx, "fixed", "Go", {style = {width = 120, height = 32, radius = 8, bg = canvas.Color(0xff_20_40_80), has_width = true, has_height = true, has_radius = true}, align = .Start})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	rect := r.ctx.nodes[find_id(&r.ctx, "fixed")].c_rect
	testing.expect(t, rect.w == 120 && rect.h == 32, "style fixes button size")
	testing.expect(t, px_at(r, rect.x + 4, rect.y + rect.h / 2) == u32(custom_bg), "style bg fills interior")
	testing.expect(t, px_at(r, rect.x + 1, rect.y + 1) != u32(custom_bg), "style radius cuts the corner")
	// Pad override widens a plain button.
	draw_pad :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = button(&r.ctx, "plain", "Go", {align = .Start})
		_, _ = button(&r.ctx, "padded", "Go", {align = .Start, style = {pad_x = 24, has_pad_x = true}})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw_pad)
	pw := r.ctx.nodes[find_id(&r.ctx, "plain")].c_rect.w
	pdw := r.ctx.nodes[find_id(&r.ctx, "padded")].c_rect.w
	testing.expect(t, pdw > pw, "style pad_x widens the button")
}

@(test)
test_uis_style_font_and_ink :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	ink := canvas.Color(0xff_c0_30_30)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = label(&r.ctx, "small", "Title")
		_ = label(&r.ctx, "big", "Title", {style = {font_size = 20, font_weight = 650, ink = canvas.Color(0xff_c0_30_30)}})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	small := r.ctx.nodes[find_id(&r.ctx, "small")]
	big := r.ctx.nodes[find_id(&r.ctx, "big")]
	testing.expect(t, big.c_rect.h > small.c_rect.h, "style font_size grows the label")
	testing.expect(t, count_px(r, big.c_rect, ink) > 0, "style ink paints the glyphs")
	st := committed_style(&r.ctx, &big, false)
	testing.expect(t, st.weight == 650 && st.bold, "style weight reaches the text request")
}

@(test)
test_uis_chip_click_and_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		if c, _ := chip(&r.ctx, "chip", "All", {selected = r.step == 1, count = 8, show_count = true}); c {
			r.step = 1
		}
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	rect := r.ctx.nodes[find_id(&r.ctx, "chip")].c_rect
	testing.expect(t, rect.h == 28, "chip height is the design 28")
	cx, cy := center_of(rect)
	click(t, r, cx, cy)
	rig_frame(t, r, draw)
	testing.expect(t, r.step == 1, "chip clicked once")
	rig_frame(t, r, draw)
	rect2 := r.ctx.nodes[find_id(&r.ctx, "chip")].c_rect
	testing.expect(t, px_at(r, rect2.x + rect2.h / 2, rect2.y + 3) != u32(r.theme.surface), "selected chip interior tinted (accent_weak blended)")
}

@(test)
test_uis_segmented_click :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		labels := [3]string{"List", "Grid", "Map"}
		_ = column(&r.ctx, "root", {pad = 8})
		na, ch, _ := segmented(&r.ctx, "seg", labels[:], r.step, {align = .Start})
		if ch {
			r.step = na
		}
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	rect := r.ctx.nodes[find_id(&r.ctx, "seg")].c_rect
	testing.expect(t, rect.h == 28, "segmented height 28")
	click(t, r, rect.x + rect.w - 6, rect.y + rect.h / 2)
	rig_frame(t, r, draw)
	testing.expect(t, r.step == 2, "last segment activated")
	n := &r.ctx.nodes[find_id(&r.ctx, "seg")]
	testing.expect(t, n.c_active == 2, "segmented committed active is last")
}

@(test)
test_uis_switch_select_nav_clicks :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		if ch, _ := toggle_switch(&r.ctx, "sw", "", r.step == 1, {}); ch {
			r.step = 1
		}
		if c, _ := select_button(&r.ctx, "sel", "Downloads", {}); c {
			r.step = 2
		}
		if c, _ := nav_row(&r.ctx, "nav", "All downloads", .Files, r.step == 3, {count = 8, show_count = true, has_icon = true}); c {
			r.step = 3
		}
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	sw := r.ctx.nodes[find_id(&r.ctx, "sw")].c_rect
	testing.expect(t, sw.h == 21, "switch height is the design 21")
	cx, cy := center_of(sw)
	click(t, r, cx, cy)
	rig_frame(t, r, draw)
	testing.expect(t, r.step == 1, "switch toggled")
	sel := r.ctx.nodes[find_id(&r.ctx, "sel")].c_rect
	cx2, cy2 := center_of(sel)
	click(t, r, cx2, cy2)
	rig_frame(t, r, draw)
	testing.expect(t, r.step == 2, "select button clicked")
	nav := r.ctx.nodes[find_id(&r.ctx, "nav")].c_rect
	testing.expect(t, nav.h == 29, "nav row height is the design 29")
	cx3, cy3 := center_of(nav)
	click(t, r, cx3, cy3)
	rig_frame(t, r, draw)
	testing.expect(t, r.step == 3, "nav row clicked")
	testing.expect(t, px_at(r, nav.x + 3, nav.y + 3) != u32(r.theme.surface), "selected nav row interior tinted (accent_weak blended)")
}

@(test)
test_uis_settings_card_row :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = settings_card(&r.ctx, "card", {gap = 0, pad = 0})
		_ = settings_row(&r.ctx, "row", "Auto-resume", "Restart things", {pad = 11, style = {pad_x = 16, pad_y = 11, has_pad_x = true, has_pad_y = true}})
		_, _ = toggle_switch(&r.ctx, "sw", "", true, {align = .Start})
		_ = end(&r.ctx)
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	card := r.ctx.nodes[find_id(&r.ctx, "card")].c_rect
	row := r.ctx.nodes[find_id(&r.ctx, "row")]
	sw := r.ctx.nodes[find_id(&r.ctx, "sw")].c_rect
	testing.expect(t, row.c_text == "Auto-resume", "row title staged")
	testing.expect(t, row.c_rect.x >= card.x && row.c_rect.y >= card.y && row.c_rect.x + row.c_rect.w <= card.x + card.w, "row inside card")
	testing.expect(t, sw.x + sw.w == row.c_rect.x + row.c_rect.w - 16, "switch right-aligned at pad_x")
	testing.expect(t, count_px(r, row.c_rect, r.theme.text) > 0, "row title ink painted")
}

@(test)
test_uis_primary_leading_icon :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = button(&r.ctx, "plain", "Open", {align = .Start})
		_, _ = button(&r.ctx, "iconed", "Open", {kind = .Primary, icon = .Folder, has_icon = true, align = .Start})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	plain := r.ctx.nodes[find_id(&r.ctx, "plain")].c_rect
	iconed := r.ctx.nodes[find_id(&r.ctx, "iconed")]
	testing.expect(t, iconed.c_rect.w > plain.w, "leading icon widens the button")
	testing.expect(t, count_px(r, iconed.c_rect, r.theme.accent_text) > 0, "icon painted in accent ink")
}

@(test)
test_uis_icon_and_select_style_width :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = icon_button(&r.ctx, "ibtn", canvas.Icon.Settings, "Settings", {align = .Start, style = {width = 40, height = 36, has_width = true, has_height = true}})
		_, _ = select_button(&r.ctx, "sel", "Downloads", {align = .Start, style = {width = 180, has_width = true}})
		_ = row(&r.ctx, "row2", {gap = 6, pad = 0})
		_, _ = icon_button(&r.ctx, "ibtn2", canvas.Icon.Settings, "Settings2", {align = .Start, style = {width = 44, has_width = true}})
		_, _ = select_button(&r.ctx, "sel2", "Downloads folder", {align = .Start, style = {width = 220, has_width = true}})
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	ib := r.ctx.nodes[find_id(&r.ctx, "ibtn")].c_rect
	sel := r.ctx.nodes[find_id(&r.ctx, "sel")].c_rect
	ib2 := r.ctx.nodes[find_id(&r.ctx, "ibtn2")].c_rect
	sel2 := r.ctx.nodes[find_id(&r.ctx, "sel2")].c_rect
	testing.expect(t, ib.w == 40 && ib.h == 36, "icon_button honours Style width/height")
	testing.expect(t, sel.w == 180, "select_button honours Style width")
	testing.expect(t, ib2.w == 44, "icon_button in a row honours Style width")
	testing.expect(t, sel2.w == 220, "select_button in a row honours Style width")
}

@(test)
test_uis_icon_select_style_width_stretch :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = icon_button(&r.ctx, "s-ib", canvas.Icon.Settings, "A", {style = {width = 40, has_width = true}})
		_, _ = select_button(&r.ctx, "s-sel", "Downloads", {style = {width = 180, has_width = true}})
		_ = row(&r.ctx, "s-row", {gap = 6, pad = 0})
		_, _ = icon_button(&r.ctx, "s-ib-center", canvas.Icon.Settings, "B", {align = .Center, style = {width = 40, has_width = true}})
		_ = end(&r.ctx)
		_ = row(&r.ctx, "s-row2", {gap = 6, pad = 0})
		_, _ = select_button(&r.ctx, "s-sel-center", "Downloads", {align = .Center, style = {width = 150, has_width = true}})
		_ = end(&r.ctx)
		_ = settings_row(&r.ctx, "s-srow", "Lang", "", {})
		_, _ = select_button(&r.ctx, "s-sel-srow", "Downloads", {align = .Center, style = {width = 120, has_width = true}})
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "s-ib")].c_rect.w, i32(40))
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "s-sel")].c_rect.w, i32(180))
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "s-ib-center")].c_rect.w, i32(40))
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "s-sel-center")].c_rect.w, i32(150))
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "s-sel-srow")].c_rect.w, i32(120))
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "s-sel-srow")].pref_w, i32(120))
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "s-sel-srow")].min_w, i32(120))
}

// centre_diff_px returns |title ink centre - toggle centre|
// in device px for a settings row (fake glyphs are solid
// rects above the baseline, so the ink bbox centre is the
// glyph visual centre).
settings_centre_diff :: proc(r: ^Rig, row_id: string, toggle_id: string) -> i32 {
	row := r.ctx.nodes[find_id(&r.ctx, row_id)].c_rect
	tg := r.ctx.nodes[find_id(&r.ctx, toggle_id)].c_rect
	ink := u32(r.theme.text)
	min_y, max_y: i32 = max(i32), min(i32)
	for y in row.y..<row.y + row.h {
		for x in row.x..<tg.x {
			if px_at(r, x, y) == ink {
				if y < min_y { min_y = y }
				if y > max_y { max_y = y }
			}
		}
	}
	ink_c := (min_y + max_y) / 2
	tg_c := tg.y + tg.h / 2
	d := ink_c - tg_c
	return -d if d < 0 else d
}

settings_nohint_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {pad = 8})
	_ = settings_card(&r.ctx, "card", {gap = 0, pad = 0})
	_ = settings_row(&r.ctx, "row1", "Limit downloads by quota", "", {gap = 10, pad = 12})
	_, _ = toggle_switch(&r.ctx, "tg1", "", true, {align = .Center})
	_ = end(&r.ctx)
	_ = settings_row(&r.ctx, "row2", "Warn when quota is nearly used", "", {gap = 10, pad = 12})
	_, _ = toggle_switch(&r.ctx, "tg2", "", false, {align = .Center})
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	_ = end(&r.ctx)
}

@(test)
test_uis_settings_nohint_title_centred_100 :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, settings_nohint_draw)
	// Regression: paint used descent instead of ascent for
	// the title baseline, lifting the glyphs ~8px above the
	// centred toggle. Correct placement centres the glyph
	// box on the control within fake-metrics leading (<=2px).
	testing.expect(t, settings_centre_diff(r, "row1", "tg1") <= 2, "no-hint title glyphs centre on the toggle at 100%")
	testing.expect(t, settings_centre_diff(r, "row2", "tg2") <= 2, "second no-hint title centres on its toggle at 100%")
}

@(test)
test_uis_settings_nohint_title_centred_120 :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	err := frame_begin(&r.ctx, rig_canvas(r), 167, 167, 1200)
	testing.expect(t, err == nil, "frame_begin at 120% scale")
	settings_nohint_draw(r)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "120% frame commits")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil, "120% ack")
	testing.expect(t, settings_centre_diff(r, "row1", "tg1") <= 3, "no-hint title glyphs centre on the toggle at 120%")
	testing.expect(t, settings_centre_diff(r, "row2", "tg2") <= 3, "second no-hint title centres on its toggle at 120%")
}

@(test)
test_container_pad_x_and_pad_y_independent :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {gap = 8, pad = 4})
		_ = container(&r.ctx, "bar1", {horizontal = true, pad = 12, style = {has_height = true, height = 56, has_pad_x = true, pad_x = 20}})
		_, _ = button(&r.ctx, "b1", "Go", {align = .Center, style = {has_height = true, height = 32}})
		_ = end(&r.ctx)
		_ = container(&r.ctx, "bar2", {horizontal = true, pad = 12, style = {has_height = true, height = 44, has_pad_x = true, pad_x = 20, has_pad_y = true, pad_y = 6}})
		_, _ = button(&r.ctx, "b2", "Go2", {align = .Start, style = {has_height = true, height = 28}})
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	bar1 := r.ctx.nodes[find_id(&r.ctx, "bar1")].c_rect
	b1 := r.ctx.nodes[find_id(&r.ctx, "b1")].c_rect
	testing.expect_value(t, b1.x - bar1.x, i32(20))
	testing.expect_value(t, b1.h, i32(32))

	bar2 := r.ctx.nodes[find_id(&r.ctx, "bar2")].c_rect
	b2 := r.ctx.nodes[find_id(&r.ctx, "b2")].c_rect
	testing.expect_value(t, b2.x - bar2.x, i32(20))
	testing.expect_value(t, b2.y - bar2.y, i32(6))
}

@(test)
test_single_line_label_ellipsis_and_align :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {gap = 6, pad = 8})
		_ = container(&r.ctx, "narrow", {horizontal = true, pad = 0, align = .Start, style = {has_width = true, width = 90}})
		_ = label(&r.ctx, "path", "/home/user/very/long/install/directory/name", {ellipsis = true, max_lines = 1, style = {has_pad_x = true, pad_x = 0}})
		_ = end(&r.ctx)
		_ = label(&r.ctx, "right", "OK", {text_align = .End, style = {has_pad_x = true, pad_x = 0}})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	p := r.ctx.nodes[find_id(&r.ctx, "path")]
	testing.expect(t, p.min_w < p.pref_w, "single-line ellipsis label shrinks below unwrapped pref_w")
	testing.expect(t, p.c_rect.w <= 90, "single-line ellipsis label fits narrow box")
	testing.expect(t, count_px(r, p.c_rect, r.theme.text) > 0, "ellipsis label paints ink")

	rl := r.ctx.nodes[find_id(&r.ctx, "right")].c_rect
	left_half := canvas.Rect{rl.x, rl.y, rl.w / 2, rl.h}
	right_half := canvas.Rect{rl.x + rl.w / 2, rl.y, rl.w - rl.w / 2, rl.h}
	testing.expect_value(t, count_px(r, left_half, r.theme.text), 0)
	testing.expect(t, count_px(r, right_half, r.theme.text) > 0, "text_align = .End places single-line label on right")
}

@(test)
test_column_row_transparent_option :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tint_bg := canvas.Color(0xff_d0_e4_f0)
	draw :: proc(r: ^Rig) {
		_ = container(&r.ctx, "tint", {horizontal = false, gap = 6, pad = 8, grow = 1, bg = canvas.Color(0xff_d0_e4_f0)})
		_ = row(&r.ctx, "tr_row", {pad = 4, transparent = true})
		_ = spacer(&r.ctx, "sp1", {size = 24})
		_ = end(&r.ctx)
		_ = column(&r.ctx, "tr_col", {pad = 4, transparent = true})
		_ = spacer(&r.ctx, "sp2", {size = 24})
		_ = end(&r.ctx)
		_ = row(&r.ctx, "opaque_row", {pad = 4})
		_ = spacer(&r.ctx, "sp3", {size = 24})
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	tr_row := r.ctx.nodes[find_id(&r.ctx, "tr_row")].c_rect
	tr_col := r.ctx.nodes[find_id(&r.ctx, "tr_col")].c_rect
	op_row := r.ctx.nodes[find_id(&r.ctx, "opaque_row")].c_rect
	testing.expect_value(t, px_at(r, tr_row.x + 2, tr_row.y + 2), u32(tint_bg))
	testing.expect_value(t, px_at(r, tr_col.x + 2, tr_col.y + 2), u32(tint_bg))
	testing.expect_value(t, px_at(r, op_row.x + 2, op_row.y + 2), u32(r.theme.surface))
}
