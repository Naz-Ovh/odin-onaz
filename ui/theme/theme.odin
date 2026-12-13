// Portable colour and metric tokens for onaz:ui (headless M0).
// The caller owns the Theme value; the host decides light/dark and
// applies its own overrides after init. No OS code, no preferences.
package theme

import "onaz:gfx/canvas"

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
	t.thumb = opaque(0x4a545f)
	t.disabled = opaque(0x6e7a86)
	t.border_bottom = opaque(0x39424c)
	t.disabled_bg = opaque(0x252b32)
	t.danger_bg = opaque(0x3a2024)
	t.danger_text = opaque(0xff8a8a)
	t.danger_border = opaque(0x6e363c)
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
	return color_valid(t.bg) && color_valid(t.surface) && color_valid(t.text) &&
	       color_valid(t.muted) && color_valid(t.accent) && color_valid(t.accent_text) &&
	       color_valid(t.border) && color_valid(t.hover) && color_valid(t.pressed) &&
	       color_valid(t.focus) && color_valid(t.selection) && color_valid(t.track) &&
	       color_valid(t.thumb) && color_valid(t.disabled) &&
	       opt_ok(t.border_bottom) && opt_ok(t.disabled_bg) &&
	       opt_ok(t.danger_bg) && opt_ok(t.danger_text) && opt_ok(t.danger_border)
}
