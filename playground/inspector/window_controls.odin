// Custom/native window chrome for the inspector header: mode
// configuration (called by the host before every draw), the drag
// region, one-shot window actions, and the post-paint canvas pass
// that draws native-style caption glyphs over real ghost buttons
// plus the bottom-right resize grip. Glyph colours come from the
// theme, except the close button's hover fill (native red) with a
// white glyph on top. No host imports: the host owns the window
// and interprets actions, drag_region, and should_close.
package inspector

import "onaz:gfx/canvas"
import overlay "onaz:ui/overlay"

// Window_Action is a committed caption-button request, delivered
// once by take_window_action. Close is not an action here; it
// latches should_close instead (see inspector.odin).
Window_Action :: enum {
	None,
	Minimize,
	Toggle_Maximize,
}

Glyph_Kind :: enum {
	Minimize,
	Maximize_Button,
	Close_Button,
}

// Win_Cfg is the effective window-chrome configuration.
Win_Cfg :: struct {
	custom:    bool,
	resizable: bool,
	maximized: bool,
}

// default_window_config is custom + resizable + not maximized,
// used until configure_window is first called.
default_window_config :: proc() -> Win_Cfg {
	return {true, true, false}
}

// configure_window records the host's window mode. Call it before
// every draw; repeated calls with the same values are free. When
// the effective configuration differs from the last drawn one, the
// next draw forces full damage so the switch repaints coherently
// (mode changes never leave stale pixels, even mid-hover).
configure_window :: proc(s: ^State, custom: bool, resizable: bool, maximized: bool) {
	if s == nil {
		return
	}
	s.win_cfg_set = true
	s.win_desired = {custom, resizable, maximized}
}

// window_config is the desired effective configuration.
window_config :: proc(s: ^State) -> Win_Cfg {
	if s != nil && s.win_cfg_set {
		return s.win_desired
	}
	return default_window_config()
}

// applied_window_config is what the last begun frame used.
applied_window_config :: proc(s: ^State) -> Win_Cfg {
	if s != nil && s.applied_cfg_set {
		return s.applied_cfg
	}
	return default_window_config()
}

// take_window_action returns the pending committed window action
// exactly once, then None until the next caption activation.
take_window_action :: proc(s: ^State) -> Window_Action {
	if s == nil || !s.initialized {
		return .None
	}
	a := s.win_action_pending
	s.win_action_pending = .None
	return a
}

// drag_region returns the header area the host may use to drag the
// window: the top row from its left edge up to the first tool
// button (dark toggle), in canvas pixels. It is {} before the
// first committed frame (or on an uninitialised State). In custom
// mode this covers the title and the blank spacer; in native mode
// it is the empty tool-row lead-in.
drag_region :: proc(s: ^State) -> canvas.Rect {
	if s == nil || !s.initialized || overlay.is_open(&s.ov) {
		// No window drag while an overlay is modal.
		return {}
	}
	top, ok := rect_of(s, "top")
	if !ok {
		return {}
	}
	end_x := top.x + top.w
	if dark, dok := rect_of(s, "dark-toggle"); dok && dark.x > top.x {
		end_x = dark.x
	}
	if end_x <= top.x {
		return {}
	}
	return {top.x, top.y, end_x - top.x, top.h}
}

close_hover_color :: proc() -> canvas.Color {
	return canvas.rgba(0xd9, 0x2b, 0x2b, 255)
}

node_index_of :: proc(s: ^State, id: string) -> int {
	for i in 0..<len(s.ctx.nodes) {
		n := &s.ctx.nodes[i]
		if n.used && !n.staged_new && n.c_id == id {
			return i
		}
	}
	return -1
}

// paint_window_chrome draws caption glyphs over the ghost window
// buttons and the resize grip, after the ui paint, on every
// committed draw (so partial repaints are followed by a redraw).
// The caller's clip is saved and restored. Nothing is drawn in
// native mode: the host's own title bar owns the chrome there.
paint_window_chrome :: proc(s: ^State, c: ^canvas.Canvas) {
	cfg := applied_window_config(s)
	if !cfg.custom {
		return
	}
	saved := c.clip
	canvas.set_clip(c, {0, 0, c.width, c.height})
	paint_caption(s, c, "window-minimize", .Minimize)
	if cfg.resizable {
		paint_caption(s, c, "window-maximize", .Maximize_Button)
	}
	paint_caption(s, c, "window-close", .Close_Button)
	if cfg.resizable && !cfg.maximized {
		paint_resize_grip(c, s.th.muted, s.th.surface)
	}
	c.clip = saved
}

