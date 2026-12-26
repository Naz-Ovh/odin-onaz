#+build !js
// UIP polish regressions: settings_row without a hint,
// progress thickness, segmented none state, primary-button
// contrast in dark, and shared single-line control height.
package ui

import "core:testing"
import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

@(test)
test_uip_settings_row_no_hint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	row_style := Style{pad_x = 16, pad_y = 11, has_pad_x = true, has_pad_y = true}
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = settings_card(&r.ctx, "card", {gap = 0, pad = 0})
		_ = settings_row(&r.ctx, "hinted", "Auto-resume", "Restart things", {pad = 11, style = {pad_x = 16, pad_y = 11, has_pad_x = true, has_pad_y = true}})
		_, _ = toggle_switch(&r.ctx, "sw1", "", true, {align = .Start})
		_ = end(&r.ctx)
		_ = settings_row(&r.ctx, "blank", "Compact rows", "", {pad = 11, style = {pad_x = 16, pad_y = 11, has_pad_x = true, has_pad_y = true}})
		_, _ = toggle_switch(&r.ctx, "sw2", "", true, {align = .Start})
		_ = end(&r.ctx)
		_ = settings_row(&r.ctx, "sentinel", "Folder", " ", {pad = 11, style = {pad_x = 16, pad_y = 11, has_pad_x = true, has_pad_y = true}})
		_, _ = toggle_switch(&r.ctx, "sw3", "", true, {align = .Start})
		_ = end(&r.ctx)
		_ = settings_row(&r.ctx, "empty", "No saved logins", "", {pad = 11, style = {pad_x = 16, pad_y = 11, has_pad_x = true, has_pad_y = true}})
		_ = end(&r.ctx)
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	_ = row_style
	rig_frame(t, r, draw)
	hinted := &r.ctx.nodes[find_id(&r.ctx, "hinted")]
	blank := &r.ctx.nodes[find_id(&r.ctx, "blank")]
	sentinel := &r.ctx.nodes[find_id(&r.ctx, "sentinel")]
	testing.expect(t, hinted.c_name == "Restart things", "hinted row keeps its hint in the name slot")
	testing.expect(t, blank.c_name == "", "empty hint means no hint line (name slot cleared)")
	testing.expect(t, sentinel.c_name == "", "blank-space sentinel means no hint line")
	testing.expect(t, blank.c_text == "Compact rows", "no-hint row keeps the title as text")
	// One title line only: shorter than the two-line hinted row
	// by exactly the hint line, so the title centres against
	// the trailing switch instead of sitting above a phantom
	// second line.
	testing.expect(t, blank.c_rect.h < hinted.c_rect.h, "no-hint row is one line tall")
	testing.expect(t, sentinel.c_rect.h == blank.c_rect.h, "sentinel row matches empty-hint height")
	sw2 := r.ctx.nodes[find_id(&r.ctx, "sw2")].c_rect
	testing.expect(t, sw2.y + sw2.h / 2 == blank.c_rect.y + blank.c_rect.h / 2, "switch centres on the single title line")
	testing.expect(t, count_px(r, blank.c_rect, r.theme.text) > 0, "no-hint row title ink painted once")
}

@(test)
test_uip_progress_thickness :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = progress(&r.ctx, "p-def", 0.5, {})
		_ = progress(&r.ctx, "p-thick", 0.5, {thickness = 12})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	d := r.ctx.nodes[find_id(&r.ctx, "p-def")]
	th := r.ctx.nodes[find_id(&r.ctx, "p-thick")]
	testing.expect_value(t, d.c_cols, i32(0))
	testing.expect_value(t, th.c_cols, i32(12))
	testing.expect_value(t, d.c_rect.h, i32(6))
	testing.expect_value(t, th.c_rect.h, i32(12))
	// Default 4px bar is centred in its 8px slot (2px track
	// above the fill); the 12px bar fills its whole slot.
	testing.expect(t, px_at(r, d.c_rect.x + d.c_rect.w / 4, d.c_rect.y + 1) == u32(r.theme.accent), "default bar fill fills its slot")
	testing.expect_value(t, px_at(r, th.c_rect.x + th.c_rect.w / 4, th.c_rect.y + 1), u32(r.theme.accent))
	// Thickness stages and damages like any other prop change.
	draw2 :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = progress(&r.ctx, "p-def", 0.5, {thickness = 6})
		_ = progress(&r.ctx, "p-thick", 0.5, {thickness = 12})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw2)
	d2 := r.ctx.nodes[find_id(&r.ctx, "p-def")]
	testing.expect_value(t, d2.c_cols, i32(6))
	testing.expect(t, px_at(r, d2.c_rect.x + d2.c_rect.w / 4, d2.c_rect.y + 1) == u32(r.theme.accent), "6px bar fill reaches the second row")
}

