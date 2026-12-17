#+build !js
package theme

import "core:testing"
import "onaz:gfx/canvas"

@(test)
test_refresh_tokens_light :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	testing.expect(t, valid(&th), "light tokens valid")
	testing.expect_value(t, th.surface_2, opaque(0xf8f9f9))
	testing.expect_value(t, th.chrome, opaque(0xf3f5f5))
	testing.expect_value(t, th.raised, opaque(0xffffff))
	testing.expect_value(t, th.faint, opaque(0x939c9e))
	testing.expect_value(t, th.accent_hover, opaque(0x099268))
	testing.expect_value(t, th.accent_ink, opaque(0x087f5b))
	testing.expect_value(t, th.accent_stroke, opaque(0x099268))
	testing.expect_value(t, th.accent_weak, canvas.rgba(0x20, 0xc9, 0x97, 0x1f))
	testing.expect_value(t, th.accent_sel, canvas.rgba(0x20, 0xc9, 0x97, 0x1c))
	testing.expect_value(t, th.success, opaque(0x12b886))
	testing.expect_value(t, th.warning, opaque(0xd08700))
	testing.expect_value(t, th.danger, opaque(0xe03e5c))
	testing.expect_value(t, th.radius_s, i32(6))
	testing.expect_value(t, th.radius_m, i32(8))
	testing.expect_value(t, th.radius_l, i32(12))
	testing.expect_value(t, th.window_radius, i32(10))
	testing.expect_value(t, th.type_title, i32(20))
	testing.expect_value(t, th.type_row, i32(13))
	testing.expect_value(t, th.type_muted, i32(12))
	testing.expect_value(t, th.type_upper, i32(11))
}

@(test)
test_refresh_tokens_dark :: proc(t: ^testing.T) {
	light, dark: Theme
	init(&light)
	init_dark(&dark)
	testing.expect(t, valid(&dark), "dark tokens valid")
	testing.expect_value(t, dark.surface_2, opaque(0x222933))
	testing.expect_value(t, dark.chrome, opaque(0x111618))
	testing.expect_value(t, dark.faint, opaque(0x5f6b69))
	testing.expect_value(t, dark.accent_hover, opaque(0x3dd6a6))
	testing.expect_value(t, dark.accent_ink, opaque(0x45e0b0))
	testing.expect_value(t, dark.accent_stroke, opaque(0x17b586))
	testing.expect_value(t, dark.tile_folder, opaque(0xf0bd52))
	testing.expect(t, dark.tile_video != light.tile_video, "dark tile differs")
	testing.expect_value(t, dark.type_title, light.type_title)
	testing.expect_value(t, dark.radius_l, light.radius_l)
	testing.expect_value(t, dark.type_upper, light.type_upper)
}

@(test)
test_refresh_token_fallbacks :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	keep_bg := th.bg
	th.surface_2 = {}
	th.chrome = {}
	th.faint = {}
	th.accent_hover = {}
	th.accent_weak = {}
	th.line_strong = {}
	th.tile_video = {}
	th.radius_m = 0
	th.type_title = 0
	testing.expect(t, valid(&th), "zeroed refresh tokens stay valid")
	testing.expect_value(t, surface_2_of(&th), th.surface)
	testing.expect_value(t, chrome_of(&th), keep_bg)
	testing.expect_value(t, faint_of(&th), th.muted)
	testing.expect_value(t, accent_hover_of(&th), th.accent)
	testing.expect_value(t, accent_weak_of(&th), th.selection)
	testing.expect_value(t, line_strong_of(&th), th.border)
	testing.expect_value(t, tile_color(&th, .Video), th.muted)
	testing.expect_value(t, radius_m_of(&th), th.radius)
	testing.expect_value(t, type_title_of(&th), th.font_size)
	testing.expect_value(t, surface_2_of(nil), canvas.Color(0))
	testing.expect_value(t, radius_l_of(nil), i32(0))
}

