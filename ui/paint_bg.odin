// Damage-clear and background-fill elision helpers for
// paint_node (PF2): the damage backdrop write and the square
// fills hidden under an opaque square child fill.
package ui

import "onaz:gfx/canvas"

// bg_plain_rect_fill kinds paint their background with a square
// fill_rect in paint_node (every other kind uses a rounded fill).
bg_plain_rect_fill :: proc(kind: Kind) -> bool {
	return kind != .Button && kind != .Container && kind != .Card &&
		kind != .Icon_Button && kind != .Text_Field && kind != .Text_Area && kind != .Search_Field &&
		kind != .Stepper &&
		kind != .File_Picker && kind != .Chip && kind != .Segmented &&
		kind != .Select_Button && kind != .Nav_Row && kind != .Settings_Card
}

// bg_covered_by_child reports whether one direct child paints
// the node's whole rect with an opaque square fill under a clip
// covering the rect, making the node's own square fill
// invisible pixel-for-pixel (the child paints after it).
bg_covered_by_child :: proc(ctx: ^Context, n: ^Node) -> bool {
	if !bg_plain_rect_fill(n.kind) {
		return false
	}
	pr := n.c_rect
	for ch := n.c_first; ch >= 0; ch = ctx.nodes[ch].c_next {
		cn := &ctx.nodes[ch]
		if !cn.c_visible || !rect_area(cn.c_rect) || !bg_plain_rect_fill(cn.kind) {
			continue
		}
		if u32(widget_bg(ctx, cn)) >> 24 != 0xff {
			continue
		}
		cr := cn.c_rect
		if i64(cr.x) > i64(pr.x) || i64(cr.y) > i64(pr.y) ||
		   i64(cr.x) + i64(cr.w) < i64(pr.x) + i64(pr.w) ||
		   i64(cr.y) + i64(cr.h) < i64(pr.y) + i64(pr.h) {
			continue
		}
		clip := cn.c_clip
		if i64(clip.x) > i64(pr.x) || i64(clip.y) > i64(pr.y) ||
		   i64(clip.x) + i64(clip.w) < i64(pr.x) + i64(pr.w) ||
		   i64(clip.y) + i64(clip.h) < i64(pr.y) + i64(pr.h) {
			continue
		}
		return true
	}
	return false
}

// clear_rect_pixels writes the theme bg directly (no blending), so
// the backdrop under every blended widget fill is deterministic
// regardless of the buffer's previous contents. The rect is
// clipped to the surface once (frame_begin proved
// stride*height <= len(pixels) and stride >= width), so each row
// is a bounds-check-free run over validated offsets.
clear_rect_pixels :: proc(ctx: ^Context, r: canvas.Rect) {
	col := u32(ctx.theme.bg)
	x0 := max(i64(0), i64(r.x))
	y0 := max(i64(0), i64(r.y))
	x1 := min(i64(ctx.surface.width), i64(r.x) + i64(r.w))
	y1 := min(i64(ctx.surface.height), i64(r.y) + i64(r.h))
	if x1 <= x0 || y1 <= y0 {
		return
	}
	w := int(x1 - x0)
	for yy in y0..<y1 {
		base := int(yy) * int(ctx.surface.stride) + int(x0)
		row := ctx.surface.pixels[base:][:w]
		for &pixel in row {
			pixel = col
		}
	}
}
