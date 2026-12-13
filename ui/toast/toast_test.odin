#+build !js
// toast tests: fake text (tooltip style), scripted clocks and
// exact placement geometry. Package-internal state (slots,
// stored hit rects) is inspected where placement is the
// contract.
package toast

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Fake_Text :: struct {
	char_w: i32,
}

fake_measure :: proc(ctx: rawptr, text: string, style: ui.Text_Style) -> (i32, i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	return i32(len(text)) * ft.char_w, style.size_px, nil
}

fake_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x: i32, baseline: i32, text: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	w := min(i32(len(text)) * ft.char_w, max_w)
	h := max(1, style.size_px * 2 / 3)
	if w > 0 && h > 0 {
		canvas.fill_rect(c, {x, baseline - h, w, h}, color)
	}
	return w, nil
}

fake_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (i32, i32, i32) {
	_ = ctx
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

Rig :: struct {
	st:     State,
	fake:   Fake_Text,
	th:     theme.Theme,
	pixels: []u32,
	w:      i32,
	h:      i32,
}

rig_make :: proc(t: ^testing.T, w: i32 = 320, h: i32 = 240) -> ^Rig {
	_ = t
	r := new(Rig)
	r.w, r.h = w, h
	r.pixels = make([]u32, int(w) * int(h))
	r.fake.char_w = 6
	theme.init(&r.th)
	return r
}

rig_free :: proc(r: ^Rig) {
	delete(r.pixels)
	free(r)
}

rig_canvas :: proc(r: ^Rig) -> canvas.Canvas {
	return canvas.canvas_make(r.pixels, r.w, r.h, r.w)
}

iface_of :: proc(r: ^Rig) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics,
	}
}

count_color_in :: proc(r: ^Rig, rect: canvas.Rect, col: u32) -> int {
	n := 0
	for yy in rect.y ..< rect.y + rect.h {
		for xx in rect.x ..< rect.x + rect.w {
			if xx >= 0 && yy >= 0 && xx < r.w && yy < r.h && r.pixels[int(yy) * int(r.w) + int(xx)] == col {
				n += 1
			}
		}
	}
	return n
}

center_of :: proc(rect: canvas.Rect) -> (i32, i32) {
	return rect.x + rect.w / 2, rect.y + rect.h / 2
}

send_move :: proc(s: ^State, x: i32, y: i32) -> Result {
	return input(s, ui.Event(ui.Pointer_Move{x = x, y = y}))
}

send_down :: proc(s: ^State, x: i32, y: i32, button: i32 = 1) -> Result {
	return input(s, ui.Event(ui.Pointer_Down{x = x, y = y, button = button, serial = 1}))
}

send_up :: proc(s: ^State, x: i32, y: i32, button: i32 = 1) -> Result {
	return input(s, ui.Event(ui.Pointer_Up{x = x, y = y, button = button, serial = 1}))
}

@(test)
test_zero_and_nil_safe :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: State
	testing.expect(t, st.corner == .Bottom_Right, "zero state anchors Bottom_Right")
	testing.expect(t, MAX_TOASTS == 6 && DEFAULT_DURATION_MS == 3500, "contract constants")
	testing.expect(t, count(nil) == 0 && count(&st) == 0, "nil/zero count is 0")
	testing.expect(t, push(nil, .Info, "hi", 0) == 0, "nil push returns 0")
	testing.expect(t, !dismiss(nil, 1) && !dismiss(&st, 1) && !dismiss(&st, 0), "dismiss misses are false")
	clear(nil)
	clear(&st)
	testing.expect(t, !tick(nil, 1000) && !tick(&st, 1000), "nil/zero tick is a no-op")
	d, armed := next_deadline_ms(nil)
	testing.expect(t, d == 0 && !armed, "nil deadline")
	d, armed = next_deadline_ms(&st)
	testing.expect(t, d == 0 && !armed, "empty deadline")
	testing.expect(t, cursor_kind(nil) == .Default && cursor_kind(&st) == .Default, "nil/zero cursor")
	testing.expect(t, input(nil, ui.Event(ui.Pointer_Down{x = 1, y = 1, button = 1})) == Result{}, "nil input")
	testing.expect(t, input(&st, ui.Event(ui.Pointer_Down{x = 1, y = 1, button = 1})) == Result{}, "empty-stack input not handled")
	if _, ok := item_at(nil, 0); ok {
		testing.expect(t, false, "nil item_at")
	}
	if _, ok := item_at(&st, 0); ok {
		testing.expect(t, false, "empty item_at")
	}
	push(&st, .Info, "Hello", 0)
	testing.expect(t, !draw(nil, rig_canvas(r), iface_of(r), r.th), "nil draw paints nothing")
	testing.expect(t, !draw(&st, rig_canvas(r), ui.Text_Iface{}, r.th), "nil text procs rejected")
	testing.expect(t, !draw(&st, canvas.Canvas{}, iface_of(r), r.th), "zero canvas rejected")
	testing.expect(t, draw(&st, rig_canvas(r), iface_of(r), r.th), "valid draw after failures")
}

