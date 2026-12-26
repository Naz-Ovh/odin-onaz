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
	// Default-style tokens (optional, appended last): zero means
	// unset and the accessors in style_tokens.odin fall back.
	control_bg, field_bg:               canvas.Color, // button and field fills
	hover_weak:                         canvas.Color, // translucent row and item hover
	on_danger:                          canvas.Color, // ink on a danger_bg button
	menu_bg, dialog_bg:                 canvas.Color,
	tooltip_bg, tooltip_text:           canvas.Color,
	backdrop:                           canvas.Color, // behind a modal dialog
	shadow_lift, shadow_tab:            canvas.Color, // zero = no shadow
	shadow_pop, shadow_pop_near:        canvas.Color, // zero = no shadow
	focus_gap:                          i32, // 0 = ring over the control border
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

// init fills t with the locked default style, light (the values of
// docs/design/final-style.md), overwriting any previous value. t may
// be nil (a no-op).
init :: proc(t: ^Theme) {
	if t == nil {
		return
	}
	t^ = Theme{
		bg = opaque(0xf2f5f3), surface = opaque(0xffffff),
		text = opaque(0x1a241f), muted = opaque(0x5b6660),
		accent = opaque(0x00884b), accent_text = opaque(0xffffff),
		border = opaque(0xe0e4e1),
		hover = opaque(0xf1f4f2),
		pressed = opaque(0xe6ebe8),
		focus = opaque(0x007338),
		selection = canvas.rgba(0x00, 0x89, 0x49, 0x1c),
		track = opaque(0xe0e4e1),
		thumb = canvas.rgba(0x7f, 0x89, 0x83, 0x8c), disabled = opaque(0x9aa39e),
		font_size = 13, pad = 8, gap = 8,
		radius = 5, focus_ring_w = 2, scrollbar_w = 10,
		border_bottom = opaque(0xced4d0),
		disabled_bg = opaque(0xeef1ef),
		danger_bg = opaque(0xc52b30), danger_text = opaque(0xbe222a),
		danger_border = opaque(0xbe222a),
		surface_2 = opaque(0xf2f5f3), chrome = opaque(0xf2f5f3),
		raised = opaque(0xffffff), faint = opaque(0x7f8983),
		accent_hover = opaque(0x00763a), accent_ink = opaque(0x007338),
		accent_stroke = opaque(0x00884b),
		accent_weak = canvas.rgba(0x00, 0x89, 0x49, 0x1c),
		accent_sel = canvas.rgba(0x00, 0x89, 0x49, 0x1c),
		line_strong = opaque(0xced4d0),
		grid_line = opaque(0xe0e4e1),
		success = opaque(0x0b7743), warning = opaque(0x905c08),
		danger = opaque(0xbe222a),
		tile_folder = opaque(0xd39a1f), tile_video = opaque(0xe0573f),
		tile_music = opaque(0xd14d8b), tile_document = opaque(0x3a7bd5),
		tile_program = opaque(0x7559e0), tile_archive = opaque(0xc27a1a),
		tile_general = opaque(0x6b807a),
		radius_s = 4, radius_m = 5, radius_l = 9, window_radius = 10,
		type_title = 20, type_row = 13, type_muted = 12, type_upper = 11,
		control_outline = opaque(0x7f8983),
		control_bg = opaque(0xffffff), field_bg = opaque(0xffffff),
		hover_weak = canvas.rgba(0x1a, 0x24, 0x1f, 0x0d),
		on_danger = opaque(0xffffff),
		menu_bg = opaque(0xffffff), dialog_bg = opaque(0xffffff),
		tooltip_bg = opaque(0x222825), tooltip_text = opaque(0xffffff),
		backdrop = canvas.rgba(0x00, 0x00, 0x00, 0x6b),
		shadow_lift = canvas.rgba(0x20, 0x33, 0x28, 0x17),
		shadow_tab = canvas.rgba(0x00, 0x00, 0x00, 0x21),
		shadow_pop = canvas.rgba(0x1b, 0x34, 0x27, 0x29),
		shadow_pop_near = canvas.rgba(0x1b, 0x34, 0x27, 0x14),
		focus_gap = 2,
	}
}

