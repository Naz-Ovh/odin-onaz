// Portable ImGui-style HSV color picker for onaz:ui hosts:
// a Hue wheel (outer ring) enclosing a rotating equilateral
// Saturation x Value triangle, an optional slim vertical
// rounded Alpha pill bar, and a minimalist footer with a
// single current-color chip, hex and RGBA readouts, and
// optional preset swatches in two rows. The picker can also
// float as an anchored popover (see popover.odin): open_popover
// marks it open, draw_popover paints the panel over the base
// UI, and input_popover routes events to it (outside click
// or Escape closes).
//
// The caller owns the event loop: forward events to input()
// before the base UI, then draw() the picker into cfg.bounds
// every frame. draw() recomputes geometry from cfg.bounds and
// stores it in State; input()/cursor_kind() recompute the same
// geometry from the Config they are given (the SV triangle
// additionally rotates with the current hue), so hit-testing
// is correct before the first draw as well. All state is
// caller-owned; the zero State is valid and behaves as
// transparent black until init(). No OS code, no foreign, no
// heap allocation: dependencies are only onaz:gfx/canvas,
// onaz:ui and onaz:ui/theme (theme is used by paint.odin).
package color_picker

import "core:math"
import "onaz:gfx/canvas"
import ui "onaz:ui"

// HSVA is a hue/saturation/value/alpha color: h in [0, 360)
// degrees, s, v and a in [0, 1]. Out-of-range values are
// wrapped (h) or clamped (s, v, a) on conversion.
HSVA :: struct {
	h: f32,
	s: f32,
	v: f32,
	a: f32,
}

// Config is supplied on every input()/draw() call. bounds is
// the picker rectangle in canvas pixels; the picker lays out
// inside it with PAD px of inner padding on every side.
// show_alpha adds the vertical Alpha pill to the right of the
// wheel. show_swatches adds preset rows at the bottom:
// presets when non-empty (at most MAX_PRESETS are used),
// otherwise the built-in 16-color palette. disabled ignores
// all input and paints a dimmed picker.
Config :: struct {
	bounds: canvas.Rect,
	show_alpha: bool,
	show_swatches: bool,
	presets: []canvas.Color,
	disabled: bool,
}

// Result is returned by input(). handled is true when the
// event was consumed by the picker (a drag, a preset or
// preview-chip click, or a focused arrow key) and must not
// reach widgets underneath. changed is true when the event
// moved the current color.
Result :: struct {
	changed: bool,
	handled: bool,
}

// MAX_PRESETS caps the preset rows; longer preset slices are
// truncated to the first MAX_PRESETS entries.
MAX_PRESETS :: 32

// PAD is the inner padding (px) between the picker bounds
// and every laid-out element, on all four sides: the wheel,
// Alpha pill (knob overhang up to 7px), footer text and
// swatches all stay strictly inside the padded inner rect.
// On bounds too small for PAD plus a minimum wheel the
// padding shrinks just enough to keep a MIN_SIDE wheel.
PAD :: 16

// BAR_W is the legacy bar width in px (the Alpha pill width).
BAR_W :: 14

// BAR_GAP is the legacy bar gap between bars (kept for compat).
BAR_GAP :: 6

// ALPHA_W is the slim vertical Alpha pill width in px.
ALPHA_W :: 14

// ALPHA_GAP is the px gap between the wheel and the Alpha pill.
ALPHA_GAP :: 14

// MIN_SIDE is the smallest wheel diameter that lays out valid.
MIN_SIDE :: 8

// ROW_GAP is the px gap between stacked picker rows.
ROW_GAP :: 4

// PREVIEW_H is the preview row height in px: the single
// current-color chip plus the hex readout beside it.
PREVIEW_H :: 24

// CHIP_SIZE is the current-color preview chip side in px
// (painted as a rounded rect, radius 4).
CHIP_SIZE :: 18

// READOUT_H is the RGBA numeric readout row height in px.
READOUT_H :: 18

// SWATCH_H is the preset swatch row height in px.
SWATCH_H :: 18