@(test)
test_push_ids_defaults_and_copy :: proc(t: ^testing.T) {
	st: State
	buf: [16]u8
	n := copy(buf[:], "transient")
	id1 := push(&st, .Success, string(buf[:n]), 1000, 0, "Undo")
	id2 := push(&st, .Info, "second", 2000, 500)
	testing.expect(t, id1 != 0 && id2 != 0 && id1 != id2, "ids unique and non-zero")
	testing.expect(t, id2 == id1 + 1, "ids increase")
	copy(buf[:], "XXXXXXXYY")
	it, ok := item_at(&st, 0)
	testing.expect(t, ok && it.id == id1 && it.kind == .Success, "first toast stored oldest-first")
	testing.expect(t, it.message == "transient", "message copied: later buffer mutation does not leak in")
	testing.expect(t, it.action == "Undo", "action copied")
	testing.expect(t, it.created_ms == 1000 && it.duration_ms == DEFAULT_DURATION_MS, "zero duration uses the default")
	it2, ok2 := item_at(&st, 1)
	testing.expect(t, ok2 && it2.duration_ms == 500 && it2.action == "", "custom duration, empty action")
	// Overlong strings truncate on the inline buffer size.
	big: [256]u8
	for i in 0 ..< len(big) {
		big[i] = 'a'
	}
	act: [40]u8
	for i in 0 ..< len(act) {
		act[i] = 'b'
	}
	st2: State
	push(&st2, .Warning, string(big[:]), 0, 100, string(act[:]))
	it3, _ := item_at(&st2, 0)
	testing.expect(t, len(it3.message) == MAX_MESSAGE, "message truncated to MAX_MESSAGE")
	testing.expect(t, len(it3.action) == MAX_ACTION, "action truncated to MAX_ACTION")
}

@(test)
test_evict_oldest_when_full :: proc(t: ^testing.T) {
	st: State
	ids: [8]u32
	for i in 0 ..< 7 {
		ids[i] = push(&st, .Info, "toast", u64(i * 100))
	}
	testing.expect(t, count(&st) == MAX_TOASTS, "stack capped at MAX_TOASTS")
	testing.expect(t, !dismiss(&st, ids[0]), "oldest toast was evicted")
	testing.expect(t, dismiss(&st, ids[1]), "second-oldest survived eviction")
	ids[7] = push(&st, .Info, "again", 1000)
	testing.expect(t, count(&st) == MAX_TOASTS, "push after a dismiss refills without eviction")
	it, ok := item_at(&st, 0)
	testing.expect(t, ok && it.id == ids[2], "order stays oldest-first after eviction")
	testing.expect(t, ids[7] != 0 && ids[7] > ids[6], "new id still increasing")
}

@(test)
test_dismiss_clear_count :: proc(t: ^testing.T) {
	st: State
	a := push(&st, .Info, "a", 0)
	b := push(&st, .Info, "b", 0)
	c := push(&st, .Info, "c", 0)
	testing.expect(t, count(&st) == 3)
	testing.expect(t, dismiss(&st, b), "middle dismiss succeeds")
	testing.expect(t, count(&st) == 2 && !dismiss(&st, b), "re-dismiss is false")
	it0, _ := item_at(&st, 0)
	it1, _ := item_at(&st, 1)
	testing.expect(t, it0.id == a && it1.id == c, "survivors keep order, compacted")
	testing.expect(t, !dismiss(&st, 9999), "unknown id dismiss is false")
	clear(&st)
	testing.expect(t, count(&st) == 0 && !dismiss(&st, a), "clear empties the stack")
	d, armed := next_deadline_ms(&st)
	testing.expect(t, d == 0 && !armed, "cleared stack has no deadline")
	next := push(&st, .Info, "d", 0)
	testing.expect(t, next > c, "ids are not reused across a clear")
}

