// Refresh token accessors: every token added for the approved
// design is optional on Theme (zero = unset). These accessors
// resolve an unset token to the closest shipped token so a
// hand-built Theme from before the tokens existed still paints
// sanely, while init/init_dark themes carry the exact values.
package theme

import "core:math"
import "onaz:gfx/canvas"

// Tile_Kind names the per-file-type tile colours.
Tile_Kind :: enum {
	Folder,
	Video,
	Music,
	Document,
	Program,
	Archive,
	General,
}

@(private)
set_or :: proc(c, fallback: canvas.Color) -> canvas.Color {
	if u32(c) != 0 {
		return c
	}
	return fallback
}

surface_2_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.surface_2, t.surface)
}

chrome_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.chrome, t.bg)
}

raised_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.raised, t.surface)
}

faint_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.faint, t.muted)
}

accent_hover_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.accent_hover, t.accent)
}

accent_ink_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.accent_ink, t.accent)
}

accent_stroke_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.accent_stroke, t.accent)
}

accent_weak_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.accent_weak, t.selection)
}

accent_sel_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.accent_sel, t.selection)
}

line_strong_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.line_strong, t.border)
}

// control_outline_of resolves the identifying stroke for
// unchecked boxes, radios, the off toggle, the slider thumb
// and floating panel edges. Unset falls back to border_bottom
// (the pre-token stroke those paints used), then border.
control_outline_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	if u32(t.control_outline) != 0 {
		return t.control_outline
	}
	return set_or(t.border_bottom, t.border)
}

grid_line_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.grid_line, t.border)
}

success_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.success, t.accent)
}

warning_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.warning, t.muted)
}

danger_of :: proc(t: ^Theme) -> canvas.Color {
	if t == nil {
		return {}
	}
	return set_or(t.danger, t.danger_text)
}

// tile_color returns the file-type tile colour for kind; unset
// tile tokens fall back to the muted ink (General to accent).
tile_color :: proc(t: ^Theme, kind: Tile_Kind) -> canvas.Color {
	if t == nil {
		return {}
	}
	switch kind {
	case .Folder:
		return set_or(t.tile_folder, t.muted)
	case .Video:
		return set_or(t.tile_video, t.muted)
	case .Music:
		return set_or(t.tile_music, t.muted)
	case .Document:
		return set_or(t.tile_document, t.muted)
	case .Program:
		return set_or(t.tile_program, t.muted)
	case .Archive:
		return set_or(t.tile_archive, t.muted)
	case .General:
		return set_or(t.tile_general, t.accent)
	}
	return t.muted
}

// radius_s_of / radius_m_of / radius_l_of resolve the optional
// radius tokens, falling back to the single shipped radius.
radius_s_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.radius_s if t.radius_s != 0 else t.radius
}

radius_m_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.radius_m if t.radius_m != 0 else t.radius
}

radius_l_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.radius_l if t.radius_l != 0 else t.radius
}

window_radius_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.window_radius if t.window_radius != 0 else t.radius
}

// Type scale (logical px): title ~20, row 13, muted 12, upper
// 11 in the approved design. Zero falls back to font_size.
type_title_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.type_title if t.type_title != 0 else t.font_size
}

type_row_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.type_row if t.type_row != 0 else t.font_size
}

type_muted_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.type_muted if t.type_muted != 0 else t.font_size
}

type_upper_of :: proc(t: ^Theme) -> i32 {
	if t == nil {
		return 0
	}
	return t.type_upper if t.type_upper != 0 else t.font_size
}

@(private)
accent_scale_ch :: proc(ch: u32, num: u32, den: u32) -> u32 {
	return (ch * num + den / 2) / den
}

@(private)
accent_mix_white :: proc(ch: u32, pct: u32) -> u32 {
	return ch + (255 - ch) * pct / 100
}