// SWATCH_GAP is the px gap between preset swatches, in both
// the horizontal and the vertical direction.
SWATCH_GAP :: 6

// SWATCH_COLS is the number of preset swatch columns; the
// built-in 16 presets lay out as 2 rows of 8.
SWATCH_COLS :: 8

RAD2DEG :: f32(57.29577951308232)
DEG2RAD :: f32(0.017453292519943295)

// BUILTIN_PRESETS is the preset palette used when
// show_swatches is set and Config.presets is empty: 16
// curated common colors in 2 rows of 8 (charcoal, slate,
// grey, white, red, orange, amber, yellow, then green,
// emerald, teal, cyan, blue, indigo, violet, pink).
BUILTIN_PRESETS :: [16]canvas.Color{
	canvas.Color(0xff111827),
	canvas.Color(0xff4b5563),
	canvas.Color(0xff9ca3af),
	canvas.Color(0xffffffff),
	canvas.Color(0xffef4444),
	canvas.Color(0xfff97316),
	canvas.Color(0xfff59e0b),
	canvas.Color(0xffeab308),
	canvas.Color(0xff22c55e),
	canvas.Color(0xff10b981),
	canvas.Color(0xff14b8a6),
	canvas.Color(0xff06b6d4),
	canvas.Color(0xff3b82f6),
	canvas.Color(0xff6366f1),
	canvas.Color(0xff8b5cf6),
	canvas.Color(0xffec4899),
}

Drag_Target :: enum {
	None,
	SV,
	Hue,
	Alpha,
}

// Geom is the laid-out picker geometry for one Config: hit
// rects recomputed by compute_geom and stored by draw().
// inner_rect is bounds inset by PAD; every other rect lies
// inside it. wheel is the Hue wheel square (sv/hue legacy
// aliases of it; the center of sv is the SV triangle
// centroid). curr is the single preview chip; prev is a
// legacy field kept for existing callers, always zero now.
// cx/cy is the wheel center in continuous canvas coordinates
// (pixel centers at +0.5); r_outer/r_inner/r_tri are radii.
Geom :: struct {
	bounds: canvas.Rect,
	inner_rect: canvas.Rect,
	wheel: canvas.Rect,
	sv: canvas.Rect,
	hue: canvas.Rect,
	alpha: canvas.Rect,
	curr: canvas.Rect,
	prev: canvas.Rect,
	hex_rect: canvas.Rect,
	rgba_rect: canvas.Rect,
	presets: [MAX_PRESETS]canvas.Rect,
	preset_n: int,
	show_alpha: bool,
	valid: bool,
	cx: f32,
	cy: f32,
	r_outer: f32,
	r_inner: f32,
	r_tri: f32,
}

// State is the retained picker state: the current HSVA color,
// the original color init() started from, the last drawn
// geometry, drag capture, keyboard focus, the tracked
// pointer, and the floating-popover state (pop_open plus the
// panel rect from the last draw_popover; see popover.odin).
// The zero value is valid (transparent black, unfocused, no
// capture, popover closed).
State :: struct {
	hsva: HSVA,
	original: canvas.Color,
	geom_valid: bool,
	geom: Geom,
	drag: Drag_Target,
	focused: bool,
	ptr_x: i32,
	ptr_y: i32,
	ptr_valid: bool,
	pop_open: bool,
	pop_rect: canvas.Rect,
	dl_custom: Dl_Custom_State,
}

clamp01 :: proc(v: f32) -> f32 {
	if !(v > 0) {
		return 0
	}
	if v >= 1 {
		return 1
	}
	return v
}

wrap_hue :: proc(h: f32) -> f32 {
	if h != h {
		return 0
	}
	r := h - 360 * math.floor(h / 360)
	if r != r {
		return 0
	}
	if r < 0 {
		r += 360
	}
	if r >= 360 {
		r = 0
	}
	return r
}

normalize_hsva :: proc(c: HSVA) -> HSVA {
	return HSVA{h = wrap_hue(c.h), s = clamp01(c.s), v = clamp01(c.v), a = clamp01(c.a)}
}

