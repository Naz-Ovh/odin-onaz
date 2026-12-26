// Portable colour and metric tokens for onaz:ui (headless M0).
// The caller owns the Theme value; the host decides light/dark and
// applies its own overrides after init. No OS code, no preferences.
package theme

import "onaz:gfx/canvas"
import "onaz:ui/motion"

// Theme holds every colour and size the widgets read. Colours are
// premultiplied canvas.Color values; sizes are i32 logical pixels.
// The zero Theme is invalid until init or init_dark fills it.
Theme :: struct {
	bg, surface, text, muted:           canvas.Color,
	accent, accent_text, border:        canvas.Color,
	hover, pressed, focus, selection:   canvas.Color,
	track, thumb, disabled:             canvas.Color,
	font_size, pad, gap:                i32,
	radius, focus_ring_w, scrollbar_w:  i32,
	// Optional Precision Compact tones (zero = unset, paint falls
	// back to border / surface / text; init fills all). Appended at
	// the end so existing named/positional literals keep their
	// meaning.
	border_bottom:                      canvas.Color,
	disabled_bg:                        canvas.Color,
	danger_bg:                          canvas.Color,
	danger_text:                        canvas.Color,
	danger_border:                      canvas.Color,
	// Refresh tokens (optional): zero means unset and paint
	// falls back (see tokens.odin accessors); init/init_dark
	// fill every one with the approved mint-on-ink palette.
	// Existing fields above keep their shipped values so
	// existing pages paint byte-identically.
	surface_2, chrome, raised, faint:   canvas.Color,
	accent_hover, accent_ink:           canvas.Color,
	accent_stroke, accent_weak:         canvas.Color,
	accent_sel:                         canvas.Color,
	line_strong, grid_line:              canvas.Color,
	success, warning, danger:           canvas.Color,
	tile_folder, tile_video:             canvas.Color,
	tile_music, tile_document:           canvas.Color,
	tile_program, tile_archive:          canvas.Color,
	tile_general:                       canvas.Color,
	radius_s, radius_m, radius_l:       i32, // 0 = unset (theme.radius)
	window_radius:                      i32, // 0 = unset
	type_title, type_row:               i32, // logical px, 0 = unset
	type_muted, type_upper:             i32, // logical px, 0 = unset
	// Control outline (optional, appended last): the stroke
	// that identifies unchecked checkbox/radio boxes, the off
	// toggle track and knob, the slider thumb and floating
	// panel edges. Zero = unset (control_outline_of falls back
	// to border_bottom, then border). init fills it with the
	// light border_bottom tone; init_dark with a tone meeting
	// 3:1 against the dark surfaces it sits on.
	control_outline:                    canvas.Color,
	// Animation shape and times; zero is the default style.
	motion:                             motion.Set,
}

@(private)
opaque :: proc(rgb: u32) -> canvas.Color {
	return canvas.Color(0xff00_0000 | rgb)
}

@(private)
color_valid :: proc(c: canvas.Color) -> bool {
	v := u32(c)
	a := v >> 24
	return a > 0 && ((v >> 16) & 0xff) <= a && ((v >> 8) & 0xff) <= a && (v & 0xff) <= a
}

@(private)
metric_in :: proc(v, lo, hi: i32) -> bool {
	return v >= lo && v <= hi
}

