#+build !js
// overlay tests: fake text (ui-test style), scripted events,
// exact geometry/pixels. Package-internal state is inspected
// where geometry is the contract (row rects, scroll offset).
package overlay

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

// over is the pixel a translucent colour leaves on an opaque one.
over :: proc(bg, fg: canvas.Color) -> u32 {
	px := [1]u32{u32(bg)}
	c := canvas.Canvas{pixels = px[:], width = 1, height = 1, stride = 1, clip = {0, 0, 1, 1}}
	canvas.fill_rect(&c, {0, 0, 1, 1}, fg)
	return px[0]
}

rig_make :: proc(t: ^testing.T, w: i32 = 320, h: i32 = 240) -> ^Rig {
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

px_at :: proc(r: ^Rig, x: i32, y: i32) -> u32 {
	return r.pixels[int(y) * int(r.w) + int(x)]
}

fill_all :: proc(r: ^Rig, col: u32) {
	for i in 0..<len(r.pixels) {
		r.pixels[i] = col
	}
}

iface_of :: proc(r: ^Rig) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics,
	}
}

draw_cfg :: proc(r: ^Rig, cfg: Config) -> bool {
	return draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th)
}

send_key :: proc(r: ^Rig, code: ui.Key_Code, shift: bool = false) -> Result {
	return input(&r.st, ui.Event(ui.Key{code = code, down = true, shift = shift}))
}

send_move :: proc(r: ^Rig, x: i32, y: i32) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Move{x = x, y = y}))
}

send_down :: proc(r: ^Rig, x: i32, y: i32) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 1}))
}

send_up :: proc(r: ^Rig, x: i32, y: i32) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 1}))
}

// send_down_btn / send_up_btn script a specific pointer button
// (1 primary, 3 right) with a host timestamp.
send_down_btn :: proc(r: ^Rig, x: i32, y: i32, button: i32, time_ms: u64) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Down{x = x, y = y, button = button, serial = 1, time_ms = time_ms}))
}

send_up_btn :: proc(r: ^Rig, x: i32, y: i32, button: i32, time_ms: u64) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Up{x = x, y = y, button = button, serial = 1, time_ms = time_ms}))
}

// Local replica of canvas premultiplied-over for single-blend
// pixel expectations.
div255 :: proc(x: u32) -> u32 {
	x2 := x + 128
	return (x2 + (x2 >> 8)) >> 8
}

over_color :: proc(dst: u32, src: u32) -> u32 {
	inv := 255 - (src >> 24)
	a := (src >> 24) + div255((dst >> 24) * inv)
	r := ((src >> 16) & 255) + div255(((dst >> 16) & 255) * inv)
	g := ((src >> 8) & 255) + div255(((dst >> 8) & 255) * inv)
	b := (src & 255) + div255((dst & 255) * inv)
	return a << 24 | r << 16 | g << 8 | b
}

row_center :: proc(r: ^Rig, visible_row: int) -> (i32, i32) {
	row := r.st.row0
	return row.x + row.w / 2, row.y + i32(visible_row) * row.h + row.h / 2
}

count_color_in :: proc(r: ^Rig, rect: canvas.Rect, col: u32) -> int {
	n := 0
	for yy in rect.y..<rect.y + rect.h {
		for xx in rect.x..<rect.x + rect.w {
			if xx >= 0 && yy >= 0 && xx < r.w && yy < r.h && px_at(r, xx, yy) == col {
				n += 1
			}
		}
	}
	return n
}

menu_items := [4]string{"Alpha", "Beta", "Gamma", "Delta"}

menu_cfg :: proc(selected: int) -> Config {
	return Config{
		kind = .Dropdown,
		anchor = {20, 20, 120, 24},
		items = menu_items[:],
		selected = selected,
	}
}