to_byte :: proc(v: f32) -> u8 {
	return u8(clamp01(v) * 255 + 0.5)
}

straight_chan :: proc(p: u32, a: u32) -> u8 {
	if a == 0 {
		return 0
	}
	s := p * 255 / a
	if s > 255 {
		s = 255
	}
	return u8(s)
}

// straight_rgba8 un-premultiplies a canvas color into straight
// (non-premultiplied) red/green/blue/alpha bytes. canvas.Color
// is premultiplied ARGB, so channels above alpha (invalid
// premultiplied input) clamp to 255.
straight_rgba8 :: proc(c: canvas.Color) -> (u8, u8, u8, u8) {
	v := u32(c)
	a := v >> 24
	return straight_chan((v >> 16) & 0xff, a), straight_chan((v >> 8) & 0xff, a), straight_chan(v & 0xff, a), u8(a)
}

hsv_rgb8 :: proc(h: f32, s: f32, v: f32) -> (u8, u8, u8) {
	if s <= 0 {
		g := to_byte(v)
		return g, g, g
	}
	h60 := wrap_hue(h) / 60
	i := int(h60)
	f := h60 - f32(i)
	p := v * (1 - s)
	q := v * (1 - s * f)
	t := v * (1 - s * (1 - f))
	switch i {
	case 0:
		return to_byte(v), to_byte(t), to_byte(p)
	case 1:
		return to_byte(q), to_byte(v), to_byte(p)
	case 2:
		return to_byte(p), to_byte(v), to_byte(t)
	case 3:
		return to_byte(p), to_byte(q), to_byte(v)
	case 4:
		return to_byte(t), to_byte(p), to_byte(v)
	}
	return to_byte(v), to_byte(p), to_byte(q)
}

// hsva_to_color converts c to a premultiplied canvas.Color
// (ARGB32 0xAARRGGBB, channels premultiplied by alpha as
// canvas.rgba does; opaque colors are exact straight ARGB).
hsva_to_color :: proc(c: HSVA) -> canvas.Color {
	n := normalize_hsva(c)
	r, g, b := hsv_rgb8(n.h, n.s, n.v)
	return canvas.rgba(r, g, b, to_byte(n.a))
}

// color_to_hsva converts a premultiplied canvas.Color to
// HSVA, un-premultiplying the color channels first. A fully
// transparent color converts to the zero HSVA.
color_to_hsva :: proc(c: canvas.Color) -> HSVA {
	r8, g8, b8, a8 := straight_rgba8(c)
	if a8 == 0 {
		return HSVA{}
	}
	r := f32(r8) / 255
	g := f32(g8) / 255
	b := f32(b8) / 255
	mx := max(r, max(g, b))
	mn := min(r, min(g, b))
	d := mx - mn
	h: f32 = 0
	if d > 0 {
		if mx == r {
			t := (g - b) / d
			if t < 0 {
				t += 6
			}
			h = 60 * t
		} else if mx == g {
			h = 60 * ((b - r) / d + 2)
		} else {
			h = 60 * ((r - g) / d + 4)
		}
		if h < 0 {
			h += 360
		}
	}
	s: f32 = 0
	if mx > 0 {
		s = d / mx
	}
	return HSVA{h = wrap_hue(h), s = s, v = mx, a = f32(a8) / 255}
}

hex_digit :: proc(nib: u32) -> u8 {
	digits := "0123456789ABCDEF"
	return digits[int(nib & 0xf)]
}

// format_hex writes #RRGGBB (or #RRGGBBAA when show_alpha) of
// the straight (un-premultiplied) color into buf and returns
// it as a string viewing buf. It writes nothing and returns
// "" when buf is too small (needs 7 or 9 bytes). Zero alloc.
format_hex :: proc(c: canvas.Color, show_alpha: bool, buf: []u8) -> string {
	need := 9 if show_alpha else 7
	if len(buf) < need {
		return ""
	}
	r, g, b, a := straight_rgba8(c)
	chans := [4]u8{r, g, b, a}
	buf[0] = '#'
	for i in 0 ..< 3 {
		buf[1 + 2 * i] = hex_digit(u32(chans[i]) >> 4)
		buf[2 + 2 * i] = hex_digit(u32(chans[i]))
	}
	if show_alpha {
		buf[7] = hex_digit(u32(chans[3]) >> 4)
		buf[8] = hex_digit(u32(chans[3]))
	}
	return string(buf[:need])
}

