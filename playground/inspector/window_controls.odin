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
import dl "onaz:gfx/display_list"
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

// record_window_chrome records caption glyphs and the resize grip into l.
record_window_chrome :: proc(s: ^State, l: ^dl.List, width, height: i32) {
	cfg := applied_window_config(s)
	if !cfg.custom {
		return
	}
	record_caption(s, l, "window-minimize", .Minimize)
	if cfg.resizable {
		record_caption(s, l, "window-maximize", .Maximize_Button)
	}
	record_caption(s, l, "window-close", .Close_Button)
	if cfg.resizable && !cfg.maximized {
		record_resize_grip(l, width, height, s.th.muted, s.th.surface)
	}
}

record_caption :: proc(s: ^State, l: ^dl.List, id: string, kind: Glyph_Kind) {
	idx := node_index_of(s, id)
	if idx < 0 {
		return
	}
	n := &s.ctx.nodes[idx]
	r := n.c_rect
	if r.w <= 0 || r.h <= 0 {
		return
	}
	bg := s.th.surface
	col: canvas.Color = s.th.text
	inner := canvas.Rect{r.x + 1, r.y + 1, max(0, r.w - 2), max(0, r.h - 2)}
	dl.fill_rect(l, inner, s.th.surface)
	if kind == .Close_Button && (n.hovered || n.pressed) {
		bg = close_hover_color()
		dl.fill_rect(l, inner, bg)
		col = canvas.rgba(255, 255, 255, 255)
	} else if n.pressed {
		bg = s.th.pressed
		dl.fill_rect(l, inner, bg)
	} else if n.hovered {
		bg = s.th.hover
		dl.fill_rect(l, inner, bg)
	}
	switch kind {
	case .Minimize:
		record_min_glyph(l, r, col)
	case .Maximize_Button:
		record_max_glyph(l, r, col, bg, applied_window_config(s).maximized)
	case .Close_Button:
		record_close_glyph(l, r, col)
	}
}

glyph_unit :: proc(r: canvas.Rect) -> i32 {
	return max(1, min(r.w, r.h) / 28)
}

glyph_bar :: proc(l: ^dl.List, x: i32, y: i32, w: i32, h: i32, col: canvas.Color) {
	if w > 0 && h > 0 {
		dl.fill_rect(l, {x, y, w, h}, col)
	}
}

record_min_glyph :: proc(l: ^dl.List, r: canvas.Rect, col: canvas.Color) {
	k := glyph_unit(r)
	cx := r.x + r.w / 2
	cy := r.y + r.h / 2
	w := 11 * k
	t := max(1, k)
	glyph_bar(l, cx - w / 2, cy + 4 * k - t / 2, w, t, col)
}

glyph_box :: proc(l: ^dl.List, x0: i32, y0: i32, side: i32, t: i32, col: canvas.Color) {
	glyph_bar(l, x0, y0, side, t, col)
	glyph_bar(l, x0, y0 + side - t, side, t, col)
	glyph_bar(l, x0, y0, t, side, col)
	glyph_bar(l, x0 + side - t, y0, t, side, col)
}

record_max_glyph :: proc(l: ^dl.List, r: canvas.Rect, col: canvas.Color, bg: canvas.Color, restored: bool) {
	k := glyph_unit(r)
	t := max(1, k)
	cx := r.x + r.w / 2
	cy := r.y + r.h / 2
	if !restored {
		side := 10 * k
		glyph_box(l, cx - side / 2, cy - side / 2, side, t, col)
		return
	}
	side := 9 * k
	d := 3 * k
	glyph_box(l, cx - side / 2 + d, cy - side / 2 - d, side, t, col)
	fx := cx - side / 2 - d
	fy := cy - side / 2 + d
	glyph_bar(l, fx, fy, side, side, bg)
	glyph_box(l, fx, fy, side, t, col)
}

record_close_glyph :: proc(l: ^dl.List, r: canvas.Rect, col: canvas.Color) {
	k := glyph_unit(r)
	cx := f32(r.x + r.w / 2)
	cy := f32(r.y + r.h / 2)
	m := f32(5 * k)
	wdt := f32(3) / 2 * f32(k)
	dl.stroke_line(l, cx - m, cy - m, cx + m, cy + m, wdt, col)
	dl.stroke_line(l, cx - m, cy + m, cx + m, cy - m, wdt, col)
}

record_resize_grip :: proc(l: ^dl.List, width, height: i32, col: canvas.Color, bg: canvas.Color) {
	box := canvas.Rect{max(0, width - 22), max(0, height - 22), 22, 22}
	dl.fill_rect(l, box, bg)
	for i in 0..<3 {
		inset := i32(5 + i * 4)
		x1 := f32(width - inset - 6)
		y1 := f32(height - inset)
		x2 := f32(width - inset)
		y2 := f32(height - inset - 6)
		dl.stroke_line(l, x1, y1, x2, y2, f32(3) / 2, col)
	}
}
