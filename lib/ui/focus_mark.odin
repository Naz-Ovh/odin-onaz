// The mark of a checkbox, radio or toggle: the box or track beside its
// label. Painting and the focus ring share its place.
package ui

import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

// check_box_rect is the checkbox box inside n's committed rect.
check_box_rect :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	rect := n.c_rect
	box := scale_px(ctx, CHECK_SIZE)
	return {rect.x + cpad_px(ctx, n), rect.y + (rect.h - box) / 2, box, box}
}

// switch_track is the bare toggle switch's track inside n's committed rect.
switch_track :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	avail_w := max(0, rect.w - pad)
	w := min(scale_px(ctx, TOGGLE_W), avail_w)
	h := min(scale_px(ctx, TOGGLE_H), max(0, rect.h))
	if w < 1 && avail_w > 0 {
		w = 1
	}
	if h < 1 && rect.h > 0 {
		h = 1
	}
	return {rect.x + pad, rect.y + (rect.h - h) / 2, w, h}
}

// focus_mark is what the default style's focus ring surrounds instead
// of the whole node; ok is false for other kinds and for plain themes.
focus_mark :: proc(ctx: ^Context, n: ^Node) -> (rect: canvas.Rect, radius: i32, ok: bool) {
	if ctx.theme.focus_gap <= 0 {
		return {}, 0, false
	}
	#partial switch n.kind {
	case .Checkbox:
		return check_box_rect(ctx, n), scale_px(ctx, theme.radius_s_of(ctx.theme)), true
	case .Radio:
		_, _, _, x, d := radio_geom(ctx, n)
		return {x, n.c_rect.y + (n.c_rect.h - d) / 2, d, d}, d / 2, true
	case .Toggle:
		track, r := toggle_track_geom(ctx, n)
		return track, r, true
	case .Toggle_Switch:
		track := switch_track(ctx, n)
		return track, round_radius(ctx, track.h), true
	}
	return {}, 0, false
}