@(test)
test_zero_and_nil_safe :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, !is_open(nil))
	testing.expect(t, !is_open(&r.st))
	open(nil, menu_cfg(0))
	close(nil)
	testing.expect(t, bounds(nil) == canvas.Rect{})
	testing.expect(t, bounds(&r.st) == canvas.Rect{})
	testing.expect(t, cursor_kind(nil) == .Default)
	res := input(nil, ui.Event(ui.Key{code = .Escape, down = true}))
	testing.expect(t, !res.closed && res.index == -1, "nil input is a no-op")
	testing.expect(t, !draw(nil, rig_canvas(r), menu_cfg(0), iface_of(r), r.th), "nil draw paints nothing")
	testing.expect(t, !draw_cfg(r, menu_cfg(0)), "closed draw paints nothing")
	res2 := input(&r.st, ui.Event(ui.Key{code = .Enter, down = true}))
	testing.expect(t, !res2.closed && res2.index == -1, "closed input is a no-op")
}

@(test)
test_dropdown_keyboard :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := menu_cfg(0)
	open(&r.st, cfg)
	testing.expect(t, is_open(&r.st))
	testing.expect(t, draw_cfg(r, cfg), "dropdown draws")
	b := bounds(&r.st)
	testing.expect(t, b.x == 20 && b.y == 20 + 24 + MENU_GAP, "menu below anchor")
	testing.expect(t, b.h == 4 * 26 + 10, "menu height four rows")
	res := send_key(r, .Down)
	testing.expect(t, !res.closed && res.index == -1, "down only navigates")
	_ = send_key(r, .Down)
	res = send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted && res.index == 2, "enter accepts highlighted")
	testing.expect(t, !is_open(&r.st))
	res = send_key(r, .Enter)
	testing.expect(t, !res.closed, "closing result fires exactly once")
	// Escape discards.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .Down)
	res = send_key(r, .Escape)
	testing.expect(t, res.closed && !res.accepted && res.index == -1, "escape dismisses unaccepted")
	// Home/End/Tab/wrap/Space.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .End)
	res = send_key(r, .Enter)
	testing.expect(t, res.accepted && res.index == 3, "End jumps to last")
	open(&r.st, menu_cfg(3))
	_ = draw_cfg(r, menu_cfg(3))
	_ = send_key(r, .Home)
	res = send_key(r, .Space)
	testing.expect(t, res.accepted && res.index == 0, "Home+Space accepts first")
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .Tab)
	res = send_key(r, .Enter)
	testing.expect(t, res.accepted && res.index == 1, "Tab moves highlight down")
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .Up)
	res = send_key(r, .Enter)
	testing.expect(t, res.accepted && res.index == 3, "Up wraps to last")
	// Key release does nothing.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	res = input(&r.st, ui.Event(ui.Key{code = .Enter, down = false}))
	testing.expect(t, !res.closed && is_open(&r.st), "key release ignored")
	close(&r.st)
}

@(test)
test_dropdown_pointer_matched_outside :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := menu_cfg(0)
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	x1, y1 := row_center(r, 1)
	_ = send_down(r, x1, y1)
	res := send_up(r, x1, y1)
	testing.expect(t, res.closed && res.accepted && res.index == 1, "matched down/up activates")
	// Mismatched up: stay open, highlight follows the down item.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	x0, y0 := row_center(r, 0)
	x2, y2 := row_center(r, 2)
	_ = send_down(r, x0, y0)
	res = send_up(r, x2, y2)
	testing.expect(t, !res.closed && is_open(&r.st), "mismatched up does not activate")
	res = send_key(r, .Enter)
	testing.expect(t, res.accepted && res.index == 0, "highlight stayed on down item")
	// Down inside, up outside: stay open (no activation).
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_down(r, x2, y2)
	res = send_up(r, 2, 2)
	testing.expect(t, !res.closed && is_open(&r.st), "up outside only disarms")
	close(&r.st)
	// Outside down dismisses and is consumed exactly once.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	res = send_down(r, 2, 2)
	testing.expect(t, res.closed && !res.accepted && res.index == -1, "outside down dismisses")
	res = send_up(r, 2, 2)
	testing.expect(t, !res.closed, "consumed outside click does not re-fire")
	// Down on the panel border column (inside bounds, no row,
	// x left of row0): consumed, stays open.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	_, ry0 := row_center(r, 0)
	res = send_down(r, b.x, ry0)
	testing.expect(t, !res.closed && is_open(&r.st), "panel border click consumed, stays open")
	res = send_up(r, b.x, ry0)
	testing.expect(t, !res.closed && is_open(&r.st), "border up does nothing")
	close(&r.st)
}

