// Display-list recording for tooltips, mirroring draw() in paint.odin.
package tooltip

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import "onaz:ui/motion"
import theme "onaz:ui/theme"

// OPEN_RISE is how far above its place a tooltip starts, in logical px.
OPEN_RISE :: 4

// opening reports that the last record was not the final one, so the
// host must draw another frame.
opening :: proc(s: ^State) -> bool {
	return s != nil && s.visible && s.appear.phase == .Running
}

// record records the visible tooltip into l and stores its bounds.
record :: proc(s: ^State, l: ^dl.List, width, height: i32, cfg: Config, text: ui.Text_Iface, th: theme.Theme, now_ns: u64 = 0) -> bool {
	if s == nil || !s.visible || l == nil || !l.active {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if width <= 0 || height <= 0 || len(cfg.text) == 0 {
		return false
	}
	cc := canvas.Canvas{width = width, height = height}
	lay := tooltip_layout(&cc, cfg, text, th)
	placed, x, y := place_tooltip(cfg, lay, &cc)
	rect := canvas.Rect{x, y, lay.w, lay.h}
	s.bounds_rect = rect
	s.geom_valid = true
	s.placed_side = placed
	group := ui.panel_begin(l, rect, motion.appear_step(&s.appear, th.motion.mid, motion.MID_MS, -ui.scale_at(lay.scale, OPEN_RISE), now_ns))
	defer ui.panel_end(l, group)
	t := th
	bg := theme.tooltip_bg_of(&t)
	dl.fill_rounded_rect(l, rect, lay.radius, bg)
	record_tooltip_text(l, cfg, text, th, lay, rect)
	// A tooltip the colour of the surface needs an outline to be seen.
	if bg == th.surface {
		record_panel_border(l, rect, lay.radius, th.border, border_bottom_of(th), lay.bw)
	}
	return true
}

@(private="file")
record_panel_border :: proc(l: ^dl.List, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color, bw: i32) {
	if rect.w <= 0 || rect.h <= 0 || rect.w <= 2 * radius {
		dl.stroke_rounded_rect(l, rect, radius, bw, main)
		return
	}
	dl.stroke_rounded_rect(l, rect, radius, bw, main)
	if bottom != main {
		y := f32(rect.y + rect.h) - f32(bw) * 0.5
		dl.stroke_line(l, f32(rect.x + radius), y, f32(rect.x + rect.w - bw - radius), y, f32(bw), bottom)
	}
}

@(private="file")
record_tooltip_text :: proc(l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme, lay: Tooltip_Layout, rect: canvas.Rect) {
	if lay.lines <= 0 || lay.inner_w <= 0 {
		return
	}
	style := ui.Text_Style{size_px = ui.scale_at(lay.scale, th.font_size)}
	inner_x := sat_add(rect.x, sat_add(lay.bw, lay.pad_h))
	cur_y := sat_add(rect.y, sat_add(lay.bw, lay.pad_v))
	sc := Wrap_Scanner{body = cfg.text}
	for _ in 0..<lay.lines {
		line, ok := wrap_next_line(&sc, text, style, lay.inner_w)
		if !ok {
			break
		}
		base := baseline_in(cur_y, lay.line_h, lay.ascent, lay.text_h)
		t := th
		ui.record_text(l, text, inner_x, base, line, style, theme.tooltip_text_of(&t), lay.inner_w)
		cur_y = sat_add(cur_y, lay.line_h)
	}
}