// init resets s to initial: hsva and original both come from
// initial, and capture, focus, pointer and geometry clear.
// Nil-safe.
init :: proc(s: ^State, initial: canvas.Color) {
	if s == nil {
		return
	}
	s^ = State{}
	s.hsva = color_to_hsva(initial)
	s.original = initial
}

// color returns the current color of s (transparent black for
// a nil state). The stored hsva is normalized on conversion.
color :: proc(s: ^State) -> canvas.Color {
	if s == nil {
		return {}
	}
	return hsva_to_color(s.hsva)
}

// set_color sets the current color from c, preserving the
// current hue when the new color has none (s == 0 or v == 0:
// grey, white or black), so achromatic picks do not snap the
// hue to red. Nil-safe.
set_color :: proc(s: ^State, c: canvas.Color) {
	if s == nil {
		return
	}
	next := color_to_hsva(c)
	if next.s == 0 || next.v == 0 {
		next.h = s.hsva.h
	}
	s.hsva = normalize_hsva(next)
}

sat_add :: proc(a: i32, b: i32) -> i32 {
	if a > 0 && b > max(i32) - a {
		return max(i32)
	}
	if a < 0 && b < min(i32) - a {
		return min(i32)
	}
	return a + b
}

sat_sub :: proc(a: i32, b: i32) -> i32 {
	return sat_add(a, -b)
}