@(test)
test_tile_colors :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	testing.expect_value(t, tile_color(&th, .Folder), opaque(0xd39a1f))
	testing.expect_value(t, tile_color(&th, .Music), opaque(0xd14d8b))
	testing.expect_value(t, tile_color(&th, .Document), opaque(0x3a7bd5))
	testing.expect_value(t, tile_color(&th, .Program), opaque(0x7559e0))
	testing.expect_value(t, tile_color(&th, .Archive), opaque(0xc27a1a))
	testing.expect_value(t, tile_color(&th, .General), opaque(0x6b807a))
	testing.expect_value(t, tile_color(nil, .Folder), canvas.Color(0))
}

@(test)
test_set_accent_derives :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	mint := opaque(0x0ca678)
	set_accent(&th, mint)
	testing.expect_value(t, th.accent, mint)
	testing.expect_value(t, th.focus, mint)
	testing.expect(t, th.accent_hover != mint, "hover derived lighter")
	testing.expect(t, th.accent_ink != mint, "ink derived darker")
	testing.expect(t, u32(th.accent_weak) >> 24 == 0x1f, "weak alpha derived")
	testing.expect(t, valid(&th), "derived accent theme valid")
	set_accent(nil, mint)
	set_accent(&th, {})
	testing.expect_value(t, th.accent, mint)
	// Translucent accent: accent/focus only, tokens untouched.
	before := th.accent_hover
	set_accent(&th, canvas.rgba(0x20, 0xc9, 0x97, 0x80))
	testing.expect_value(t, th.accent_hover, before)
}

@(test)
test_refresh_token_validity :: proc(t: ^testing.T) {
	th: Theme
	init(&th)
	th.surface_2 = canvas.Color(0x0d_0d_1b_1e)
	testing.expect(t, !valid(&th), "non-premultiplied surface_2 invalid")
	init(&th)
	th.type_title = 7
	testing.expect(t, !valid(&th), "type_title below 8 invalid")
	init(&th)
	th.radius_l = 65
	testing.expect(t, !valid(&th), "radius_l above 64 invalid")
	init(&th)
	th.accent_hover = {}
	testing.expect(t, valid(&th), "unset accent_hover valid (fallback)")
}

@(test)
test_contrast_ratio_basics :: proc(t: ^testing.T) {
	white := opaque(0xffffff)
	black := opaque(0x000000)
	testing.expect(t, contrast_ratio(white, black) > 20, "white vs black is ~21:1")
	testing.expect(t, contrast_ratio(black, white) > 20, "contrast ratio is symmetric")
	same := contrast_ratio(white, white)
	testing.expect(t, same > 0.99 && same < 1.01, "identical colours are 1:1")
}

// Default mint in both themes plus three other accents: the
// derived accent_text (set_accent / on_accent_ink) must meet
// WCAG AA 4.5:1 against the accent fill it sits on.
@(test)
test_accent_text_meets_wcag_aa :: proc(t: ^testing.T) {
	light, dark: Theme
	init(&light)
	init_dark(&dark)
	testing.expect(t, contrast_ratio(light.accent, light.accent_text) >= 4.5, "light default mint ink passes AA")
	testing.expect(t, contrast_ratio(dark.accent, dark.accent_text) >= 4.5, "dark default mint ink passes AA")
	accents := [4]canvas.Color{opaque(0x0ca678), opaque(0x228be6), opaque(0xf59f00), opaque(0x7048e8)}
	for a in accents {
		th: Theme
		init(&th)
		// Poison the ink with the stale white that failed on
		// bright accents (1.9:1 on the dark mint).
		th.accent_text = opaque(0xffffff)
		set_accent(&th, a)
		testing.expect(t, contrast_ratio(th.accent, th.accent_text) >= 4.5, "set_accent ink passes AA on the accent")
		testing.expect(t, contrast_ratio(a, on_accent_ink(a)) >= 4.5, "on_accent_ink passes AA on the accent")
	}
	// The reported failure shape: white on bright dark mint.
	testing.expect(t, contrast_ratio(opaque(0x49d68b), opaque(0xffffff)) < 4.5, "white on bright mint indeed fails AA")
}
