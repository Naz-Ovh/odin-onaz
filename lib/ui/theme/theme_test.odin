#+build !js
package theme

import "core:testing"
import "onaz:gfx/canvas"

@(test)
test_zero_and_nil_invalid :: proc(t: ^testing.T) {
	th: Theme
	testing.expect(t, !valid(&th), "zero Theme must be invalid")
	testing.expect(t, !valid(nil), "nil Theme must be invalid")
	init(nil)
	init_dark(nil)
}

@(test)
test_init_light_defaults :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	testing.expect(t, valid(&th), "init defaults must be valid")
	// The locked light style (docs/design/final-style.md).
	testing.expect_value(t, th.bg, canvas.Color(0xff_f2_f5_f3))
	testing.expect_value(t, th.surface, canvas.Color(0xff_ff_ff_ff))
	testing.expect_value(t, th.text, canvas.Color(0xff_1a_24_1f))
	testing.expect_value(t, th.accent, canvas.Color(0xff_00_88_4b))
	testing.expect_value(t, th.accent_text, canvas.Color(0xff_ff_ff_ff))
	testing.expect_value(t, th.border, canvas.Color(0xff_e0_e4_e1))
	testing.expect_value(t, th.border_bottom, canvas.Color(0xff_ce_d4_d0))
	testing.expect_value(t, th.control_outline, canvas.Color(0xff_7f_89_83))
	testing.expect_value(t, th.disabled_bg, canvas.Color(0xff_ee_f1_ef))
	testing.expect_value(t, th.danger_bg, canvas.Color(0xff_c5_2b_30))
	testing.expect_value(t, th.danger_text, canvas.Color(0xff_be_22_2a))
	testing.expect_value(t, th.danger_border, canvas.Color(0xff_be_22_2a))
	testing.expect_value(t, th.selection, canvas.rgba(0x00, 0x89, 0x49, 0x1c))
	testing.expect_value(t, th.font_size, i32(13))
	testing.expect_value(t, th.pad, i32(8))
	testing.expect_value(t, th.gap, i32(8))
	testing.expect_value(t, th.radius, i32(5))
	testing.expect_value(t, th.focus_ring_w, i32(2))
	testing.expect_value(t, th.scrollbar_w, i32(10))
}

@(test)
test_init_dark_defaults :: proc(t: ^testing.T) {
	light, dark: Theme
	init(&light)
	init_dark(&dark)
	testing.expect(t, valid(&dark), "init_dark defaults must be valid")
	testing.expect(t, dark.bg != light.bg, "dark bg must differ from light")
	testing.expect(t, dark.text != light.text, "dark text must differ from light")
	// The locked style keeps one main green and one delete red in both looks.
	testing.expect_value(t, dark.accent, light.accent)
	testing.expect_value(t, dark.accent, canvas.Color(0xff_00_88_4b))
	testing.expect_value(t, dark.accent_text, canvas.Color(0xff_ff_ff_ff))
	testing.expect_value(t, dark.focus, canvas.Color(0xff_9c_d3_af))
	testing.expect_value(t, dark.border_bottom, canvas.Color(0xff_3e_46_41))
	testing.expect_value(t, dark.thumb, canvas.rgba(0x79, 0x83, 0x7d, 0x8c))
	testing.expect_value(t, dark.control_outline, canvas.Color(0xff_79_83_7d))
	testing.expect_value(t, dark.surface_2, canvas.Color(0xff_21_27_24))
	testing.expect_value(t, dark.disabled_bg, canvas.Color(0xff_21_27_24))
	testing.expect_value(t, dark.danger_bg, light.danger_bg)
	testing.expect(t, dark.danger_text != light.danger_text, "dark danger_text must differ")
	testing.expect(t, dark.danger_border != light.danger_border, "dark danger_border must differ")
	testing.expect_value(t, dark.danger_bg, canvas.Color(0xff_c5_2b_30))
	testing.expect_value(t, dark.danger_text, canvas.Color(0xff_fd_a1_9e))
	testing.expect_value(t, dark.danger_border, canvas.Color(0xff_fd_a1_9e))
	testing.expect_value(t, dark.font_size, light.font_size)
	testing.expect_value(t, dark.pad, light.pad)
	testing.expect_value(t, dark.gap, light.gap)
	testing.expect_value(t, dark.radius, light.radius)
	testing.expect_value(t, dark.focus_ring_w, light.focus_ring_w)
	testing.expect_value(t, dark.scrollbar_w, light.scrollbar_w)
}

@(test)
test_init_overwrites :: proc(t: ^testing.T) {
	th: Theme
	init_dark(&th)
	th.font_size = 999
	init(&th)
	testing.expect(t, valid(&th), "re-init must restore valid light defaults")
	testing.expect_value(t, th.bg, canvas.Color(0xff_f2_f5_f3))
}

