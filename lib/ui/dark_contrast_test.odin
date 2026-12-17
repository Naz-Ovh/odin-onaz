#+build !js
// POLD dark-theme contrast (WCAG 1.4.11): the strokes and
// fills that identify a control reach 3:1 against the dark
// colour beside them (audit2 A2-04/05/10/11), and dark
// surface_2 no longer reads as a near-black slab beside the
// content surface (A2-07/08/09).
package ui

import "core:testing"
import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

@(test)
test_pold_dark_control_outline_contrast :: proc(t: ^testing.T) {
	dark: theme.Theme
	theme.init_dark(&dark)
	outline := theme.control_outline_of(&dark)
	// Unchecked checkbox and radio outline, off-toggle track
	// outline and knob stroke, slider thumb stroke: all paint
	// control_outline_of (paint_widgets.odin, paint_controls.odin).
	testing.expect(t, theme.contrast_ratio(outline, dark.surface) >= 3, "control outline vs surface >= 3:1")
	testing.expect(t, theme.contrast_ratio(outline, dark.bg) >= 3, "control outline vs bg >= 3:1")
	testing.expect(t, theme.contrast_ratio(outline, dark.track) >= 3, "control outline vs track >= 3:1")
	testing.expect(t, theme.contrast_ratio(outline, dark.hover) >= 3, "control outline vs hover >= 3:1")
	testing.expect(t, theme.contrast_ratio(outline, dark.disabled_bg) >= 3, "control outline vs disabled_bg >= 3:1")
}

@(test)
test_pold_dark_popover_edge_contrast :: proc(t: ^testing.T) {
	dark: theme.Theme
	theme.init_dark(&dark)
	// Floating panels (overlay menu/popover/submenu) stroke
	// control_outline_of on both edges; judged against the
	// panel fill and the sidebar/statusbar tones under it.
	edge := theme.control_outline_of(&dark)
	testing.expect(t, theme.contrast_ratio(edge, dark.surface) >= 3, "popover edge vs panel surface >= 3:1")
	testing.expect(t, theme.contrast_ratio(edge, dark.bg) >= 3, "popover edge vs bg underlay >= 3:1")
	testing.expect(t, theme.contrast_ratio(edge, theme.chrome_of(&dark)) >= 3, "popover edge vs chrome underlay >= 3:1")
}

@(test)
test_pold_dark_scrollbar_thumb_contrast :: proc(t: ^testing.T) {
	dark: theme.Theme
	theme.init_dark(&dark)
	// Thumb sits on the painted track lane over the content bg.
	testing.expect(t, theme.contrast_ratio(dark.thumb, dark.track) >= 3, "thumb vs track >= 3:1")
	testing.expect(t, theme.contrast_ratio(dark.thumb, dark.surface) >= 3, "thumb vs surface >= 3:1")
	testing.expect(t, theme.contrast_ratio(dark.thumb, dark.bg) >= 3, "thumb vs bg >= 3:1")
}

@(test)
test_pold_dark_surface2_close_to_content :: proc(t: ^testing.T) {
	dark: theme.Theme
	theme.init_dark(&dark)
	// A2-07/08/09: surface_2 panels/pills/headers sit beside
	// surface content; the dark tone stays a subtle step from
	// it (near the light surface_2 relationship), not a slab.
	testing.expect(t, theme.contrast_ratio(dark.surface_2, dark.surface) < 1.35, "dark surface_2 within 1.35:1 of surface")
	testing.expect(t, theme.contrast_ratio(dark.surface_2, dark.bg) < 1.35, "dark surface_2 within 1.35:1 of bg")
	testing.expect(t, dark.surface_2 != theme.chrome_of(&dark), "dark surface_2 is not the near-black chrome tone")
}

pold_dark_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = checkbox(&r.ctx, "off", "Off", false)
	_, _ = toggle(&r.ctx, "tgl", "Power", false, {align = .Start})
	_ = end(&r.ctx)
}

@(test)
test_pold_dark_paint_uses_control_outline :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	theme.init_dark(&r.theme)
	r.theme.gap = 8
	r.theme.radius = 6
	rig_frame(t, r, pold_dark_draw)
	th := &r.theme
	outline := theme.control_outline_of(th)
	// Unchecked checkbox: edges are the outline tone.
	off := r.ctx.nodes[find_id(&r.ctx, "off")].c_rect
	bx := off.x + 8
	by := off.y + (off.h - 16) / 2
	testing.expect(t, px_at(r, bx + 8, by) == u32(outline), "dark unchecked checkbox top edge is control outline")
	testing.expect(t, px_at(r, bx + 8, by + 15) == u32(outline), "dark unchecked checkbox bottom edge is control outline")
	// Off toggle: track outline identifies the pill.
	tgl_idx := find_id(&r.ctx, "tgl")
	track, _ := toggle_track_geom(&r.ctx, &r.ctx.nodes[tgl_idx])
	testing.expect(t, px_at(r, track.x + track.w / 2, track.y) == u32(outline), "dark off toggle track top edge is control outline")
	testing.expect(t, theme.contrast_ratio(outline, th.surface) >= 3, "painted outline tone passes 3:1 on the card surface")
	_ = canvas.Rect{}
}

@(test)
test_pold_light_control_outline_unchanged :: proc(t: ^testing.T) {
	light, dark: theme.Theme
	theme.init(&light)
	theme.init_dark(&dark)
	// Light keeps the shipped border_bottom tone, so light
	// checkbox/radio/toggle pixels are unchanged.
	testing.expect_value(t, theme.control_outline_of(&light), light.border_bottom)
	testing.expect(t, theme.control_outline_of(&dark) != dark.border_bottom, "dark outline is stronger than the old border_bottom tone")
	// Unset token (pre-token hand-built themes) falls back to
	// border_bottom, then border.
	light.control_outline = {}
	testing.expect_value(t, theme.control_outline_of(&light), light.border_bottom)
	light.border_bottom = {}
	testing.expect_value(t, theme.control_outline_of(&light), light.border)
	testing.expect_value(t, theme.control_outline_of(nil), canvas.Color(0))
}