paint_caption :: proc(s: ^State, c: ^canvas.Canvas, id: string, kind: Glyph_Kind) {
	idx := node_index_of(s, id)
	if idx < 0 {
		return
	}
	n := &s.ctx.nodes[idx]
	r := n.c_rect
	if r.w <= 0 || r.h <= 0 {
		return
	}
	// Uniform opaque background first, inset 1px so the existing
	// 1px focused border row is never painted over (focus paint
	// belongs to the ui core; no re-stamp here). Antialiased glyph
	// strokes then blend over the same pixels every frame, so
	// idle redraws are pixel-stable instead of accumulating.
	bg := s.th.surface
	col: canvas.Color = s.th.text
	inner := canvas.Rect{r.x + 1, r.y + 1, max(0, r.w - 2), max(0, r.h - 2)}
	canvas.fill_rect(c, inner, s.th.surface)
	if kind == .Close_Button && (n.hovered || n.pressed) {
		bg = close_hover_color()
		canvas.fill_rect(c, inner, bg)
		col = canvas.rgba(255, 255, 255, 255)
	} else if n.pressed {
		bg = s.th.pressed
		canvas.fill_rect(c, inner, bg)
	} else if n.hovered {
		bg = s.th.hover
		canvas.fill_rect(c, inner, bg)
	}
	switch kind {
	case .Minimize:
		paint_min_glyph(c, r, col)
	case .Maximize_Button:
		paint_max_glyph(c, r, col, bg, applied_window_config(s).maximized)
	case .Close_Button:
		paint_close_glyph(c, r, col)
	}

}

glyph_unit :: proc(r: canvas.Rect) -> i32 {
	return max(1, min(r.w, r.h) / 28)
}

glyph_bar :: proc(c: ^canvas.Canvas, x: i32, y: i32, w: i32, h: i32, col: canvas.Color) {
	if w > 0 && h > 0 {
		canvas.fill_rect(c, {x, y, w, h}, col)
	}
}

paint_min_glyph :: proc(c: ^canvas.Canvas, r: canvas.Rect, col: canvas.Color) {
	k := glyph_unit(r)
	cx := r.x + r.w / 2
	cy := r.y + r.h / 2
	w := 11 * k
	t := max(1, k)
	glyph_bar(c, cx - w / 2, cy + 4 * k - t / 2, w, t, col)
}

glyph_box :: proc(c: ^canvas.Canvas, x0: i32, y0: i32, side: i32, t: i32, col: canvas.Color) {
	glyph_bar(c, x0, y0, side, t, col)
	glyph_bar(c, x0, y0 + side - t, side, t, col)
	glyph_bar(c, x0, y0, t, side, col)
	glyph_bar(c, x0 + side - t, y0, t, side, col)
}

paint_max_glyph :: proc(c: ^canvas.Canvas, r: canvas.Rect, col: canvas.Color, bg: canvas.Color, restored: bool) {
	k := glyph_unit(r)
	t := max(1, k)
	cx := r.x + r.w / 2
	cy := r.y + r.h / 2
	if !restored {
		side := 10 * k
		glyph_box(c, cx - side / 2, cy - side / 2, side, t, col)
		return
	}
	side := 9 * k
	d := 3 * k
	// Back window, upper right; front window occludes its corner.
	glyph_box(c, cx - side / 2 + d, cy - side / 2 - d, side, t, col)
	fx := cx - side / 2 - d
	fy := cy - side / 2 + d
	glyph_bar(c, fx, fy, side, side, bg)
	glyph_box(c, fx, fy, side, t, col)
}

paint_close_glyph :: proc(c: ^canvas.Canvas, r: canvas.Rect, col: canvas.Color) {
	k := glyph_unit(r)
	cx := f32(r.x + r.w / 2)
	cy := f32(r.y + r.h / 2)
	m := f32(5 * k)
	wdt := f32(3) / 2 * f32(k)
	canvas.stroke_line(c, cx - m, cy - m, cx + m, cy + m, wdt, col)
	canvas.stroke_line(c, cx - m, cy + m, cx + m, cy - m, wdt, col)
}

// paint_resize_grip draws three short diagonal ticks stepping away
// from the bottom-right corner. It sits in the corner's empty
// status area; no widget lives in the 8px edge band it hints at.
paint_resize_grip :: proc(c: ^canvas.Canvas, col: canvas.Color, bg: canvas.Color) {
	// Reset the stamp box to uniform opaque surface first so the
	// antialiased ticks blend identically on every redraw.
	box := canvas.Rect{max(0, c.width - 22), max(0, c.height - 22), 22, 22}
	canvas.fill_rect(c, box, bg)
	for i in 0..<3 {
		inset := i32(5 + i * 4)
		x1 := f32(c.width - inset - 6)
		y1 := f32(c.height - inset)
		x2 := f32(c.width - inset)
		y2 := f32(c.height - inset - 6)
		canvas.stroke_line(c, x1, y1, x2, y2, f32(3) / 2, col)
	}
}
