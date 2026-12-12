// Portable colour and metric tokens for onaz:ui (headless M0).
// The caller owns the Theme value; the host decides light/dark and
// applies its own overrides after init. No OS code, no preferences.
package theme

import "onaz:canvas"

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
		bg = opaque(0xf3f5f5), surface = opaque(0xffffff),
		text = opaque(0x0d1b1e), muted = opaque(0x59656a),
		accent = opaque(0x0ca678), accent_text = opaque(0xffffff),
		border = canvas.rgba(0x0d, 0x1b, 0x1e, 0x26),
		hover = canvas.rgba(0x0d, 0x1b, 0x1e, 0x0d),
		pressed = canvas.rgba(0x0d, 0x1b, 0x1e, 0x16),
		focus = opaque(0x087f5b),
		selection = canvas.rgba(0x20, 0xc9, 0x97, 0x33),
		track = canvas.rgba(0x0d, 0x1b, 0x1e, 0x12),
		thumb = opaque(0x939c9e), disabled = opaque(0x939c9e),
		font_size = 13, pad = 8, gap = 8,
		radius = 6, focus_ring_w = 2, scrollbar_w = 12,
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
	t.bg = opaque(0x111618)
	t.surface = opaque(0x192124)
	t.text = opaque(0xe8eeec)
	t.muted = opaque(0x97a3a0)
	t.accent = opaque(0x20c997)
	t.accent_text = opaque(0x06110f)
	t.border = canvas.rgba(0xff, 0xff, 0xff, 0x21)
	t.hover = canvas.rgba(0xff, 0xff, 0xff, 0x0d)
	t.pressed = canvas.rgba(0xff, 0xff, 0xff, 0x14)
	t.focus = opaque(0x45e0b0)
	t.selection = canvas.rgba(0x20, 0xc9, 0x97, 0x24)
	t.track = canvas.rgba(0xff, 0xff, 0xff, 0x12)
	t.thumb = opaque(0x5f6b69)
	t.disabled = opaque(0x5f6b69)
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
	return color_valid(t.bg) && color_valid(t.surface) && color_valid(t.text) &&
	       color_valid(t.muted) && color_valid(t.accent) && color_valid(t.accent_text) &&
	       color_valid(t.border) && color_valid(t.hover) && color_valid(t.pressed) &&
	       color_valid(t.focus) && color_valid(t.selection) && color_valid(t.track) &&
	       color_valid(t.thumb) && color_valid(t.disabled)
}