@(test)
test_select_chosen_row_persistent :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	selected := 1 // owned by the caller (inspector), like a real app
	cfg := Config{kind = .Select, anchor = {20, 20, 120, 24}, items = menu_items[:], selected = selected}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	for row in 0..<4 {
		rrect := canvas.Rect{r.st.row0.x, r.st.row0.y + i32(row) * r.st.row0.h, r.st.row0.w, r.st.row0.h}
		if row == 1 {
			expect_chosen(t, r, rrect)
		} else {
			expect_plain(t, r, rrect)
		}
	}
	// Highlight starts at selected; Down+Enter returns the new
	// choice and the caller persists it.
	_ = send_key(r, .Down)
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted && res.index == 2, "select returns new index")
	selected = res.index
	cfg.selected = selected
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	r1 := canvas.Rect{r.st.row0.x, r.st.row0.y + r.st.row0.h, r.st.row0.w, r.st.row0.h}
	r2 := canvas.Rect{r.st.row0.x, r.st.row0.y + 2 * r.st.row0.h, r.st.row0.w, r.st.row0.h}
	expect_chosen(t, r, r2)
	expect_plain(t, r, r1)
	// Escape keeps the caller's selection untouched.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .Down)
	res = send_key(r, .Escape)
	testing.expect(t, !res.accepted && selected == 2, "escape leaves caller selection alone")
}

many_items := [20]string{
	"I00", "I01", "I02", "I03", "I04", "I05", "I06", "I07", "I08", "I09",
	"I10", "I11", "I12", "I13", "I14", "I15", "I16", "I17", "I18", "I19",
}

@(test)
test_menu_overflow_scroll_and_wheel :: proc(t: ^testing.T) {
	r := rig_make(t, 320, 260)
	defer rig_free(r)
	cfg := Config{kind = .Dropdown, anchor = {20, 20, 120, 24}, items = many_items[:]}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	// The window sizes to the screen: 260px canvas minus 8px
	// edge margins and the 10px frame fits 9 rows of 26px
	// (more than the old 8-row cap), and the panel fits.
	testing.expect(t, r.st.visible_n == 9, "visible rows fit the canvas")
	testing.expect(t, r.st.visible_n > MAX_VISIBLE_ROWS, "window grows past the old cap on a tall canvas")
	testing.expect(t, bounds(&r.st).h == 9 * 26 + 10, "canvas-fitted menu height")
	testing.expect(t, bounds(&r.st).h <= r.h - 2 * EDGE_MARGIN, "menu height bounded by the canvas")
	_ = send_key(r, .End)
	testing.expect(t, r.st.highlight == 19, "End reaches last item")
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.scroll_off + r.st.visible_n - 1 == 19, "window scrolled to last row")
	// Highlighted last row carries the single-blend selection.
	last_y := r.st.row0.y + i32(r.st.visible_n - 1) * r.st.row0.h
	want := over_color(u32(r.th.surface), u32(r.th.selection))
	testing.expect(t, px_at(r, r.st.row0.x + 2, last_y + 2) == want, "highlight row single selection blend")
	testing.expect(t, px_at(r, r.st.row0.x + 2, last_y + 2) != u32(r.th.surface), "highlight differs from surface")
	// Wheel scrolls the window; highlight clamps into view.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = input(&r.st, ui.Event(ui.Pointer_Wheel{x = 30, y = 30, dy = 120}))
	testing.expect(t, r.st.scroll_off >= 1, "wheel scrolls down")
	testing.expect(t, r.st.highlight >= r.st.scroll_off, "highlight kept in window after wheel")
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.scroll_off >= 1, "scroll persists across draws")
}

