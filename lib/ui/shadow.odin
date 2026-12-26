// Drop shadows of the default style, recorded before the shape that casts
// them. An unset (zero) theme colour records nothing.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// shadow_radius keeps the corner of a narrow blur small enough for the
// canvas mask cache; a wider blur is cheap at any corner it is drawn with.
@(private = "file")
shadow_radius :: proc(radius, blur: i32) -> i32 {
	reach := (3 * blur + 1) / 2
	if reach > canvas.SHADOW_MAX_BLUR_R {
		return radius
	}
	return clamp(radius, 0, max(0, canvas.SHADOW_MAX_PATCH - 2 * reach))
}

// record_shadow records one box-shadow of rect; dy and blur are device px.
record_shadow :: proc(l: ^dl.List, rect: canvas.Rect, radius, dy, blur: i32, color: canvas.Color) {
	dl.fill_shadow(l, rect, shadow_radius(radius, blur), blur, 0, dy, color)
}

// draw_shadow is record_shadow drawn straight onto a canvas.
draw_shadow :: proc(c: ^canvas.Canvas, rect: canvas.Rect, radius, dy, blur: i32, color: canvas.Color) {
	canvas.fill_shadow(c, rect, shadow_radius(radius, blur), blur, 0, dy, color)
}

// record_pop_shadow records the large shadow of menus, dialogs and
// toasts; scale is permille.
record_pop_shadow :: proc(l: ^dl.List, rect: canvas.Rect, radius, scale: i32, color, near: canvas.Color) {
	record_shadow(l, rect, radius, scale_at(scale, SHADOW_POP_Y), scale_at(scale, SHADOW_POP_BLUR), color)
	record_shadow(l, rect, radius, scale_at(scale, SHADOW_NEAR_Y), scale_at(scale, SHADOW_NEAR_BLUR), near)
}

// draw_pop_shadow is record_pop_shadow drawn straight onto a canvas.
draw_pop_shadow :: proc(c: ^canvas.Canvas, rect: canvas.Rect, radius, scale: i32, color, near: canvas.Color) {
	draw_shadow(c, rect, radius, scale_at(scale, SHADOW_POP_Y), scale_at(scale, SHADOW_POP_BLUR), color)
	draw_shadow(c, rect, radius, scale_at(scale, SHADOW_NEAR_Y), scale_at(scale, SHADOW_NEAR_BLUR), near)
}

// pop_shadow_bounds is rect grown to hold its pop shadow, for a panel
// layer that would otherwise clip it; rect itself when there is none.
pop_shadow_bounds :: proc(rect: canvas.Rect, scale: i32, color: canvas.Color) -> canvas.Rect {
	if u32(color) >> 24 == 0 {
		return rect
	}
	reach := min((3 * scale_at(scale, SHADOW_POP_BLUR) + 1) / 2, canvas.SHADOW_MAX_REACH)
	dy := scale_at(scale, SHADOW_POP_Y)
	return {rect.x - reach, rect.y - max(0, reach - dy), rect.w + 2 * reach, rect.h + max(0, reach - dy) + reach + dy}
}