// init_dark fills t with the locked default style, dark. Metrics are
// identical to init; only colours differ. t may be nil (a no-op).
init_dark :: proc(t: ^Theme) {
	if t == nil {
		return
	}
	init(t)
	t.bg = opaque(0x101411)
	t.surface = opaque(0x191e1b)
	t.text = opaque(0xe8ecea)
	t.muted = opaque(0x9ea7a2)
	t.border = opaque(0x2c322f)
	t.hover = opaque(0x323934)
	t.pressed = opaque(0x212724)
	t.focus = opaque(0x9cd3af)
	t.selection = canvas.rgba(0x40, 0xb2, 0x72, 0x38)
	t.track = opaque(0x2c322f)
	t.thumb = canvas.rgba(0x79, 0x83, 0x7d, 0x8c)
	t.disabled = opaque(0x6a736e)
	t.border_bottom = opaque(0x3e4641)
	t.disabled_bg = opaque(0x212724)
	t.danger_text = opaque(0xfda19e)
	t.danger_border = opaque(0xfda19e)
	t.surface_2 = opaque(0x212724)
	t.chrome = opaque(0x101411)
	t.raised = opaque(0x212724)
	t.faint = opaque(0x79837d)
	t.accent_hover = opaque(0x1c985a)
	t.accent_ink = opaque(0x9cd3af)
	t.accent_weak = canvas.rgba(0x40, 0xb2, 0x72, 0x38)
	t.accent_sel = canvas.rgba(0x40, 0xb2, 0x72, 0x38)
	t.line_strong = opaque(0x3e4641)
	t.grid_line = opaque(0x2c322f)
	t.success = opaque(0x72d699)
	t.warning = opaque(0xf3bd5c)
	t.danger = opaque(0xfda19e)
	t.tile_folder = opaque(0xf0bd52)
	t.tile_video = opaque(0xff8a72)
	t.tile_music = opaque(0xf07ab3)
	t.tile_document = opaque(0x6ea8ff)
	t.tile_program = opaque(0xa48bff)
	t.tile_archive = opaque(0xe0a45a)
	t.tile_general = opaque(0x9bb0aa)
	t.control_outline = opaque(0x79837d)
	t.control_bg = opaque(0x272e2a)
	t.field_bg = opaque(0x121614)
	t.hover_weak = canvas.rgba(0xff, 0xff, 0xff, 0x0f)
	t.menu_bg = opaque(0x272e2a)
	t.dialog_bg = opaque(0x1e231f)
	t.tooltip_bg = opaque(0xe2e6e2)
	t.tooltip_text = opaque(0x171717)
	t.shadow_lift = canvas.rgba(0x00, 0x00, 0x00, 0x4d)
	t.shadow_pop = canvas.rgba(0x00, 0x00, 0x00, 0x80)
	t.shadow_pop_near = canvas.rgba(0x00, 0x00, 0x00, 0x4d)
}

// init_plain fills t with a look without the default style: see
// to_plain. t may be nil (a no-op).
init_plain :: proc(t: ^Theme) {
	if t == nil {
		return
	}
	init(t)
	t.bg = t.surface
	to_plain(t)
}

// to_plain removes the style from t: ink on surface, grey lines, square
// corners, no shadows and no accent. Sizes, ink and the focus ring stay.
// t may be nil (a no-op).
to_plain :: proc(t: ^Theme) {
	if t == nil {
		return
	}
	grey := t.muted
	wash := canvas.rgba(0x80, 0x80, 0x80, 0x30)
	t.accent, t.accent_hover, t.accent_ink, t.accent_stroke = t.text, t.muted, t.text, t.text
	t.accent_text = t.surface
	t.focus = t.text
	t.selection, t.accent_weak, t.accent_sel, t.hover_weak = wash, wash, wash, wash
	t.hover, t.pressed = wash, wash
	t.border, t.border_bottom, t.line_strong, t.control_outline = grey, grey, grey, grey
	t.danger_border = grey
	t.control_bg, t.field_bg, t.menu_bg, t.dialog_bg, t.raised = t.surface, t.surface, t.surface, t.surface, t.surface
	t.danger_bg, t.on_danger = t.surface, t.danger_text
	t.tooltip_bg, t.tooltip_text = t.surface, t.text
	t.radius, t.radius_s, t.radius_m, t.radius_l, t.window_radius = 0, 0, 0, 0, 0
	t.shadow_lift, t.shadow_tab, t.shadow_pop, t.shadow_pop_near = {}, {}, {}, {}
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
	   !opt_metric(t.type_muted, 8, 128) || !opt_metric(t.type_upper, 8, 128) ||
	   !opt_metric(t.focus_gap, 0, 16) {
		return false
	}
	added := [?]canvas.Color{
		t.control_bg, t.field_bg, t.hover_weak, t.on_danger, t.menu_bg, t.dialog_bg,
		t.tooltip_bg, t.tooltip_text, t.backdrop, t.shadow_lift, t.shadow_tab,
		t.shadow_pop, t.shadow_pop_near,
	}
	for c in added {
		if !opt_ok(c) {
			return false
		}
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