@(test)
test_menu_flip_clamp_tiny :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Flip above when below would overflow.
	cfg := Config{kind = .Dropdown, anchor = {20, 200, 120, 24}, items = menu_items[:]}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	testing.expect(t, b.y + b.h == 200 - MENU_GAP, "menu flips above anchor near bottom")
	testing.expect(t, b.y >= 0 && b.x >= 0, "flipped menu in canvas")
	// Right-edge clamp.
	cfg.anchor = {280, 20, 120, 24}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b = bounds(&r.st)
	testing.expect(t, b.x + b.w <= r.w - EDGE_MARGIN, "menu clamped inside right edge")
	testing.expect(t, b.x >= EDGE_MARGIN, "menu kept off left edge")
	// Tiny canvas: panel still fully inside.
	r2 := rig_make(t, 90, 70)
	defer rig_free(r2)
	cfg2 := Config{kind = .Dropdown, anchor = {80, 60, 30, 20}, items = many_items[:]}
	open(&r2.st, cfg2)
	testing.expect(t, draw_cfg(r2, cfg2), "tiny canvas draws")
	b2 := bounds(&r2.st)
	testing.expect(t, b2.x >= 0 && b2.y >= 0 && b2.x + b2.w <= 90 && b2.y + b2.h <= 70, "tiny canvas bounds inside")
}

@(test)
test_popover_actions :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	body := "This anchored panel explains the control with enough words to wrap onto several lines in a narrow popover panel."
	cfg := Config{
		kind = .Popover, anchor = {20, 180, 120, 24},
		title = "About this", body = body, confirm = "Got it",
	}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	testing.expect(t, b.y + b.h <= 180, "popover flips above low anchor")
	testing.expect(t, b.h > 24 * 3, "wrapped body gives panel height")
	testing.expect(t, r.st.has_btn1 == false, "popover has one action")
	testing.expect(t, r.st.btn0.x >= b.x && r.st.btn0.x + r.st.btn0.w <= b.x + b.w, "dismiss button inside panel horizontally")
	testing.expect(t, r.st.btn0.y >= b.y && r.st.btn0.y + r.st.btn0.h <= b.y + b.h, "dismiss button inside panel vertically")
	// Matched click on the dismiss button accepts.
	cx, cy := r.st.btn0.x + r.st.btn0.w / 2, r.st.btn0.y + r.st.btn0.h / 2
	_ = send_down(r, cx, cy)
	res := send_up(r, cx, cy)
	testing.expect(t, res.closed && res.accepted && res.index == -1, "popover dismiss click accepts")
	// Enter activates the (only) dismiss action, Tab stays there.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .Tab)
	res = send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted, "popover Enter accepts dismiss")
	// Escape and outside click dismiss unaccepted.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	res = send_key(r, .Escape)
	testing.expect(t, res.closed && !res.accepted && res.index == -1, "popover Escape unaccepted")
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	res = send_down(r, 2, 2)
	testing.expect(t, res.closed && !res.accepted, "popover outside click dismisses")
	// Default label when confirm empty still draws a button.
	cfg.confirm = ""
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.btn0.w > 0, "default dismiss button present")
	close(&r.st)
}

@(test)
test_popup_modal :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	fill_all(r, u32(r.th.surface))
	cfg := Config{
		kind = .Popup, anchor = {0, 0, 10, 10},
		title = "Delete everything?", body = "This cannot be undone. Really?", confirm = "Delete",
	}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	testing.expect(t, abs(2 * b.x + b.w - r.w) <= 1, "popup centred horizontally")
	testing.expect(t, abs(2 * b.y + b.h - r.h) <= 1, "popup centred vertically")
	testing.expect(t, r.st.btn0.x >= b.x && r.st.btn0.x + r.st.btn0.w <= b.x + b.w, "popup cancel inside panel")
	testing.expect(t, r.st.btn1.x >= b.x && r.st.btn1.x + r.st.btn1.w <= b.x + b.w, "popup confirm inside panel")
	testing.expect(t, r.st.btn1.y + r.st.btn1.h <= b.y + b.h, "popup buttons inside panel vertically")
	// Backdrop blended exactly once over the sentinel.
	src := u32(backdrop_color(r.th))
	single := over_color(u32(r.th.surface), src)
	double := over_color(single, src)
	testing.expect(t, px_at(r, 2, 2) == single, "backdrop corner is single blend")
	testing.expect(t, px_at(r, 2, 2) != double, "backdrop not double blended")
	testing.expect(t, px_at(r, 2, 2) != u32(r.th.surface), "backdrop dims the base")
	// Confirm click accepts.
	cx, cy := r.st.btn1.x + r.st.btn1.w / 2, r.st.btn1.y + r.st.btn1.h / 2
	_ = send_down(r, cx, cy)
	res := send_up(r, cx, cy)
	testing.expect(t, res.closed && res.accepted && res.index == -1, "popup confirm accepts")
	// Default focus is Cancel: immediate Enter cancels.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	res = send_key(r, .Enter)
	testing.expect(t, res.closed && !res.accepted, "popup default focus Cancel")
	// Tab to Confirm, Enter accepts.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .Tab)
	res = send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted, "popup Tab+Enter confirms")
	// Cancel click and Escape and backdrop click all cancel.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	cx, cy = r.st.btn0.x + r.st.btn0.w / 2, r.st.btn0.y + r.st.btn0.h / 2
	_ = send_down(r, cx, cy)
	res = send_up(r, cx, cy)
	testing.expect(t, res.closed && !res.accepted, "popup Cancel click cancels")
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	res = send_down(r, 2, 2)
	testing.expect(t, res.closed && !res.accepted, "backdrop click cancels modal")
	// Mismatched down/up across buttons does nothing.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_down(r, r.st.btn1.x + 2, r.st.btn1.y + 2)
	res = send_up(r, r.st.btn0.x + 2, r.st.btn0.y + 2)
	testing.expect(t, !res.closed && is_open(&r.st), "cross-button down/up does not activate")
	close(&r.st)
}