// srgb_channel_linear is one 0..255 sRGB channel linearized.
@(private)
srgb_channel_linear :: proc(ch: f32) -> f32 {
	c := ch / 255
	if c <= 0.04045 {
		return c / 12.92
	}
	return math.pow_f32((c + 0.055) / 1.055, 2.4)
}

// srgb_channel_unpremul is one channel of a premultiplied
// colour, unpremultiplied back to 0..255.
@(private)
srgb_channel_unpremul :: proc(v: u32, a: u32, shift: uint) -> f32 {
	chv := f32((v >> shift) & 0xff)
	if a >= 255 {
		return chv
	}
	return min(255, chv * 255 / f32(a))
}

// srgb_luminance is the WCAG relative luminance of a
// (premultiplied) colour, unpremultiplied first; a fully
// transparent colour reads as black.
@(private)
srgb_luminance :: proc(c: canvas.Color) -> f32 {
	v := u32(c)
	a := v >> 24
	if a == 0 {
		return 0
	}
	return 0.2126 * srgb_channel_linear(srgb_channel_unpremul(v, a, 16)) +
	       0.7152 * srgb_channel_linear(srgb_channel_unpremul(v, a, 8)) +
	       0.0722 * srgb_channel_linear(srgb_channel_unpremul(v, a, 0))
}

// contrast_ratio is the WCAG contrast ratio (1..21) between
// two colours: (Llighter + 0.05) / (Ldarker + 0.05).
contrast_ratio :: proc(a: canvas.Color, b: canvas.Color) -> f32 {
	la := srgb_luminance(a)
	lb := srgb_luminance(b)
	hi := max(la, lb)
	lo := min(la, lb)
	return (hi + 0.05) / (lo + 0.05)
}

// on_accent_ink picks the ink to draw on a solid accent fill:
// opaque white or black, whichever contrasts more. The better
// of the two always reaches ~4.58:1 (their ratios multiply to
// 21), so text on any opaque accent meets WCAG AA (4.5:1) —
// unlike a stale white accent_text on a bright accent (1.9:1).
on_accent_ink :: proc(accent: canvas.Color) -> canvas.Color {
	white := opaque(0xffffff)
	black := opaque(0x000000)
	if contrast_ratio(black, accent) > contrast_ratio(white, accent) {
		return black
	}
	return white
}

// set_accent installs a runtime accent (the app accent picker):
// accent, focus, hover, ink, stroke and the weak/selection
// tints are derived from the one colour. Opaque accents derive
// every token including accent_text (on_accent_ink, so text on
// the accent fill meets WCAG AA); a translucent accent sets
// accent/focus only and leaves the derived tokens untouched.
// t may be nil (a no-op).
set_accent :: proc(t: ^Theme, accent: canvas.Color) {
	if t == nil || u32(accent) == 0 {
		return
	}
	t.accent = accent
	t.focus = accent
	v := u32(accent)
	if v >> 24 != 0xff {
		return
	}
	r := (v >> 16) & 0xff
	g := (v >> 8) & 0xff
	b := v & 0xff
	hover := (accent_mix_white(r, 10) << 16) | (accent_mix_white(g, 10) << 8) | accent_mix_white(b, 10)
	ink := (accent_scale_ch(r, 3, 4) << 16) | (accent_scale_ch(g, 3, 4) << 8) | accent_scale_ch(b, 3, 4)
	stroke := (accent_scale_ch(r, 85, 100) << 16) | (accent_scale_ch(g, 85, 100) << 8) | accent_scale_ch(b, 85, 100)
	t.accent_hover = canvas.Color(0xff00_0000 | hover)
	t.accent_ink = canvas.Color(0xff00_0000 | ink)
	t.accent_stroke = canvas.Color(0xff00_0000 | stroke)
	t.accent_weak = canvas.rgba(u8(r), u8(g), u8(b), 0x1f)
	t.accent_sel = canvas.rgba(u8(r), u8(g), u8(b), 0x1c)
	t.selection = canvas.rgba(u8(r), u8(g), u8(b), 0x33)
	t.accent_text = on_accent_ink(accent)
}