point_in :: proc(r: canvas.Rect, x: i32, y: i32) -> bool {
	return r.w > 0 && r.h > 0 && x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

preset_count_of :: proc(cfg: Config) -> int {
	if !cfg.show_swatches {
		return 0
	}
	n := len(cfg.presets)
	if n == 0 {
		n = len(BUILTIN_PRESETS)
	}
	return min(n, MAX_PRESETS)
}

preset_color_at :: proc(cfg: Config, idx: int) -> canvas.Color {
	if len(cfg.presets) > 0 {
		if idx >= 0 && idx < len(cfg.presets) {
			return cfg.presets[idx]
		}
		return {}
	}
	if idx >= 0 && idx < len(BUILTIN_PRESETS) {
		palette := BUILTIN_PRESETS
		return palette[idx]
	}
	return {}
}

clamp_rect_in :: proc(r: canvas.Rect, bounds: canvas.Rect) -> canvas.Rect {
	return canvas.intersect(r, bounds)
}

// compute_geom lays out the picker inside cfg.bounds: every
// element sits inside inner_rect (bounds inset by PAD on all
// sides, shrunk only on bounds too small for PAD plus a
// minimum wheel), the (wheel + gap + Alpha pill) assembly is
// centered horizontally inside inner_rect, the single
// preview chip and the hex readout beside it sit under the
// assembly, the RGBA readout under that, and the preset
// swatches in 2 rows (SWATCH_COLS columns) at the bottom. On
// short bounds the readout row drops first, then the preview
// row shrinks; every rect is clamped inside bounds. valid is
// false when no wheel of at least MIN_SIDE px fits. Pure.
compute_geom :: proc(cfg: Config) -> Geom {
	g: Geom
	b := cfg.bounds
	b.w = max(0, b.w)
	b.h = max(0, b.h)
	g.bounds = b
	if b.w <= 0 || b.h <= 0 {
		return g
	}
	pad_x: i32 = PAD
	if b.w < 2 * PAD + MIN_SIDE {
		pad_x = max(0, (b.w - MIN_SIDE) / 2)
	}
	pad_y: i32 = PAD
	if b.h < 2 * PAD + MIN_SIDE {
		pad_y = max(0, (b.h - MIN_SIDE) / 2)
	}
	inner := canvas.Rect{sat_add(b.x, pad_x), sat_add(b.y, pad_y), max(0, b.w - 2 * pad_x), max(0, b.h - 2 * pad_y)}
	g.inner_rect = inner
	n := preset_count_of(cfg)
	cols := min(max(n, 1), SWATCH_COLS)
	rows := 0
	if n > 0 {
		rows = (n + cols - 1) / cols
	}
	readout_h: i32 = READOUT_H
	preview_h: i32 = PREVIEW_H
	swatch_extra: i32 = 0
	if rows > 0 {
		swatch_extra = ROW_GAP + i32(rows) * SWATCH_H + i32(rows - 1) * SWATCH_GAP
	}
	bottom := preview_h + ROW_GAP + readout_h + swatch_extra
	top_avail := inner.h - bottom
	if top_avail < 16 {
		readout_h = 0
		bottom = preview_h + swatch_extra
		top_avail = inner.h - bottom
	}
	if top_avail < 8 {
		readout_h = 0
		preview_h = max(0, inner.h - 8 - swatch_extra)
		bottom = preview_h + swatch_extra
		top_avail = inner.h - bottom
	}
	avail_w := inner.w
	if cfg.show_alpha {
		avail_w = max(0, inner.w - ALPHA_W - ALPHA_GAP)
	}
	side := max(i32(0), min(avail_w, top_avail))
	if side < MIN_SIDE {
		return g
	}
	g.valid = true
	assembly_w := side
	if cfg.show_alpha {
		assembly_w = sat_add(assembly_w, sat_add(ALPHA_GAP, ALPHA_W))
	}
	assembly_x := sat_add(inner.x, max(0, (inner.w - assembly_w) / 2))
	g.wheel = canvas.Rect{assembly_x, inner.y, side, side}
	g.sv = g.wheel
	g.hue = g.wheel
	g.cx = f32(assembly_x) + f32(side) / 2
	g.cy = f32(inner.y) + f32(side) / 2
	g.r_outer, g.r_inner, g.r_tri = wheel_radii(side)
	if cfg.show_alpha {
		alpha_x := sat_add(sat_add(assembly_x, side), ALPHA_GAP)
		g.alpha = clamp_rect_in(canvas.Rect{alpha_x, inner.y, ALPHA_W, side}, inner)
		g.show_alpha = g.alpha.w > 0 && g.alpha.h > 0
	}
	preview_y := sat_add(sat_add(inner.y, side), ROW_GAP)
	chip_h := min(CHIP_SIZE, preview_h)
	chip_w := min(CHIP_SIZE, inner.w)
	chip_y := sat_add(preview_y, max(0, (preview_h - chip_h) / 2))
	g.curr = clamp_rect_in(canvas.Rect{inner.x, chip_y, chip_w, chip_h}, b)
	hex_x := sat_add(sat_add(inner.x, chip_w), 8)
	hex_w := max(0, sat_sub(sat_add(inner.x, inner.w), hex_x))
	g.hex_rect = clamp_rect_in(canvas.Rect{hex_x, preview_y, hex_w, preview_h}, b)
	y_cursor := sat_add(preview_y, preview_h)
	if readout_h > 0 {
		y_cursor = sat_add(y_cursor, ROW_GAP)
		g.rgba_rect = clamp_rect_in(canvas.Rect{inner.x, y_cursor, inner.w, readout_h}, b)
		y_cursor = sat_add(y_cursor, readout_h)
	}
	if rows > 0 {
		y_cursor = sat_add(y_cursor, ROW_GAP)
		layout_swatches(&g, inner, n, cols, rows, y_cursor)
	}
	return g
}

// layout_swatches fills g.presets[0..<n] in cols columns and
// rows rows starting at y, each row centered horizontally
// inside inner, with SWATCH_GAP px between columns and rows
// (the last, possibly partial, row centers on its own width).
layout_swatches :: proc(g: ^Geom, inner: canvas.Rect, n: int, cols: int, rows: int, y: i32) {
	g.preset_n = n
	each := max(0, (inner.w - i32(cols - 1) * SWATCH_GAP) / i32(cols))
	for row in 0 ..< rows {
		row_n := min(cols, n - row * cols)
		row_w := i32(row_n) * each + i32(max(row_n - 1, 0)) * SWATCH_GAP
		row_x := sat_add(inner.x, max(0, (inner.w - row_w) / 2))
		ry := sat_add(y, i32(row) * sat_add(SWATCH_H, SWATCH_GAP))
		for col in 0 ..< row_n {
			idx := row * cols + col
			px := sat_add(row_x, i32(col) * sat_add(each, SWATCH_GAP))
			g.presets[idx] = clamp_rect_in(canvas.Rect{px, ry, each, SWATCH_H}, g.bounds)
		}
	}
}

// axis_param maps a pointer coordinate onto [0, 1] across a
// bar, clamped: pointers past either end pin to 0 or 1.
axis_param :: proc(pos: i32, start: i32, size: i32) -> f32 {
	if size <= 0 {
		return 0
	}
	return clamp01((f32(pos) - f32(start)) / f32(size))
}

// apply_sv sets s/v from a pointer via the rotating triangle
// at the current hue, clamped to the triangle boundary.
apply_sv :: proc(s: ^State, g: Geom, x: i32, y: i32) -> bool {
	old := normalize_hsva(s.hsva)
	n := old
	n.s, n.v = tri_point_to_sv(g, old.h, {f32(x) + 0.5, f32(y) + 0.5})
	s.hsva = n
	return n != old
}

// apply_hue sets hue from the pointer angle around the wheel
// center; a pointer exactly at the center keeps the hue.
apply_hue :: proc(s: ^State, g: Geom, x: i32, y: i32) -> bool {
	dx := f32(x) + 0.5 - g.cx
	dy := f32(y) + 0.5 - g.cy
	if dx == 0 && dy == 0 {
		return false
	}
	old := normalize_hsva(s.hsva)
	n := old
	n.h = wrap_hue(math.atan2(dy, dx) * RAD2DEG)
	s.hsva = n
	return n != old
}

apply_alpha :: proc(s: ^State, g: Geom, y: i32) -> bool {
	old := normalize_hsva(s.hsva)
	n := old
	n.a = 1 - axis_param(y, g.alpha.y, g.alpha.h)
	s.hsva = n
	return n != old
}

apply_drag :: proc(s: ^State, g: Geom, x: i32, y: i32) -> bool {
	switch s.drag {
	case .SV:
		return apply_sv(s, g, x, y)
	case .Hue:
		return apply_hue(s, g, x, y)
	case .Alpha:
		return apply_alpha(s, g, y)
	case .None:
	}
	return false
}

preset_at :: proc(g: Geom, x: i32, y: i32) -> int {
	n := clamp(g.preset_n, 0, MAX_PRESETS)
	for i in 0 ..< n {
		if point_in(g.presets[i], x, y) {
			return i
		}
	}
	return -1
}

activate_preset :: proc(s: ^State, cfg: Config, idx: int) -> bool {
	old := normalize_hsva(s.hsva)
	set_color(s, preset_color_at(cfg, idx))
	return normalize_hsva(s.hsva) != old
}

// input consumes one event while mutating s. Pointer_Down on
// the SV triangle, the wheel ring or the Alpha pill starts a
// drag (focus follows the press) and jumps the value to the
// press point; Pointer_Move drags with capture (SV clamps to
// the triangle, Hue follows the angle anywhere, Alpha clamps
// to 0..1), and Pointer_Up applies the release point then
// ends capture. Preset swatches activate on Pointer_Down;
// the single preview chip only takes focus. Arrow keys nudge
// S/V by 0.01 (0.1 with Shift) while focused; other keys,
// wheel and text are never consumed. Cancel and window-focus
// loss end any drag. A disabled Config ignores every event
// and clears capture. Nil-safe.
input :: proc(s: ^State, ev: ui.Event, cfg: Config) -> Result {
	if s == nil {
		return {}
	}
	if cfg.disabled {
		s.drag = .None
		return {}
	}
	#partial switch e in ev {
	case ui.Pointer_Move:
		s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
		if s.drag != .None {
			return Result{changed = apply_drag(s, compute_geom(cfg), e.x, e.y), handled = true}
		}
	case ui.Pointer_Down:
		return input_down(s, e, cfg)
	case ui.Pointer_Up:
		return input_up(s, e, cfg)
	case ui.Key:
		return input_key(s, e)
	case ui.Window_Focus:
		if !e.gained {
			s.drag = .None
			s.ptr_valid = false
		}
	case ui.Cancel:
		s.drag = .None
		s.ptr_valid = false
	}
	return {}
}