abs :: proc(v: i32) -> i32 {
	return v if v >= 0 else -v
}

@(test)
test_focus_loss_leave_and_cursor :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := menu_cfg(0)
	// Window focus loss dismisses unaccepted.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	res := input(&r.st, ui.Event(ui.Window_Focus{gained = false}))
	testing.expect(t, res.closed && !res.accepted, "window focus loss dismisses")
	// Cancel is the host pointer-leave/lost-grab signal (Linux:
	// move {-100,-100} then Cancel): it clears the armed press
	// and hover only — never a dismissal. The matching primary
	// release afterwards must not activate, because the arm is
	// gone; Escape still dismisses.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	ax, ay := row_center(r, 1)
	_ = send_down(r, ax, ay)
	testing.expect(t, r.st.arm == .Item, "press armed before leave")
	_ = send_move(r, -100, -100)
	res = input(&r.st, ui.Event(ui.Cancel{}))
	testing.expect(t, !res.closed && is_open(&r.st), "Cancel does not dismiss")
	testing.expect(t, r.st.arm == .None, "Cancel clears armed press")
	testing.expect(t, r.st.hover_item == -1 && !r.st.ptr_valid, "Cancel clears hover/tracked pointer")
	testing.expect(t, cursor_kind(&r.st) == .Default, "cursor default after leave")
	res = send_up(r, ax, ay)
	testing.expect(t, !res.closed && is_open(&r.st), "release after leave does not activate (arming cleared)")
	res = send_key(r, .Escape)
	testing.expect(t, res.closed && !res.accepted, "Escape still dismisses after leave")
	// Pointer leave does not dismiss; cursor tracks rows.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_move(r, 2, 2)
	testing.expect(t, is_open(&r.st), "pointer leave keeps menu open")
	testing.expect(t, cursor_kind(&r.st) == .Default, "cursor default outside rows")
	x1, y1 := row_center(r, 1)
	_ = send_move(r, x1, y1)
	testing.expect(t, cursor_kind(&r.st) == .Pointer, "cursor hand over item row")
	testing.expect(t, r.st.highlight == 1, "hover moves highlight")
	close(&r.st)
	testing.expect(t, cursor_kind(&r.st) == .Default, "closed cursor default")
}

@(test)
test_draw_geometry_lifecycle :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	fill_all(r, 0xDEADBEEF)
	cfg := menu_cfg(0)
	testing.expect(t, !draw_cfg(r, cfg), "closed draw returns false")
	testing.expect(t, px_at(r, 10, 10) == 0xDEADBEEF, "closed draw paints nothing")
	open(&r.st, cfg)
	testing.expect(t, bounds(&r.st) == canvas.Rect{}, "bounds empty before first draw")
	_ = send_move(r, 30, 60)
	testing.expect(t, cursor_kind(&r.st) == .Default, "no cursor before geometry")
	testing.expect(t, draw_cfg(r, cfg), "open draw paints")
	testing.expect(t, bounds(&r.st).w > 0 && bounds(&r.st).h > 0, "bounds set by draw")
	close(&r.st)
	testing.expect(t, bounds(&r.st) == canvas.Rect{}, "bounds cleared when closed")
	testing.expect(t, !draw_cfg(r, cfg), "draw after close paints nothing")
}

