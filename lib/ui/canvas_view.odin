// Canvas view node (U8): an app-drawn surface inside the
// retained tree. The core paints nothing itself beyond the
// damage clear: during paint it invokes the app's draw proc
// with the host canvas (already clipped to the damage ∩ node
// clip), the node's device-pixel rect, and the damage rects
// intersecting it. Pointer (hovered or captured), wheel
// (hovered) and keyboard/text (focused) events are forwarded
// in node-relative device pixels. Apps request partial
// redraws with canvas_view_damage from event callbacks or the
// build; requests made inside the draw proc are queued and
// flushed at the next frame_begin. No OS code: the proc is an
// application callback, never a backend table.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// Canvas_Draw_Fn paints the view. rect and damage are device
// pixels; damage rects are intersected with rect and the
// current clip. The canvas pixel buffer is the host surface:
// draw in absolute surface coordinates inside rect.
Canvas_Draw_Fn :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect)

// Canvas_Event_Kind identifies a forwarded event.
Canvas_Event_Kind :: enum {
	Pointer_Move,
	Pointer_Down,
	Pointer_Up,
	Pointer_Wheel,
	Key,
	Text_Input,
	Focus_Gained,
	Focus_Lost,
}

// Canvas_Event is one forwarded input, coordinates relative to
// the node rect origin (device px). key carries the portable
// Key for Key events; bytes is valid only during the call.
Canvas_Event :: struct {
	kind:   Canvas_Event_Kind,
	x, y:   i32,
	button: i32,
	clicks: i32,
	dx, dy: i32,
	key:    Key,
	bytes:  []u8,
}

// Canvas_Event_Fn receives events while the view is hovered,
// captured or focused. user is Canvas_Cbs.user; ctx and
// the node handle let the callback call canvas_view_damage.
// Hover never repaints the view by itself: the app requests what
// it needs with canvas_view_damage.
Canvas_Event_Fn :: proc(user: rawptr, ctx: ^Context, h: Node_Handle, ev: Canvas_Event)

// Canvas_View_Opts for canvas_view. width/height are logical
// px preferred/minimum size (<= 0 defaults to 160x96). focusable
// false (zero) keeps the view out of the Tab chain but pointer
// and wheel events still arrive; true also takes keyboard focus.
// user points at an app-owned Canvas_Cbs bundle (stored on the
// node as its user pointer, so size_of(Node) does not grow);
// nil user paints and delivers nothing.
Canvas_View_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	user:      rawptr,
	width:     i32,
	height:    i32,
	focusable: bool,
	disabled:  bool,
	hidden:    bool,
	name:      string,
	grow:      i32,
	align:     Align,
}

// Canvas_Cbs is the app-owned callback bundle for a view.
Canvas_Cbs :: struct {
	draw:  Canvas_Draw_Fn,
	event: Canvas_Event_Fn,
	user:  rawptr,
}

// canvas_cbs_of resolves a committed node's callback bundle.
canvas_cbs_of :: proc(n: ^Node) -> ^Canvas_Cbs {
	if n.c_user == nil {
		return nil
	}
	return cast(^Canvas_Cbs)n.c_user
}

canvas_view :: proc(ctx: ^Context, id: string, opts: Canvas_View_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Canvas_View)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, "", opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	if opts.user != n.c_user || opts.focusable != n.c_value ||
	   opts.width != n.c_img_opt_w || opts.height != n.c_img_opt_h {
		n.prop_changed = true
	}
	n.s_user = opts.user
	n.s_value = opts.focusable
	n.s_img_opt_w = opts.width
	n.s_img_opt_h = opts.height
	ctx.ui_dirty = true
	return nil
}

// canvas_view_damage requests a repaint of a node-relative
// sub-rect (device px, clipped to the node rect). Call from an
// event callback or after dispatch; during the draw proc the
// request is queued for the next frame.
@(require_results)
canvas_view_damage :: proc(ctx: ^Context, h: Node_Handle, rel: canvas.Rect) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	idx := i32(h.index)
	if !node_ok(ctx, idx, h.generation) || ctx.nodes[idx].kind != .Canvas_View {
		return Ui_Error.Bad_Handle
	}
	n := &ctx.nodes[idx]
	r := canvas.intersect({n.c_rect.x + rel.x, n.c_rect.y + rel.y, rel.w, rel.h}, n.c_rect)
	if !rect_area(r) {
		return nil
	}
	if ctx.painting {
		if ctx.canvas_dmg_n < len(ctx.canvas_dmg) {
			ctx.canvas_dmg[ctx.canvas_dmg_n] = r
			ctx.canvas_dmg_n += 1
		}
		ctx.canvas_view_dirty = true
		return nil
	}
	ctx.canvas_view_ver += 1
	if ctx.canvas_view_ver == 0 {
		ctx.canvas_view_ver = 1
	}
	ctx.ui_dirty = true
	add_damage(ctx, r)
	if ctx.latched != nil {
		return ctx.latched
	}
	return nil
}

// measure_canvas_view sizes from the staged logical size.
measure_canvas_view :: proc(ctx: ^Context, n: ^Node) -> Error {
	w := n.s_img_opt_w
	if w <= 0 {
		w = 160
	}
	h := n.s_img_opt_h
	if h <= 0 {
		h = 96
	}
	n.pref_w = scale_px(ctx, w)
	n.min_w = n.pref_w
	n.pref_h = scale_px(ctx, h)
	n.min_h = n.pref_h
	return nil
}

ui_canvas_view_custom :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	cbs := cast(^Canvas_Cbs)user
	if cbs == nil || cbs.draw == nil || !rect_area(rect) {
		return
	}
	dmg := canvas.intersect(c.clip, rect)
	if !rect_area(dmg) {
		return
	}
	dlist := [1]canvas.Rect{dmg}
	cbs.draw(cbs.user, c, rect, dlist[:])
}

// paint_canvas_view records the app draw proc as a display list
// custom command versioned by ctx.canvas_view_ver.
paint_canvas_view :: proc(ctx: ^Context, n: ^Node) -> Error {
	cbs := canvas_cbs_of(n)
	if cbs == nil || cbs.draw == nil || !rect_area(n.c_rect) {
		return nil
	}
	dl.custom(ctx.dl, n.c_rect, ctx.canvas_view_ver, ui_canvas_view_custom, rawptr(cbs))
	return nil
}

// canvas_deliver forwards one event to a committed view.
canvas_deliver :: proc(ctx: ^Context, idx: i32, ev: Canvas_Event) -> bool {
	if idx <= 0 || int(idx) >= len(ctx.nodes) {
		return false
	}
	n := &ctx.nodes[idx]
	cbs := canvas_cbs_of(n)
	if !n.used || n.staged_new || n.kind != .Canvas_View || n.c_disabled || cbs == nil || cbs.event == nil {
		return false
	}
	rel := ev
	rel.x -= n.c_rect.x
	rel.y -= n.c_rect.y
	cbs.event(cbs.user, ctx, handle_of(ctx, idx), rel)
	return true
}

// canvas_move_ev builds a pointer event in absolute coords;
// canvas_deliver relativizes it.
canvas_ptr_ev :: proc(kind: Canvas_Event_Kind, x, y, button, clicks: i32) -> Canvas_Event {
	return Canvas_Event{kind = kind, x = x, y = y, button = button, clicks = clicks}
}
