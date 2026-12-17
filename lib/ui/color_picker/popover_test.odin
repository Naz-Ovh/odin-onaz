#+build !js
// Popover tests for the floating color picker: open/close
// state, anchored-below / flipped-above / clamped panel
// geometry, drags that leave the panel, and outside-click /
// Escape dismissal. Shared rig and helpers come from
// color_picker_test.odin.
package color_picker

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(test)
test_popover_open_draw_flip_and_bounds :: proc(t: ^testing.T) {
	r := rig_make(t, 480, 480)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xff10b981))
	cfg := Config{show_alpha = true, show_swatches = true}
	testing.expect(t, !is_popover_open(&r.st) && popover_bounds(&r.st) == (canvas.Rect{}), "closed initially, bounds zero")
	testing.expect(t, !draw_popover(&r.st, rig_canvas(r), {40, 20, 100, 24}, cfg, iface_of(r), r.th), "draw when closed is false")
	open_popover(&r.st)
	testing.expect(t, is_popover_open(&r.st), "open_popover opens")
	testing.expect(t, draw_popover(&r.st, rig_canvas(r), {40, 20, 100, 24}, cfg, iface_of(r), r.th), "draw below anchor ok")
	rect := popover_bounds(&r.st)
	testing.expect(t, rect.w == POP_W && rect.h == POP_H, "panel is 276x320")
	testing.expect(t, rect.x == 40 && rect.y == 20 + 24 + POP_GAP, "panel below anchor, aligned left")
	testing.expect(t, draw_popover(&r.st, rig_canvas(r), {40, 400, 100, 24}, cfg, iface_of(r), r.th), "draw flipped ok")
	rect = popover_bounds(&r.st)
	testing.expect(t, rect.y + rect.h == 400 - POP_GAP, "panel flips above low anchor")
	testing.expect(t, rect.x >= POP_MARGIN && rect.y >= POP_MARGIN && rect.x + rect.w <= 480 - POP_MARGIN && rect.y + rect.h <= 480 - POP_MARGIN, "flipped panel inside 12px margin")
	testing.expect(t, draw_popover(&r.st, rig_canvas(r), {430, 20, 40, 24}, cfg, iface_of(r), r.th), "draw clamped ok")
	rect = popover_bounds(&r.st)
	testing.expect(t, rect.x + rect.w == 480 - POP_MARGIN, "panel clamped at right margin")
	g := r.st.geom
	testing.expect(t, g.valid && g.inner_rect.x == rect.x + PAD && g.inner_rect.y == rect.y + PAD, "picker padded inside popover panel")
	close_popover(&r.st)
	testing.expect(t, !is_popover_open(&r.st) && popover_bounds(&r.st) == (canvas.Rect{}), "close clears open state and bounds")
}

@(test)
test_popover_input_drag_outside_escape :: proc(t: ^testing.T) {
	r := rig_make(t, 480, 480)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xff3b82f6))
	cfg := Config{show_alpha = true, show_swatches = true}
	open_popover(&r.st)
	testing.expect(t, draw_popover(&r.st, rig_canvas(r), {20, 20, 100, 24}, cfg, iface_of(r), r.th), "draw ok")
	g := r.st.geom
	ex, ey := ring_point(g, 0, ring_mid(g))
	res, closed := input_popover(&r.st, ui.Event(ui.Pointer_Down{x = ex, y = ey, button = 1}), cfg)
	testing.expect(t, res.handled && !closed && is_popover_open(&r.st), "ring down inside panel handled, stays open")
	// Drag far outside the panel: the hue keeps following.
	res, closed = input_popover(&r.st, ui.Event(ui.Pointer_Move{x = i32(g.cx), y = 470}), cfg)
	testing.expect(t, res.handled && !closed, "move outside panel continues drag")
	expect_near(t, r.st.hsva.h, 90, 2, "hue follows pointer outside panel")
	res, closed = input_popover(&r.st, ui.Event(ui.Pointer_Up{x = i32(g.cx), y = 470, button = 1}), cfg)
	testing.expect(t, res.handled && !closed && is_popover_open(&r.st), "up outside panel ends drag, stays open")
	// A preset click inside the panel selects its color.
	g = r.st.geom
	px, py := center_of(g.presets[15])
	res, closed = input_popover(&r.st, ui.Event(ui.Pointer_Down{x = px, y = py, button = 1}), cfg)
	testing.expect(t, res.handled && res.changed && color(&r.st) == BUILTIN_PRESETS[15], "preset click inside popover")
	// Outside Pointer_Down closes and is consumed.
	before := color(&r.st)
	res, closed = input_popover(&r.st, ui.Event(ui.Pointer_Down{x = 470, y = 470, button = 1}), cfg)
	testing.expect(t, closed && res.handled && !res.changed && !is_popover_open(&r.st) && color(&r.st) == before, "outside down closes popover")
	// Input on the closed popover is a no-op.
	res, closed = input_popover(&r.st, ui.Event(ui.Pointer_Down{x = ex, y = ey, button = 1}), cfg)
	testing.expect(t, res == Result{} && !closed, "closed popover input is a no-op")
	// Reopen: Escape closes.
	open_popover(&r.st)
	testing.expect(t, draw_popover(&r.st, rig_canvas(r), {20, 20, 100, 24}, cfg, iface_of(r), r.th), "redraw ok")
	res, closed = input_popover(&r.st, ui.Event(ui.Key{code = .Escape, down = true}), cfg)
	testing.expect(t, closed && res.handled && !is_popover_open(&r.st), "Escape closes popover")
}

@(test)
test_popover_nil_safety :: proc(t: ^testing.T) {
	open_popover(nil)
	close_popover(nil)
	testing.expect(t, !is_popover_open(nil), "nil popover closed")
	testing.expect(t, popover_bounds(nil) == (canvas.Rect{}), "nil bounds zero")
	res, closed := input_popover(nil, ui.Event(ui.Pointer_Down{x = 1, y = 1, button = 1}), Config{})
	testing.expect(t, res == Result{} && !closed, "nil input popover no-op")
	testing.expect(t, !draw_popover(nil, canvas.Canvas{}, {}, Config{}, ui.Text_Iface{}, theme.Theme{}), "nil draw popover false")
}