@(test)
test_tick_expiry_and_deadline :: proc(t: ^testing.T) {
	st: State
	push(&st, .Info, "short", 1000, 1000)
	push(&st, .Info, "long", 1100, 5000)
	push(&st, .Info, "default", 1200)
	d, armed := next_deadline_ms(&st)
	testing.expect(t, armed && d == 2000, "earliest deadline is first toast expiry")
	testing.expect(t, !tick(&st, 1999) && count(&st) == 3, "nothing expires before its deadline")
	testing.expect(t, tick(&st, 2000) && count(&st) == 2, "expires exactly at duration (>=)")
	d, armed = next_deadline_ms(&st)
	testing.expect(t, armed && d == 4700, "next deadline is the default-duration toast (1200+3500)")
	testing.expect(t, tick(&st, 4700) && count(&st) == 1, "default-duration toast expires at 3500ms")
	d, armed = next_deadline_ms(&st)
	testing.expect(t, armed && d == 6100, "last deadline is 1100+5000")
	testing.expect(t, tick(&st, 6100) && count(&st) == 0, "all expired")
	_, armed = next_deadline_ms(&st)
	testing.expect(t, !armed && !tick(&st, 99999), "empty stack stays quiet")
}

@(test)
test_clock_regression_and_saturation :: proc(t: ^testing.T) {
	st: State
	push(&st, .Error, "boom", 5000, 1000)
	testing.expect(t, !tick(&st, 4000) && count(&st) == 1, "regressed clock never expires (no unsigned wrap)")
	testing.expect(t, !tick(&st, 4999) && !tick(&st, 5000), "zero elapsed does not expire")
	testing.expect(t, !tick(&st, 5999) && tick(&st, 6000), "normal expiry after regression")
	st2: State
	push(&st2, .Info, "late", max(u64) - 10, 1000)
	d, armed := next_deadline_ms(&st2)
	testing.expect(t, armed && d == max(u64), "deadline saturates at max(u64)")
	testing.expect(t, !tick(&st2, max(u64)), "only 10ms elapsed, not 1000")
}

@(test)
test_draw_corners_exact_geometry :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// "Hello" = 30px; w = 2+16+30+6+24(dismiss) = 78, h = 2+8+24 = 34.
	cases := [4]struct {
		corner: Corner,
		x, y:   i32,
	}{
		{.Bottom_Right, 230, 194},
		{.Bottom_Left, 12, 194},
		{.Top_Right, 230, 12},
		{.Top_Left, 12, 12},
	}
	for tc in cases {
		clear(&r.st)
		r.st.corner = tc.corner
		push(&r.st, .Info, "Hello", 0)
		testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th), "draw succeeds")
		rect := r.st.slots[0].rect
		testing.expect(t, rect.w == 78 && rect.h == 34, "card sized to message + dismiss + padding")
		testing.expect(t, rect.x == tc.x && rect.y == tc.y, "card anchored in the requested corner at 12px")
		testing.expect(t, count_color_in(r, rect, u32(r.th.surface)) > 0, "surface fill painted")
		testing.expect(t, count_color_in(r, rect, u32(r.th.text)) > 0, "message ink painted")
		testing.expect(t, count_color_in(r, rect, u32(r.th.border)) > 0, "Info border is the neutral border")
		testing.expect(t, r.st.slots[0].dismiss_rect.w == 24, "dismiss button stored as hit rect")
		testing.expect(t, r.st.slots[0].action_rect.w == 0, "no action button without an action")
	}
}

@(test)
test_stacking_gap_and_order :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	push(&r.st, .Info, "Hello", 0)
	push(&r.st, .Info, "World!", 0)
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	// Bottom_Right: oldest sits on the corner edge, newest above it.
	b0 := r.st.slots[0].rect
	b1 := r.st.slots[1].rect
	testing.expect(t, b0.y + b0.h == 240 - EDGE_MARGIN, "oldest toast owns the bottom edge")
	testing.expect(t, b0.y - b1.y - b1.h == STACK_GAP, "8px gap between stacked cards")
	testing.expect(t, STACK_GAP == 8 && EDGE_MARGIN == 12, "contract spacing constants")
	// Top_Left: oldest at the top, newest below it.
	clear(&r.st)
	r.st.corner = .Top_Left
	push(&r.st, .Info, "Hello", 0)
	push(&r.st, .Info, "World!", 0)
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	t0 := r.st.slots[0].rect
	t1 := r.st.slots[1].rect
	testing.expect(t, t0.y == EDGE_MARGIN && t0.x == EDGE_MARGIN, "oldest owns the top-left corner")
	testing.expect(t, t1.y - t0.y - t0.h == STACK_GAP, "stack grows downward from a top corner")
}