// init fills t with the built-in light defaults (metrics shared with
// dark), overwriting any previous value. t may be nil (a no-op).
init :: proc(t: ^Theme) {
	if t == nil {
		return
	}
	t^ = Theme{
		// Precision Compact (light): flat near-square controls,
		// crisp 1px border with a slightly darker bottom tone,
		// deep emerald accent, subtle state fills. Geometry and
		// neutral tones follow the approved sheet; hosts may
		// override any field after init.
		bg = opaque(0xf6f7f6), surface = opaque(0xffffff),
		text = opaque(0x26303a), muted = opaque(0x5a646c),
		accent = opaque(0x087b47), accent_text = opaque(0xffffff),
		border = opaque(0xcdd3d9),
		hover = opaque(0xf0f3f5),
		pressed = opaque(0xe9eef2),
		focus = opaque(0x087b47),
		selection = canvas.rgba(0x08, 0x7b, 0x47, 0x33),
		track = opaque(0xdee4e8),
		thumb = opaque(0xa9b1bb), disabled = opaque(0x9aa5ad),
		font_size = 13, pad = 8, gap = 6,
		radius = 2, focus_ring_w = 2, scrollbar_w = 12,
		border_bottom = opaque(0xa9b1bb),
		disabled_bg = opaque(0xeceff1),
		danger_bg = opaque(0xfdecec), danger_text = opaque(0xa61c1c),
		danger_border = opaque(0xe8b4b4),
		surface_2 = opaque(0xf8f9f9), chrome = opaque(0xf3f5f5),
		raised = opaque(0xffffff), faint = opaque(0x939c9e),
		accent_hover = opaque(0x099268), accent_ink = opaque(0x087f5b),
		accent_stroke = opaque(0x099268),
		accent_weak = canvas.rgba(0x20, 0xc9, 0x97, 0x1f),
		accent_sel = canvas.rgba(0x20, 0xc9, 0x97, 0x1c),
		line_strong = canvas.rgba(0x0d, 0x1b, 0x1e, 0x26),
		grid_line = canvas.rgba(0x0d, 0x1b, 0x1e, 0x12),
		success = opaque(0x12b886), warning = opaque(0xd08700),
		danger = opaque(0xe03e5c),
		tile_folder = opaque(0xd39a1f), tile_video = opaque(0xe0573f),
		tile_music = opaque(0xd14d8b), tile_document = opaque(0x3a7bd5),
		tile_program = opaque(0x7559e0), tile_archive = opaque(0xc27a1a),
		tile_general = opaque(0x6b807a),
		radius_s = 6, radius_m = 8, radius_l = 12, window_radius = 10,
		type_title = 20, type_row = 13, type_muted = 12, type_upper = 11,
		control_outline = opaque(0xa9b1bb),
	}
}

// init_dark fills t with the built-in dark defaults, overwriting any
// previous value. Metrics are identical to init; only colours differ.
// t may be nil (a no-op).
init_dark :: proc(t: ^Theme) {
	if t == nil {
		return
	}
	init(t)
	t.bg = opaque(0x1f2329)
	t.surface = opaque(0x262c34)
	t.text = opaque(0xe8edf2)
	t.muted = opaque(0x9aa6b2)
	t.accent = opaque(0x49d68b)
	t.accent_text = opaque(0x06281a)
	t.border = opaque(0x4a545f)
	t.hover = opaque(0x2f3946)
	t.pressed = opaque(0x232830)
	t.focus = opaque(0x49d68b)
	t.selection = canvas.rgba(0x49, 0xd6, 0x8b, 0x40)
	t.track = opaque(0x313842)
	t.thumb = opaque(0x7d8894)
	t.disabled = opaque(0x6e7a86)
	t.border_bottom = opaque(0x39424c)
	t.disabled_bg = opaque(0x252b32)
	t.danger_bg = opaque(0x3a2024)
	t.danger_text = opaque(0xff8a8a)
	t.danger_border = opaque(0x6e363c)
	t.surface_2 = opaque(0x222933)
	t.chrome = opaque(0x111618)
	t.raised = opaque(0x192124)
	t.faint = opaque(0x5f6b69)
	t.accent_hover = opaque(0x3dd6a6)
	t.accent_ink = opaque(0x45e0b0)
	t.accent_stroke = opaque(0x17b586)
	t.accent_weak = canvas.rgba(0x20, 0xc9, 0x97, 0x1f)
	t.accent_sel = canvas.rgba(0x20, 0xc9, 0x97, 0x24)
	t.line_strong = canvas.rgba(0xff, 0xff, 0xff, 0x21)
	t.grid_line = canvas.rgba(0xe8, 0xee, 0xec, 0x12)
	t.success = opaque(0x20c997)
	t.warning = opaque(0xf5a524)
	t.danger = opaque(0xf2617c)
	t.tile_folder = opaque(0xf0bd52)
	t.tile_video = opaque(0xff8a72)
	t.tile_music = opaque(0xf07ab3)
	t.tile_document = opaque(0x6ea8ff)
	t.tile_program = opaque(0xa48bff)
	t.tile_archive = opaque(0xe0a45a)
	t.tile_general = opaque(0x9bb0aa)
	// 0x7d8894 meets 3:1 against dark surface, bg, track and
	// hover (see dark_contrast_test.odin); light keeps the
	// border_bottom tone above.
	t.control_outline = opaque(0x7d8894)
}