@(test)
test_optional_tones_fallback_valid :: proc(t: ^testing.T) {
	// Zero border_bottom/disabled_bg means unset (paint falls
	// back to border/surface) and stays valid; a set but invalid
	// premultiplied value is rejected.
	th: Theme
	init(&th)
	th.border_bottom = {}
	th.disabled_bg = {}
	th.danger_bg = {}
	th.danger_text = {}
	th.danger_border = {}
	testing.expect(t, valid(&th), "unset optional tones must stay valid")
	init(&th)
	th.border_bottom = canvas.Color(0x0d_0d_1b_1e)
	testing.expect(t, !valid(&th), "non-premultiplied border_bottom invalid")
	init(&th)
	th.disabled_bg = canvas.Color(0x0d_0d_1b_1e)
	testing.expect(t, !valid(&th), "non-premultiplied disabled_bg invalid")
	init(&th)
	th.danger_bg = canvas.Color(0x0d_0d_1b_1e)
	testing.expect(t, !valid(&th), "non-premultiplied danger_bg invalid")
	init(&th)
	th.danger_text = canvas.Color(0x0d_0d_1b_1e)
	testing.expect(t, !valid(&th), "non-premultiplied danger_text invalid")
	init(&th)
	th.danger_border = canvas.Color(0x0d_0d_1b_1e)
	testing.expect(t, !valid(&th), "non-premultiplied danger_border invalid")
	// Caller overrides survive: accent/focus/selection are plain
	// fields a host may replace after init.
	init(&th)
	th.accent = opaque(0x087b47) // same value, must remain valid
	testing.expect(t, valid(&th), "overridden accent stays valid")
}

@(test)
test_metric_bounds :: proc(t: ^testing.T) {
	bad: Theme
	init(&bad)
	bad.font_size = 7
	testing.expect(t, !valid(&bad), "font_size below 8 must be invalid")
	init(&bad)
	bad.font_size = 129
	testing.expect(t, !valid(&bad), "font_size above 128 must be invalid")
	init(&bad)
	bad.pad = -1
	testing.expect(t, !valid(&bad), "negative pad must be invalid")
	init(&bad)
	bad.pad = 129
	testing.expect(t, !valid(&bad), "pad above 128 must be invalid")
	init(&bad)
	bad.gap = -1
	testing.expect(t, !valid(&bad), "negative gap must be invalid")
	init(&bad)
	bad.radius = 65
	testing.expect(t, !valid(&bad), "radius above 64 must be invalid")
	init(&bad)
	bad.focus_ring_w = 0
	testing.expect(t, !valid(&bad), "zero focus ring must be invalid")
	init(&bad)
	bad.focus_ring_w = 17
	testing.expect(t, !valid(&bad), "focus ring above 16 must be invalid")
	init(&bad)
	bad.scrollbar_w = 0
	testing.expect(t, !valid(&bad), "zero scrollbar width must be invalid")
	init(&bad)
	bad.scrollbar_w = 65
	testing.expect(t, !valid(&bad), "scrollbar width above 64 must be invalid")
}

@(test)
test_metric_boundary_edges_valid :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	th.font_size = 8
	th.pad = 0
	th.gap = 128
	th.radius = 0
	th.focus_ring_w = 1
	th.scrollbar_w = 1
	testing.expect(t, valid(&th), "lower metric edges must be valid")
	th.font_size = 128
	th.radius = 64
	th.focus_ring_w = 16
	th.scrollbar_w = 64
	testing.expect(t, valid(&th), "upper metric edges must be valid")
}

@(test)
test_color_validity :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	th.hover = canvas.Color(0)
	testing.expect(t, !valid(&th), "transparent colour must be invalid")
	init(&th)
	th.text = canvas.Color(0x0d_0d_1b_1e)
	testing.expect(t, !valid(&th), "non-premultiplied colour must be invalid")
	init(&th)
	th.border = canvas.rgba(0x0d, 0x1b, 0x1e, 0x26)
	testing.expect(t, valid(&th), "premultiplied translucent colour must be valid")
}


@(test)
test_init_plain_removes_the_style :: proc(t: ^testing.T) {
	light, plain: Theme
	init(&light)
	init_plain(&plain)
	testing.expect(t, valid(&plain), "plain theme must be valid")
	testing.expect_value(t, plain.bg, plain.surface)
	testing.expect_value(t, plain.accent, plain.text)
	testing.expect_value(t, plain.control_bg, plain.surface)
	testing.expect_value(t, plain.radius, i32(0))
	testing.expect_value(t, plain.radius_l, i32(0))
	testing.expect_value(t, plain.shadow_lift, canvas.Color(0))
	testing.expect_value(t, plain.shadow_pop, canvas.Color(0))
	testing.expect_value(t, plain.pad, light.pad)
	testing.expect_value(t, plain.focus_ring_w, light.focus_ring_w)
	testing.expect_value(t, plain.focus_gap, light.focus_gap)
}
