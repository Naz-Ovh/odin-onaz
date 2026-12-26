// Layout of the picker inside its bounds: the logical sizes of the parts
// at the frame scale, shared by hit-testing and painting.
package color_picker

import "onaz:gfx/canvas"
import ui "onaz:ui"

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
	scale: i32, // permille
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
	sc := scale_for(cfg)
	g.scale = sc
	pad := ui.scale_at(sc, PAD)
	min_side := ui.scale_at(sc, MIN_SIDE)
	row_gap := ui.scale_at(sc, ROW_GAP)
	swatch_h := ui.scale_at(sc, SWATCH_H)
	swatch_gap := ui.scale_at(sc, SWATCH_GAP)
	alpha_w := ui.scale_at(sc, ALPHA_W)
	alpha_gap := ui.scale_at(sc, ALPHA_GAP)
	chip_side := ui.scale_at(sc, CHIP_SIZE)
	b := cfg.bounds
	b.w = max(0, b.w)
	b.h = max(0, b.h)
	g.bounds = b
	if b.w <= 0 || b.h <= 0 {
		return g
	}
	pad_x := pad
	if b.w < 2 * pad + min_side {
		pad_x = max(0, (b.w - min_side) / 2)
	}
	pad_y := pad
	if b.h < 2 * pad + min_side {
		pad_y = max(0, (b.h - min_side) / 2)
	}
	inner := canvas.Rect{sat_add(b.x, pad_x), sat_add(b.y, pad_y), max(0, b.w - 2 * pad_x), max(0, b.h - 2 * pad_y)}
	g.inner_rect = inner
	n := preset_count_of(cfg)
	cols := min(max(n, 1), SWATCH_COLS)
	rows := 0
	if n > 0 {
		rows = (n + cols - 1) / cols
	}
	readout_h := ui.scale_at(sc, READOUT_H)
	preview_h := ui.scale_at(sc, PREVIEW_H)
	swatch_extra: i32 = 0
	if rows > 0 {
		swatch_extra = row_gap + i32(rows) * swatch_h + i32(rows - 1) * swatch_gap
	}
	bottom := preview_h + row_gap + readout_h + swatch_extra
	top_avail := inner.h - bottom
	if top_avail < ui.scale_at(sc, 16) {
		readout_h = 0
		bottom = preview_h + swatch_extra
		top_avail = inner.h - bottom
	}
	if top_avail < ui.scale_at(sc, 8) {
		readout_h = 0
		preview_h = max(0, inner.h - ui.scale_at(sc, 8) - swatch_extra)
		bottom = preview_h + swatch_extra
		top_avail = inner.h - bottom
	}
	avail_w := inner.w
	if cfg.show_alpha {
		avail_w = max(0, inner.w - alpha_w - alpha_gap)
	}
	side := max(i32(0), min(avail_w, top_avail))
	if side < min_side {
		return g
	}
	g.valid = true
	assembly_w := side
	if cfg.show_alpha {
		assembly_w = sat_add(assembly_w, sat_add(alpha_gap, alpha_w))
	}
	assembly_x := sat_add(inner.x, max(0, (inner.w - assembly_w) / 2))
	g.wheel = canvas.Rect{assembly_x, inner.y, side, side}
	g.sv = g.wheel
	g.hue = g.wheel
	g.cx = f32(assembly_x) + f32(side) / 2
	g.cy = f32(inner.y) + f32(side) / 2
	g.r_outer, g.r_inner, g.r_tri = wheel_radii(side, sc)
	if cfg.show_alpha {
		alpha_x := sat_add(sat_add(assembly_x, side), alpha_gap)
		g.alpha = clamp_rect_in(canvas.Rect{alpha_x, inner.y, alpha_w, side}, inner)
		g.show_alpha = g.alpha.w > 0 && g.alpha.h > 0
	}
	preview_y := sat_add(sat_add(inner.y, side), row_gap)
	chip_h := min(chip_side, preview_h)
	chip_w := min(chip_side, inner.w)
	chip_y := sat_add(preview_y, max(0, (preview_h - chip_h) / 2))
	g.curr = clamp_rect_in(canvas.Rect{inner.x, chip_y, chip_w, chip_h}, b)
	hex_x := sat_add(sat_add(inner.x, chip_w), ui.scale_at(sc, 8))
	hex_w := max(0, sat_sub(sat_add(inner.x, inner.w), hex_x))
	g.hex_rect = clamp_rect_in(canvas.Rect{hex_x, preview_y, hex_w, preview_h}, b)
	y_cursor := sat_add(preview_y, preview_h)
	if readout_h > 0 {
		y_cursor = sat_add(y_cursor, row_gap)
		g.rgba_rect = clamp_rect_in(canvas.Rect{inner.x, y_cursor, inner.w, readout_h}, b)
		y_cursor = sat_add(y_cursor, readout_h)
	}
	if rows > 0 {
		y_cursor = sat_add(y_cursor, row_gap)
		layout_swatches(&g, inner, n, cols, rows, y_cursor)
	}
	return g
}

// layout_swatches fills g.presets[0..<n] in cols columns and
// rows rows starting at y, each row centered horizontally
// inside inner, with SWATCH_GAP between columns and rows
// (the last, possibly partial, row centers on its own width).
layout_swatches :: proc(g: ^Geom, inner: canvas.Rect, n: int, cols: int, rows: int, y: i32) {
	g.preset_n = n
	swatch_h := ui.scale_at(g.scale, SWATCH_H)
	swatch_gap := ui.scale_at(g.scale, SWATCH_GAP)
	each := max(0, (inner.w - i32(cols - 1) * swatch_gap) / i32(cols))
	for row in 0 ..< rows {
		row_n := min(cols, n - row * cols)
		row_w := i32(row_n) * each + i32(max(row_n - 1, 0)) * swatch_gap
		row_x := sat_add(inner.x, max(0, (inner.w - row_w) / 2))
		ry := sat_add(y, i32(row) * sat_add(swatch_h, swatch_gap))
		for col in 0 ..< row_n {
			idx := row * cols + col
			px := sat_add(row_x, i32(col) * sat_add(each, swatch_gap))
			g.presets[idx] = clamp_rect_in(canvas.Rect{px, ry, each, swatch_h}, g.bounds)
		}
	}
}