input_down :: proc(s: ^State, e: ui.Pointer_Down, cfg: Config) -> Result {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if e.button != 1 {
		return {}
	}
	g := compute_geom(cfg)
	if !g.valid {
		return {}
	}
	hue_now := normalize_hsva(s.hsva).h
	if tri_hit(g, hue_now, e.x, e.y) {
		s.drag = .SV
		s.focused = true
		return Result{changed = apply_sv(s, g, e.x, e.y), handled = true}
	}
	if hue_hit(g, e.x, e.y) {
		s.drag = .Hue
		s.focused = true
		return Result{changed = apply_hue(s, g, e.x, e.y), handled = true}
	}
	if g.show_alpha && pill_hit(g.alpha, e.x, e.y) {
		s.drag = .Alpha
		s.focused = true
		return Result{changed = apply_alpha(s, g, e.y), handled = true}
	}
	if idx := preset_at(g, e.x, e.y); idx >= 0 {
		s.focused = true
		return Result{changed = activate_preset(s, cfg, idx), handled = true}
	}
	if point_in(g.curr, e.x, e.y) {
		s.focused = true
		return Result{handled = true}
	}
	s.focused = false
	return {}
}

input_up :: proc(s: ^State, e: ui.Pointer_Up, cfg: Config) -> Result {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if e.button != 1 {
		return {}
	}
	if s.drag == .None {
		return {}
	}
	changed := apply_drag(s, compute_geom(cfg), e.x, e.y)
	s.drag = .None
	return Result{changed = changed, handled = true}
}