// valid reports whether t is usable: non-nil, every colour a visible
// premultiplied colour (alpha > 0, no channel above alpha), and every
// metric in bounds: font_size 8..128, pad and gap 0..128, radius
// 0..64, focus_ring_w 1..16, scrollbar_w 1..64. The zero Theme fails.
valid :: proc(t: ^Theme) -> bool {
	if t == nil {
		return false
	}
	if !metric_in(t.font_size, 8, 128) || !metric_in(t.pad, 0, 128) ||
	   !metric_in(t.gap, 0, 128) || !metric_in(t.radius, 0, 64) ||
	   !metric_in(t.focus_ring_w, 1, 16) || !metric_in(t.scrollbar_w, 1, 64) {
		return false
	}
	// border_bottom / disabled_bg / danger_* are optional: zero
	// means unset (paint falls back), a set value must be valid.
	opt_ok := proc(c: canvas.Color) -> bool {
		return u32(c) == 0 || color_valid(c)
	}
	// Refresh tokens are optional like the tones above: zero
	// means unset (accessors fall back), a set value must be a
	// valid colour / in-range metric.
	opt_metric := proc(v, lo, hi: i32) -> bool {
		return v == 0 || metric_in(v, lo, hi)
	}
	if !opt_metric(t.radius_s, 0, 64) || !opt_metric(t.radius_m, 0, 64) ||
	   !opt_metric(t.radius_l, 0, 64) || !opt_metric(t.window_radius, 0, 64) ||
	   !opt_metric(t.type_title, 8, 128) || !opt_metric(t.type_row, 8, 128) ||
	   !opt_metric(t.type_muted, 8, 128) || !opt_metric(t.type_upper, 8, 128) {
		return false
	}
	return color_valid(t.bg) && color_valid(t.surface) && color_valid(t.text) &&
	       color_valid(t.muted) && color_valid(t.accent) && color_valid(t.accent_text) &&
	       color_valid(t.border) && color_valid(t.hover) && color_valid(t.pressed) &&
	       color_valid(t.focus) && color_valid(t.selection) && color_valid(t.track) &&
	       color_valid(t.thumb) && color_valid(t.disabled) &&
	       opt_ok(t.border_bottom) && opt_ok(t.disabled_bg) &&
	       opt_ok(t.danger_bg) && opt_ok(t.danger_text) && opt_ok(t.danger_border) &&
	       opt_ok(t.surface_2) && opt_ok(t.chrome) && opt_ok(t.raised) && opt_ok(t.faint) &&
	       opt_ok(t.accent_hover) && opt_ok(t.accent_ink) && opt_ok(t.accent_stroke) &&
	       opt_ok(t.accent_weak) && opt_ok(t.accent_sel) &&
	       opt_ok(t.line_strong) && opt_ok(t.grid_line) &&
	       opt_ok(t.success) && opt_ok(t.warning) && opt_ok(t.danger) &&
	       opt_ok(t.tile_folder) && opt_ok(t.tile_video) && opt_ok(t.tile_music) &&
	       opt_ok(t.tile_document) && opt_ok(t.tile_program) &&
	       opt_ok(t.tile_archive) && opt_ok(t.tile_general)
}