@(test)
test_clamping_small_canvas_and_overflow_stack :: proc(t: ^testing.T) {
	r := rig_make(t, 120, 90)
	defer rig_free(r)
	big: [100]u8
	for i in 0 ..< len(big) {
		big[i] = 'a'
	}
	push(&r.st, .Info, string(big[:]), 0)
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	rect := r.st.slots[0].rect
	testing.expect(t, rect.x >= EDGE_MARGIN, "wide toast starts at the 12px margin")
	testing.expect(t, rect.x + rect.w <= r.w - EDGE_MARGIN, "wide toast ends inside the right margin")
	testing.expect(t, rect.y >= EDGE_MARGIN && rect.y + rect.h <= r.h - EDGE_MARGIN, "toast inside vertical margins")
	// A six-toast stack on a short canvas stays on-canvas.
	r2 := rig_make(t, 320, 120)
	defer rig_free(r2)
	for _ in 0 ..< MAX_TOASTS {
		push(&r2.st, .Info, "Hello", 0)
	}
	testing.expect(t, draw(&r2.st, rig_canvas(r2), iface_of(r2), r2.th))
	for i in 0 ..< MAX_TOASTS {
		b := r2.st.slots[i].rect
		testing.expect(t, b.x >= 0 && b.y >= 0 && b.x + b.w <= r2.w && b.y + b.h <= r2.h, "overflow stack clamped inside the canvas")
	}
}

@(test)
test_semantic_borders :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cases := [4]struct {
		kind:   Kind,
		border: canvas.Color,
	}{
		{.Info, r.th.border},
		{.Success, r.th.accent},
		{.Warning, WARNING_BORDER},
		{.Error, r.th.danger_border},
	}
	for tc in cases {
		clear(&r.st)
		push(&r.st, tc.kind, "Hello", 0)
		testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
		rect := r.st.slots[0].rect
		testing.expect(t, count_color_in(r, rect, u32(tc.border)) > 0, "semantic border tint painted")
		testing.expect(t, count_color_in(r, rect, u32(r.th.surface)) > 0, "surface fill under the border")
	}
	testing.expect(t, count(&r.st) == 1, "only the last case remains live after clears")
}

@(test)
test_action_click_pair :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	id := push(&r.st, .Info, "Downloaded", 0, 0, "Undo")
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	act := r.st.slots[0].action_rect
	testing.expect(t, act.w > 0 && act.h > 0, "action button rect stored")
	ax, ay := center_of(act)
	testing.expect(t, send_move(&r.st, ax, ay) == Result{}, "move is tracked, never handled")
	testing.expect(t, cursor_kind(&r.st) == .Pointer, "pointer cursor over the action button")
	down := send_down(&r.st, ax, ay)
	testing.expect(t, down.handled && down.action_id == 0 && count(&r.st) == 1, "down arms only, does not activate")
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th), "redraw while pressed")
	testing.expect(t, count_color_in(r, act, u32(shade(r.th.accent, 85, 100))) > 0, "pressed action fill painted")
	up := send_up(&r.st, ax, ay)
	testing.expect(t, up.handled && up.action_id == id && up.dismissed_id == 0, "matched up activates the action")
	testing.expect(t, count(&r.st) == 0, "action click dismisses the toast")
	testing.expect(t, !draw(&r.st, rig_canvas(r), iface_of(r), r.th), "empty stack draws nothing")
}