input_key :: proc(s: ^State, e: ui.Key) -> Result {
	if !s.focused || !e.down || e.ctrl || e.alt {
		return {}
	}
	step: f32 = 0.1 if e.shift else 0.01
	old := normalize_hsva(s.hsva)
	n := old
	switch e.code {
	case .Left:
		n.s = clamp01(n.s - step)
	case .Right:
		n.s = clamp01(n.s + step)
	case .Up:
		n.v = clamp01(n.v + step)
	case .Down:
		n.v = clamp01(n.v - step)
	case .None, .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .Home, .End, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return {}
	}
	s.hsva = n
	return Result{changed = n != old, handled = true}
}

// cursor_kind reports Pointer over the SV triangle, the Hue
// wheel ring, the Alpha pill, preview pill or preset
// swatches (and anywhere while a drag is captured), Default
// elsewhere, when disabled, or with no tracked pointer.
cursor_kind :: proc(s: ^State, cfg: Config) -> ui.Cursor_Kind {
	if s == nil || cfg.disabled {
		return .Default
	}
	if s.drag != .None {
		return .Pointer
	}
	if !s.ptr_valid {
		return .Default
	}
	g := compute_geom(cfg)
	if !g.valid {
		return .Default
	}
	hue_now := normalize_hsva(s.hsva).h
	if tri_hit(g, hue_now, s.ptr_x, s.ptr_y) || hue_hit(g, s.ptr_x, s.ptr_y) ||
	   (g.show_alpha && pill_hit(g.alpha, s.ptr_x, s.ptr_y)) ||
	   point_in(g.curr, s.ptr_x, s.ptr_y) ||
	   preset_at(g, s.ptr_x, s.ptr_y) >= 0 {
		return .Pointer
	}
	return .Default
}