@(test)
test_select_and_dropdown_empty :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{kind = .Dropdown, anchor = {20, 20, 120, 24}}
	open(&r.st, cfg)
	testing.expect(t, draw_cfg(r, cfg), "empty menu draws a panel")
	testing.expect(t, bounds(&r.st).h == 26 + 10, "empty menu one row high")
	res := send_key(r, .Enter)
	testing.expect(t, !res.closed && is_open(&r.st), "Enter on empty menu does nothing")
	_ = send_key(r, .Down)
	res = send_key(r, .Escape)
	testing.expect(t, res.closed && !res.accepted, "Escape closes empty menu")
}

// Space above the menu must never hit the first row: the row
// computation rejects y < row0.y before subtracting (truncating
// division toward zero once mapped -1px above to row 0, arming
// the first item on press and activating it on release).
@(test)
test_above_menu_no_hit :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := menu_cfg(1)
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	midx := r.st.row0.x + r.st.row0.w / 2
	// Hover just above the panel: no item, highlight unchanged,
	// default cursor.
	_ = send_move(r, midx, b.y - 1)
	testing.expect(t, r.st.hover_item == -1, "above-menu hover hits no item")
	testing.expect(t, r.st.highlight == 1, "above-menu hover keeps highlight")
	testing.expect(t, cursor_kind(&r.st) == .Default, "above-menu cursor default")
	// Hover on the border row above row0 (bounds.y): also no item.
	_ = send_move(r, midx, b.y)
	testing.expect(t, r.st.hover_item == -1, "border-row hover hits no item")
	// Press above the menu is an outside click: dismisses,
	// never arms the first item.
	res := send_down(r, midx, b.y - 1)
	testing.expect(t, res.closed && !res.accepted && res.index == -1, "press above menu dismisses as outside")
	// Press first item, release above the menu: no activation.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	x0, y0 := row_center(r, 0)
	_ = send_down(r, x0, y0)
	res = send_up(r, midx, b.y - 1)
	testing.expect(t, !res.closed && is_open(&r.st), "release above menu does not activate first item")
	res = send_key(r, .Escape)
	testing.expect(t, res.closed && !res.accepted, "escape closes after above-menu release")
}

@(test)
test_menu_wheel_reaches_last_item :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{kind = .Dropdown, anchor = {20, 20, 120, 24}, items = many_items[:]}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.visible_n < len(many_items), "20 items do not all fit the 240px canvas")
	testing.expect(t, r.st.sb_lane.w == 10, "scrollbar lane shows for an overflowing menu")
	testing.expect(t, count_color_in(r, r.st.sb_thumb, over(r.th.menu_bg, r.th.thumb)) > 0, "scrollbar thumb painted")
	// Wheel to the bottom: the window reaches the last row.
	for _ in 0..<12 {
		_ = input(&r.st, ui.Event(ui.Pointer_Wheel{x = 30, y = 30, dy = 120}))
	}
	testing.expect(t, r.st.scroll_off + r.st.visible_n == len(many_items), "wheel scrolls the window to the last row")
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.scroll_off + r.st.visible_n == len(many_items), "scrolled window persists across draws")
	// From the wheel position, Down walks the highlight to the
	// last item (kept visible) and Enter activates it.
	for _ in 0..<len(many_items) {
		if r.st.highlight == len(many_items) - 1 {
			break
		}
		_ = send_key(r, .Down)
	}
	testing.expect(t, r.st.highlight == len(many_items) - 1, "Down reaches the last item after wheel scroll")
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.scroll_off + r.st.visible_n - 1 == len(many_items) - 1, "last row visible after Down walk")
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.accepted && res.index == len(many_items) - 1, "Enter activates the last item")
}