@(test)
test_uip_segmented_none_state :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// step 0 encodes a passed active of -1 (none).
	draw :: proc(r: ^Rig) {
		labels := [3]string{"List", "Grid", "Map"}
		_ = column(&r.ctx, "root", {pad = 8})
		na, ch, _ := segmented(&r.ctx, "seg", labels[:], r.step - 1, {align = .Start})
		r.a11y_tab = na
		r.a11y_tab_new = int(ch)
		if ch {
			r.step = na + 1
		}
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	n := &r.ctx.nodes[find_id(&r.ctx, "seg")]
	testing.expect_value(t, r.a11y_tab, -1)
	testing.expect(t, r.a11y_tab_new == 0, "passing -1 is not a change")
	testing.expect_value(t, n.c_active, i32(-1))
	// Clicking a segment from the none state activates it.
	rect := n.c_rect
	click(t, r, rect.x + 6, rect.y + rect.h / 2)
	rig_frame(t, r, draw)
	testing.expect_value(t, r.a11y_tab, 0)
	testing.expect(t, r.a11y_tab_new != 0, "click from none reports a change")
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "seg")].c_active, i32(0))
}

@(test)
test_uip_primary_contrast_dark :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// The reported failure: bright mint accent, white ink.
	r.theme.accent = canvas.Color(0xff_49_d6_8b)
	r.theme.accent_text = canvas.Color(0xff_ff_ff_ff)
	fill := r.theme.accent
	testing.expect(t, theme.contrast_ratio(fill, r.theme.accent_text) < 4.5, "white on bright mint fails AA before the fix")
	ink := primary_ink(&r.ctx, fill)
	testing.expect(t, theme.contrast_ratio(fill, ink) >= 4.5, "primary ink meets AA on the bright fill")
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = button(&r.ctx, "start", "Start Download", {kind = .Primary, align = .Start})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	rect := r.ctx.nodes[find_id(&r.ctx, "start")].c_rect
	testing.expect(t, count_px(r, rect, ink) > 0, "primary text painted in the AA ink")
	testing.expect(t, count_px(r, {rect.x + 16, rect.y + 4, rect.w - 32, rect.h - 8}, canvas.Color(0xffffffff)) == 0, "no white in the button interior on the bright accent")
	// A passing accent_text is kept verbatim (default look).
	r.theme.accent = canvas.Color(0xff_08_7b_47)
	r.theme.accent_text = canvas.Color(0xff_ff_ff_ff)
	testing.expect_value(t, primary_ink(&r.ctx, r.theme.accent), r.theme.accent_text)
}

@(test)
test_uip_control_height_shared :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = row(&r.ctx, "controls", {gap = 6, pad = 0})
		_, _ = button(&r.ctx, "btn", "Go", {align = .Start})
		_, _ = select_button(&r.ctx, "sel", "Downloads", {align = .Start, style = {width = 120, has_width = true}})
		_, _ = text_field(&r.ctx, "txt", "", {placeholder = "Name", align = .Start})
		_, _, _ = stepper(&r.ctx, "step", 3, {min_val = 1, max_val = 8, align = .Start})
		_, _ = search_field(&r.ctx, "search", "", {placeholder = "Search", align = .Start})
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, "btn")].c_rect.h, scale_px(&r.ctx, BUTTON_H))
	want := scale_px(&r.ctx, FIELD_H)
	for id in ([4]string{"sel", "txt", "step", "search"}) {
		testing.expect_value(t, r.ctx.nodes[find_id(&r.ctx, id)].c_rect.h, want)
	}
}
