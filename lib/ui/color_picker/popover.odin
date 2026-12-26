// Floating popover for the HSV color picker: the picker,
// drawn by draw() into cfg.bounds, can instead float in an
// anchored panel over the base UI (the usual pattern for a
// Color Preview Button). The caller owns the trigger: call
// open_popover when it activates, forward every event to
// input_popover while is_popover_open (it consumes events
// inside the panel, closes on an outside Pointer_Down or on
// Escape, and keeps active drags running across the panel
// edge until Pointer_Up), then paint the base UI and call
// draw_popover last so the panel stamps on top. The panel
// rect (~276x320) anchors below the trigger rect, flips
// above it when the canvas bottom would overflow, and is
// clamped inside the canvas with a 12px margin (the same
// flip/clamp + dismiss pattern as onaz:ui/overlay). All
// helpers are nil-safe and allocate nothing.
package color_picker

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// POP_W / POP_H are the popover panel size in logical px (the panel
// shrinks to fit a smaller canvas, never past its edges).
POP_W :: 276
POP_H :: 320

// POP_MARGIN is the px kept between the panel and the canvas
// edge when clamping (0 when the canvas is too small for it).
POP_MARGIN :: 12

// POP_GAP is the px between the anchor rect and the panel.
POP_GAP :: 4

// open_popover marks the popover open. It does not move the
// color, the drag or the focus; the panel rect is recomputed
// by the next draw_popover. Nil-safe and idempotent.
open_popover :: proc(s: ^State) {
	if s == nil {
		return
	}
	s.pop_open = true
	s.pop_rect = {}
}

// close_popover dismisses the popover and clears its rect
// (popover_bounds then reports the zero rect). Any active
// drag ends with it. Nil-safe and idempotent.
close_popover :: proc(s: ^State) {
	if s == nil {
		return
	}
	s.pop_open = false
	s.pop_rect = {}
	s.drag = .None
}

// is_popover_open reports whether the popover is open
// (false for a nil state).
is_popover_open :: proc(s: ^State) -> bool {
	return s != nil && s.pop_open
}

// popover_bounds returns the panel rect from the last
// draw_popover, or the zero rect when closed or not yet
// drawn (like onaz:ui/overlay bounds()).
popover_bounds :: proc(s: ^State) -> canvas.Rect {
	if s == nil || !s.pop_open {
		return {}
	}
	return s.pop_rect
}

pop_clamp_axis :: proc(v: i32, size: i32, span: i32, margin: i32) -> i32 {
	hi := span - margin - size
	if hi < margin {
		return margin
	}
	return min(max(v, margin), hi)
}

pop_edge_margin :: proc(span: i32, sc: i32) -> i32 {
	m := ui.scale_at(sc, POP_MARGIN)
	return m if span > 2 * m else 0
}

// popover_rect_for computes the ~276x320 panel rect anchored
// below anchor, flipped above it when the panel would leave
// the canvas at the bottom, and clamped inside a cw x ch
// canvas with POP_MARGIN px to spare.
popover_rect_for :: proc(anchor: canvas.Rect, cw: i32, ch: i32, sc: i32 = 1000) -> canvas.Rect {
	margin_x := pop_edge_margin(cw, sc)
	margin_y := pop_edge_margin(ch, sc)
	pop_gap := ui.scale_at(sc, POP_GAP)
	w := ui.scale_at(sc, POP_W)
	if cw > 2 * margin_x {
		w = min(w, cw - 2 * margin_x)
	} else {
		w = max(0, cw)
	}
	h := ui.scale_at(sc, POP_H)
	if ch > 2 * margin_y {
		h = min(h, ch - 2 * margin_y)
	} else {
		h = max(0, ch)
	}
	x := pop_clamp_axis(anchor.x, w, cw, margin_x)
	y := sat_add(sat_add(anchor.y, anchor.h), pop_gap)
	if sat_add(y, h) > sat_sub(ch, margin_y) {
		above := sat_sub(anchor.y, sat_add(pop_gap, h))
		if above >= margin_y {
			y = above
		}
	}
	y = pop_clamp_axis(y, h, ch, margin_y)
	return canvas.Rect{x, y, w, h}
}

// draw_popover paints the floating picker for s: it computes
// the panel rect anchored at anchor (flipped/clamped inside
// the canvas), stores it in s.pop_rect, paints the flat
// Precision Compact panel surface with its crisp 1px border
// and darker bottom edge, then draws the centered picker
// inside the panel. Returns false for a nil/closed state, a
// nil text iface, an unusable canvas, or a panel too small
// for any wheel. Paint it after the base UI every frame
// while the popover is open.
draw_popover :: proc(s: ^State, c: canvas.Canvas, anchor: canvas.Rect, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil || !s.pop_open {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if c.width <= 0 || c.height <= 0 || c.stride <= 0 || len(c.pixels) == 0 {
		return false
	}
	if i64(len(c.pixels)) < i64(c.stride) * i64(c.height) {
		return false
	}
	sc := scale_for(cfg)
	rect := popover_rect_for(anchor, c.width, c.height, sc)
	s.pop_rect = rect
	cc := c
	if u32(th.surface) >> 24 > 0 {
		radp := paint_radius(rect, th, sc)
		if radp > 0 {
			canvas.fill_rounded_rect(&cc, rect, radp, th.surface)
		} else {
			canvas.fill_rect(&cc, rect, th.surface)
		}
	}
	pcfg := cfg
	pcfg.bounds = rect
	return draw(s, c, pcfg, text, th)
}

// input_popover routes one event while the popover is open
// and reports (res, closed). Escape (key down) closes;
// a Pointer_Down outside popover_bounds closes and is
// consumed (res.handled, closed=true exactly once); window-
// focus loss closes too. Every other event forwards to
// input() with cfg.bounds = the popover rect - including
// moves and the release of an active drag that has left the
// panel, so drags continue cleanly until Pointer_Up.
// closed is true exactly once, on the closing event. A
// closed or nil state is a no-op: ({}, false). Zero alloc.
input_popover :: proc(s: ^State, ev: ui.Event, cfg: Config) -> (res: Result, closed: bool) {
	if s == nil || !s.pop_open {
		return
	}
	#partial switch e in ev {
	case ui.Key:
		if e.down && e.code == .Escape {
			close_popover(s)
			return Result{handled = true}, true
		}
	case ui.Pointer_Down:
		if s.drag == .None && !point_in(s.pop_rect, e.x, e.y) {
			close_popover(s)
			return Result{handled = true}, true
		}
	case ui.Window_Focus:
		if !e.gained {
			close_popover(s)
			return Result{handled = true}, true
		}
	}
	pcfg := cfg
	pcfg.bounds = s.pop_rect
	res = input(s, ev, pcfg)
	return
}