@(test)
test_menu_scrollbar_page_and_drag :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{kind = .Dropdown, anchor = {20, 20, 120, 24}, items = many_items[:]}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	lane := r.st.sb_lane
	testing.expect(t, lane.w == 10 && lane.h > 0, "lane geometry stored")
	// Page-down click below the thumb scrolls one window.
	lx := lane.x + lane.w / 2
	_ = send_down(r, lx, lane.y + lane.h - 1)
	_ = send_up(r, lx, lane.y + lane.h - 1)
	testing.expect(t, r.st.scroll_off == r.st.visible_n, "lane click pages down one window")
	testing.expect(t, r.st.highlight >= r.st.scroll_off, "highlight kept in window after paging")
	// Thumb drag to the bottom scrolls to the last window.
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	lane = r.st.sb_lane
	thumb := r.st.sb_thumb
	grab_y := thumb.y + thumb.h / 2
	_ = send_down(r, lx, grab_y)
	testing.expect(t, r.st.sb_drag, "thumb press starts a drag")
	_ = send_move(r, lx, lane.y + lane.h - 1)
	_ = send_up(r, lx, lane.y + lane.h - 1)
	testing.expect(t, !r.st.sb_drag, "release ends the drag")
	testing.expect(t, r.st.scroll_off + r.st.visible_n == len(many_items), "drag to bottom reaches the last window")
	_ = draw_cfg(r, cfg)
	testing.expect(t, r.st.sb_thumb.y + r.st.sb_thumb.h == r.st.sb_lane.y + r.st.sb_lane.h, "thumb sits at the lane bottom")
	// Page-up click above the thumb scrolls back one window.
	lane = r.st.sb_lane
	_ = send_down(r, lx, lane.y)
	_ = send_up(r, lx, lane.y)
	testing.expect(t, r.st.scroll_off < len(many_items) - r.st.visible_n, "lane click above thumb pages up")
}

@(test)
test_draw_line_ellipsized_trims :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	fill_all(r, 0)
	c := rig_canvas(r)
	style := ui.Text_Style{size_px = 13}
	draw_line_ellipsized(&c, iface_of(r), "abcdefghij", 4, 12, style, r.th.text, 30)
	ink := 0
	for yy in 0..<20 {
		for xx in 4..<34 {
			if px_at(r, i32(xx), i32(yy)) == u32(r.th.text) {
				ink += 1
			}
		}
	}
	// Fake text: 6px/char, ellipsis is 3 UTF-8 bytes (18px),
	// so 2 chars + ellipsis fill exactly the 30px budget.
	testing.expect(t, ink == 30 * 8, "ellipsized text fills but never exceeds max_w")
	if px_at(r, 34, 8) == u32(r.th.text) {
		testing.expect(t, false, "no ink past max_w")
	}
}

@(test)
test_menu_long_label_ellipsizes_before_shortcut :: proc(t: ^testing.T) {
	r := rig_make(t, 220, 160)
	defer rig_free(r)
	items := [2]Menu_Item{
		{label = "A very long menu label that cannot possibly fit beside its shortcut hint", shortcut = "Ctrl+S"},
		{label = "Short", shortcut = "Ctrl+O"},
	}
	cfg := Config{kind = .Dropdown, anchor = {10, 10, 100, 24}, menu_items = items[:]}
	open(&r.st, cfg)
	testing.expect(t, draw_cfg(r, cfg), "narrow menu draws")
	b := bounds(&r.st)
	testing.expect(t, b.x >= 0 && b.x + b.w <= r.w && b.y >= 0 && b.y + b.h <= r.h, "narrow menu stays on canvas")
	// The shortcut hint is painted at the right edge in muted
	// ink, and no label ink leaks into the hint rect.
	hint_w := i32(len("Ctrl+S")) * r.fake.char_w
	hfx := r.st.row0.x + r.st.row0.w - 8 - hint_w
	hint_rect := canvas.Rect{hfx, r.st.row0.y, hint_w, r.st.row0.h}
	testing.expect(t, count_color_in(r, hint_rect, u32(r.th.muted)) > 0, "shortcut hint painted at right edge")
	testing.expect(t, count_color_in(r, hint_rect, u32(r.th.text)) == 0, "long label ellipsizes before the shortcut column")
}
