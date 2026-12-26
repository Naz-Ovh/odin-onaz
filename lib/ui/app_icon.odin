// App-supplied icons (UIM M3): a borrowed stroked path set an
// application owns (for example the path data produced by an
// app-side icon compiler), drawn anywhere a built-in
// canvas.Icon is accepted. onaz ships no app glyphs here: the
// points live in caller storage and must outlive every frame
// that stages them, exactly like Image_View pixels.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// App_Icon is one app-owned stroked glyph. subpaths are
// polylines in design coordinates (the iconc 24-unit grid by
// default); closed contours stroke back to their start.
// design_size <= 0 means 24 design units across the box.
// stroke_width <= 0 means the house 1.5 design-unit stroke.
App_Icon :: struct {
	subpaths:    []canvas.Path_Subpath,
	design_size: f32,
	stroke_width: f32,
}

// Icon_Ref is the unified icon handle: an app glyph wins over
// the built-in canvas.Icon when both are set, and the zero
// value draws nothing. Widgets keep their old canvas.Icon
// arguments; an Icon_Ref in opts (or in a menu item / table
// cell) overrides them when it names an icon.
Icon_Ref :: struct {
	builtin:    canvas.Icon,
	app:        ^App_Icon,
	has_builtin: bool,
}

// icon_ref_builtin wraps a built-in glyph.
icon_ref_builtin :: proc(icon: canvas.Icon) -> Icon_Ref {
	return {builtin = icon, has_builtin = true}
}

// icon_ref_app wraps an app-owned glyph (nil stays empty).
icon_ref_app :: proc(icon: ^App_Icon) -> Icon_Ref {
	return {app = icon}
}

// icon_ref_empty reports whether ref names no glyph.
icon_ref_empty :: proc(ref: Icon_Ref) -> bool {
	return ref.app == nil && !ref.has_builtin
}

// eff_icon_ref resolves a widget's old canvas.Icon argument
// plus its Icon_Ref override: a non-empty ref wins, otherwise
// the positional built-in (when has_pos) is used.
eff_icon_ref :: proc(pos: canvas.Icon, has_pos: bool, ref: Icon_Ref) -> Icon_Ref {
	if !icon_ref_empty(ref) {
		return ref
	}
	if has_pos {
		return icon_ref_builtin(pos)
	}
	return {}
}

// app_icon_design_size resolves the design grid (24 units).
app_icon_design_size :: proc(icon: ^App_Icon) -> f32 {
	if icon == nil || !(icon.design_size > 0) {
		return 24
	}
	return icon.design_size
}

// app_icon_stroke resolves the stroke width in design units.
app_icon_stroke :: proc(icon: ^App_Icon) -> f32 {
	if icon == nil || !(icon.stroke_width > 0) {
		return 1.5
	}
	return icon.stroke_width
}

// draw_app_icon strokes icon into the size square at (x, y) in
// color, scaling design coordinates with the canvas transform
// (pushed and popped here, so caller transform state is kept).
draw_app_icon :: proc(c: ^canvas.Canvas, icon: ^App_Icon, x, y, size: i32, color: canvas.Color) {
	if c == nil || icon == nil || size <= 0 || len(icon.subpaths) == 0 || u32(color) >> 24 == 0 {
		return
	}
	if !canvas.canvas_push_transform(c) {
		return
	}
	defer { _ = canvas.canvas_pop_transform(c) }
	k := f32(size) / app_icon_design_size(icon)
	canvas.canvas_concat_transform(c, canvas.transform_multiply(
		canvas.transform_translate(f32(x), f32(y)), canvas.transform_scale(k, k)))
	style := canvas.stroke_style_make(app_icon_stroke(icon), .Round, .Round, 4)
	canvas.stroke_path_paint(c, icon.subpaths, style, canvas.paint_solid(color))
}

// draw_icon_ref draws ref (app glyph first, then built-in) in
// the size square at (x, y); an empty ref draws nothing.
draw_icon_ref :: proc(c: ^canvas.Canvas, ref: Icon_Ref, x, y, size: i32, color: canvas.Color) {
	if ref.app != nil {
		draw_app_icon(c, ref.app, x, y, size, color)
		return
	}
	if ref.has_builtin {
		canvas.draw_icon(c, ref.builtin, x, y, size, color)
	}
}

// record_app_icon records icon into l scaled to the size square at (x, y).
record_app_icon :: proc(l: ^dl.List, icon: ^App_Icon, x, y, size: i32, color: canvas.Color) {
	if l == nil || icon == nil || size <= 0 || len(icon.subpaths) == 0 || u32(color) >> 24 == 0 {
		return
	}
	dl.draw_line_icon(l, icon.subpaths, x, y, size, app_icon_design_size(icon), app_icon_stroke(icon), color)
}

// record_icon_ref records ref (app glyph first, then built-in) into l.
record_icon_ref :: proc(l: ^dl.List, ref: Icon_Ref, x, y, size: i32, color: canvas.Color) {
	if ref.app != nil {
		record_app_icon(l, ref.app, x, y, size, color)
		return
	}
	if ref.has_builtin {
		dl.draw_icon(l, ref.builtin, x, y, size, color)
	}
}

// comm_icon_ref resolves a committed node's icon: the staged
// Icon_Ref when set, else its built-in canvas.Icon.
comm_icon_ref :: proc(n: ^Node) -> Icon_Ref {
	if !icon_ref_empty(n.c_icon_ref) {
		return n.c_icon_ref
	}
	return icon_ref_builtin(n.c_icon)
}

// icon_slot_w is the device width a leading icon slot takes
// when ref names a glyph (size plus the gap after it).
icon_slot_w :: proc(ctx: ^Context, ref: Icon_Ref, size_logical: i32) -> i32 {
	if icon_ref_empty(ref) {
		return 0
	}
	return sat_add(scale_px(ctx, size_logical), scale_px(ctx, ctx.theme.gap))
}