@(test)
test_dismiss_click_and_cursor :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	id := push(&r.st, .Success, "Saved", 0)
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	dx, dy := center_of(r.st.slots[0].dismiss_rect)
	testing.expect(t, cursor_kind(&r.st) == .Default, "no tracked pointer yet")
	_ = send_move(&r.st, dx, dy)
	testing.expect(t, cursor_kind(&r.st) == .Pointer, "pointer cursor over dismiss")
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th), "redraw shows hover")
	testing.expect(t, count_color_in(r, r.st.slots[0].dismiss_rect, u32(r.th.hover)) > 0, "hovered dismiss fill painted")
	_ = send_move(&r.st, 5, 5)
	testing.expect(t, cursor_kind(&r.st) == .Default, "default cursor off the buttons")
	down := send_down(&r.st, dx, dy)
	testing.expect(t, down.handled && count(&r.st) == 1, "dismiss down arms only")
	up := send_up(&r.st, dx, dy)
	testing.expect(t, up.handled && up.dismissed_id == id && up.action_id == 0, "matched up dismisses")
	testing.expect(t, count(&r.st) == 0, "toast removed by dismiss click")
}

@(test)
test_outside_and_mismatched_clicks_do_not_block :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	push(&r.st, .Info, "Hello", 0, 0, "Undo")
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	rect := r.st.slots[0].rect
	ax, ay := center_of(r.st.slots[0].action_rect)
	// Clicks outside every toast pass straight through.
	testing.expect(t, send_down(&r.st, 5, 5) == Result{}, "outside down not handled")
	testing.expect(t, send_up(&r.st, 5, 5) == Result{}, "outside up not handled")
	// A click on the card body (not a button) is not consumed.
	bx, by := rect.x + 4, rect.y + rect.h / 2
	testing.expect(t, send_down(&r.st, bx, by) == Result{}, "card-body down not handled")
	testing.expect(t, send_up(&r.st, bx, by) == Result{}, "card-body up not handled")
	// A lone up on a button never activates (a pair is required).
	testing.expect(t, send_up(&r.st, ax, ay) == Result{}, "up without down does not activate")
	// Down on the button, up released outside: disarmed, no activation.
	testing.expect(t, send_down(&r.st, ax, ay).handled, "button down handled")
	testing.expect(t, send_up(&r.st, 5, 5) == Result{}, "up outside the armed button not handled")
	testing.expect(t, count(&r.st) == 1, "toast survives mismatched clicks")
	// Non-pointer events are never consumed.
	esc := input(&r.st, ui.Event(ui.Key{code = .Escape, down = true}))
	testing.expect(t, esc == Result{} && count(&r.st) == 1, "Escape is not consumed by toasts")
	// Non-primary buttons never activate.
	dx, dy := center_of(r.st.slots[0].dismiss_rect)
	testing.expect(t, send_down(&r.st, dx, dy, 3) == Result{}, "right-button down ignored")
	testing.expect(t, send_up(&r.st, dx, dy, 3) == Result{}, "right-button up ignored")
	testing.expect(t, count(&r.st) == 1, "toast survives non-primary clicks")
}

@(test)
test_input_requires_fresh_geometry :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	push(&r.st, .Info, "Hello", 0, 0, "Undo")
	ax, ay: i32 = 248, 220
	testing.expect(t, send_down(&r.st, ax, ay) == Result{}, "no hit-test before the first draw")
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	cx, cy := center_of(r.st.slots[0].dismiss_rect)
	push(&r.st, .Info, "Newer", 0)
	testing.expect(t, send_down(&r.st, cx, cy) == Result{}, "mutation invalidates stored rects")
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	cx, cy = center_of(r.st.slots[0].dismiss_rect)
	testing.expect(t, send_down(&r.st, cx, cy).handled, "oldest toast hittable again after redraw")
	_ = send_up(&r.st, cx, cy)
	testing.expect(t, count(&r.st) == 1, "only the clicked toast was dismissed")
}

@(test)
test_expiry_disarms_press_and_draw_follows_state :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	id := push(&r.st, .Warning, "Soon gone", 1000, 100, "Undo")
	testing.expect(t, draw(&r.st, rig_canvas(r), iface_of(r), r.th))
	testing.expect(t, !draw(&r.st, rig_canvas(r), ui.Text_Iface{}, r.th), "broken text iface draws nothing")
	testing.expect(t, count(&r.st) == 1, "failed draw keeps the toast")
	ax, ay := center_of(r.st.slots[0].action_rect)
	testing.expect(t, send_down(&r.st, ax, ay).handled, "press armed on the action button")
	testing.expect(t, tick(&r.st, 1100) && count(&r.st) == 0, "toast expires while pressed")
	testing.expect(t, send_up(&r.st, ax, ay) == Result{}, "expired press cannot activate")
	testing.expect(t, !draw(&r.st, rig_canvas(r), iface_of(r), r.th), "nothing left to draw")
	_ = id
}