// Deterministic headless tests for the inspector: fake text (same
// scheme as onaz:ui tests), scripted pointer/key/text events, exact
// specimen and pending-commit assertions. No fonts, no window.
package inspector

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// Fake_Text: width = bytes * char_w, draw paints a solid block.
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
	canvas.fill_rect(c, {x, baseline - h, w, h}, color)
	return w, nil
}

fake_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (i32, i32, i32) {
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

W :: 760
H :: 480

Rig :: struct {
	s:       ^State,
	fake:    Fake_Text,
	pixels:  []u32,
	pixels2: []u32,
	w:       i32,
	h:       i32,
}

rig_make :: proc(t: ^testing.T, component: string) -> ^Rig {
	return rig_make_size(t, component, W, H)
}

rig_make_size :: proc(t: ^testing.T, component: string, w: i32, h: i32) -> ^Rig {
	r := new(Rig)
	r.s = new(State)
	r.w, r.h = w, h
	r.pixels = make([]u32, int(w) * int(h))
	r.pixels2 = make([]u32, int(w) * int(h))
	r.fake.char_w = 6
	iface := ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	testing.expect(t, init(r.s, iface, component), "init")
	return r
}

rig_free :: proc(r: ^Rig) {
	destroy(r.s)
	free(r.s)
	delete(r.pixels)
	delete(r.pixels2)
	free(r)
}

rig_canvas :: proc(r: ^Rig) -> canvas.Canvas {
	return canvas.canvas_make(r.pixels, r.w, r.h, r.w)
}

rig_canvas2 :: proc(r: ^Rig) -> canvas.Canvas {
	return canvas.canvas_make(r.pixels2, r.w, r.h, r.w)
}

pixel_at :: proc(r: ^Rig, x: i32, y: i32) -> u32 {
	return r.pixels[int(y) * int(r.w) + int(x)]
}

// pump runs draws (present+ack each) until again settles, bounded so
// a spin bug fails instead of hanging. Returns the last again.
pump :: proc(t: ^testing.T, r: ^Rig) -> bool {
	again := false
	for _ in 0..<8 {
		a, ok := draw(r.s, rig_canvas(r))
		testing.expect(t, ok, "draw ok")
		ack(r.s, true)
		free_all(context.temp_allocator)
		again = a
		if !a {
			return false
		}
	}
	testing.expect(t, false, "pump settled within 8 frames (no idle spin)")
	return again
}

send :: proc(t: ^testing.T, r: ^Rig, ev: ui.Event) {
	testing.expect(t, input(r.s, ev), "input accepted")
	free_all(context.temp_allocator)
}

find_node :: proc(s: ^State, id: string) -> int {
	for i in 0..<len(s.ctx.nodes) {
		n := &s.ctx.nodes[i]
		if n.used && !n.staged_new && n.c_id == id {
			return i
		}
	}
	return -1
}

center_of :: proc(s: ^State, id: string) -> (i32, i32) {
	idx := find_node(s, id)
	if idx < 0 {
		return -1, -1
	}
	rc := s.ctx.nodes[idx].c_rect
	return rc.x + rc.w / 2, rc.y + rc.h / 2
}

click_id :: proc(t: ^testing.T, r: ^Rig, id: string) {
	x, y := center_of(r.s, id)
	testing.expect(t, x >= 0, "node exists to click")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 7}))
	send(t, r, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 7}))
	pump(t, r)
}

// ensure_nav_in_view wheels the nav scroll viewport until
// the entry rect sits fully inside it (bounded: a broken
// wheel/clamp fails instead of spinning).
ensure_nav_in_view :: proc(t: ^testing.T, r: ^Rig, id: string) {
	for _ in 0..<6 {
		vp, vok := rect_of(r.s, "nav-scroll")
		rc, rok := rect_of(r.s, id)
		testing.expect(t, vok && rok, "nav viewport and entry exist")
		if !vok || !rok {
			return
		}
		if rc.y >= vp.y && rc.y + rc.h <= vp.y + vp.h {
			return
		}
		send(t, r, ui.Event(ui.Pointer_Wheel{x = vp.x + vp.w / 2, y = vp.y + vp.h / 2, dy = rc.y - vp.y}))
		pump(t, r)
	}
	testing.expect(t, false, "nav entry scrolled into view")
}

type_id :: proc(t: ^testing.T, r: ^Rig, id: string, text: string) {
	click_id(t, r, id)
	send(t, r, ui.Event(ui.Text_Input{bytes = transmute([]u8)text}))
	pump(t, r)
}

key :: proc(t: ^testing.T, r: ^Rig, code: ui.Key_Code) {
	send(t, r, ui.Event(ui.Key{code = code, down = true}))
	pump(t, r)
}

event_has :: proc(s: ^State, needle: string) -> bool {
	return strings.contains(event_text(s), needle)
}

@(test)
test_valid_component :: proc(t: ^testing.T) {
	for n in component_names {
		testing.expect(t, valid_component(n), "listed name valid")
	}
	for bad in ([]string{"", "Button", "buttons", "text_field", "row ", "TEXT-FIELD", "btn"}) {
		testing.expect(t, !valid_component(bad), "non-listed name invalid")
	}
}

@(test)
test_uninitialized_and_bad_init :: proc(t: ^testing.T) {
	s: State
	testing.expect(t, !input(&s, ui.Event(ui.Pointer_Move{x = 1, y = 1})), "zero State rejects input")
	tiny := make([]u32, 4 * 4)
	defer delete(tiny)
	_, ok := draw(&s, canvas.canvas_make(tiny, 4, 4, 4))
	testing.expect(t, !ok, "zero State rejects draw")
	ack(&s, true) // must be a safe no-op

	r := new(Rig)
	defer free(r)
	r.s = new(State)
	defer free(r.s)
	r.fake.char_w = 6
	iface := ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	testing.expect(t, !init(r.s, iface, "nope"), "bad component rejected")
	testing.expect(t, !r.s.initialized, "failed init leaves State uninitialised")
	testing.expect(t, !init(r.s, ui.Text_Iface{}, "button"), "missing text procs rejected")
	testing.expect(t, !init(nil, iface, "button"), "nil State rejected")
}

specimen_ids := [COMPONENT_COUNT]string{
	"spec-btn", "spec-checkbox", "spec-text", "spec-progress",
	"spec-label", "spec-scroll", "spec-row", "spec-column", "spec-dropdown-trigger",
	"spec-select-trigger", "spec-popover-trigger", "spec-popup-trigger",
	"spec-toggle", "spec-radio-balanced", "spec-slider", "spec-sep-h",
	"spec-context-trigger", "spec-tooltip-trigger", "spec-btn-group",
	"spec-container", "spec-card", "spec-groupbox", "spec-grid", "spec-tabs",
	"spec-split", "spec-icon-btn", "spec-image", "spec-center-card", "spec-stack",
	"spec-toast-info", "spec-list", "spec-table", "spec-dialog-open",
	"spec-spinner", "spec-file-picker", "spec-text-area", "spec-color-anchor",
	"spec-wrap-ta", "spec-menubar", "spec-canvas",
}

@(test)
test_every_component_and_nav :: proc(t: ^testing.T) {
	for ci in 0..<COMPONENT_COUNT {
		r := rig_make(t, component_names[ci])
		pump(t, r)
		idx := find_node(r.s, specimen_ids[ci])
		testing.expect(t, idx >= 0, "specimen mounted for initial component")
		// Idle draw after settling: no spin, still paints nothing new.
		again, ok := draw(r.s, rig_canvas(r))
		testing.expect(t, ok && !again, "idle draw does not spin")
		ack(r.s, true)
		free_all(context.temp_allocator)
		rig_free(r)
	}
	// Switch through every nav entry from button.
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	for ci in 0..<COMPONENT_COUNT {
		ensure_nav_in_view(t, r, nav_ids[ci])
		click_id(t, r, nav_ids[ci])
		testing.expect(t, r.s.comp == Component(ci), "nav selects component")
		testing.expect(t, find_node(r.s, specimen_ids[ci]) >= 0, "specimen shown after switch")
		testing.expect(t, event_has(r.s, "Component: "), "switch reports in Event")
	}
}

@(test)
test_button_kinds_label_disabled :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-btn")
	testing.expect(t, event_has(r.s, "Button activated: Save changes"), "activation event")
	click_id(t, r, "prop-kind-ghost")
	idx := find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_ghost, "ghost kind committed")
	testing.expect(t, event_has(r.s, "Button kind: Ghost"), "kind event")
	click_id(t, r, "prop-kind-danger")
	idx = find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_danger, "danger kind committed")
	testing.expect(t, idx >= 0 && !r.s.ctx.nodes[idx].c_ghost && !r.s.ctx.nodes[idx].c_primary, "danger clears ghost/primary")
	testing.expect(t, r.s.btn_kind == .Danger, "danger kind state")
	testing.expect(t, event_has(r.s, "Button kind: Danger"), "danger kind event")
	type_id(t, r, "prop-btn-label", "!")
	lbl := buf_string(r.s.btn_label[:], r.s.btn_label_len)
	testing.expect(t, strings.contains(lbl, "!"), "label edit landed")
	testing.expect(t, event_has(r.s, "Button label changed"), "label event")
	click_id(t, r, "prop-disabled")
	idx = find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_disabled, "disabled committed")
	before := event_text(r.s)
	click_id(t, r, "spec-btn")
	testing.expect(t, event_text(r.s) == before, "disabled button does not activate")
	// Switching the kind away from Danger clears the committed
	// flag (no stale danger paint on a default button).
	click_id(t, r, "prop-kind-default")
	idx = find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && !r.s.ctx.nodes[idx].c_danger, "default clears danger")
	testing.expect(t, event_has(r.s, "Button kind: Default"), "default kind event")
}

@(test)
test_button_keyboard :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	// Clicking focuses the button; Space then activates it.
	x, y := center_of(r.s, "spec-btn")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 3}))
	send(t, r, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 3}))
	pump(t, r)
	ack_count := event_text(r.s)
	_ = ack_count
	key(t, r, .Space)
	testing.expect(t, event_has(r.s, "Button activated"), "Space activation event")
}

@(test)
test_checkbox_toggle_and_disabled :: proc(t: ^testing.T) {
	r := rig_make(t, "checkbox")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, r.s.chk_checked, "starts checked")
	click_id(t, r, "spec-checkbox")
	testing.expect(t, !r.s.chk_checked, "toggle landed after commit")
	testing.expect(t, event_has(r.s, "Checkbox changed: Off"), "toggle event")
	click_id(t, r, "prop-disabled")
	click_id(t, r, "spec-checkbox")
	testing.expect(t, !r.s.chk_checked, "disabled checkbox does not toggle")
}

@(test)
test_text_field_edit_and_disabled :: proc(t: ^testing.T) {
	r := rig_make(t, "text-field")
	defer rig_free(r)
	pump(t, r)
	type_id(t, r, "spec-text", "X")
	v := buf_string(r.s.text_value[:], r.s.text_value_len)
	testing.expect(t, strings.contains(v, "X"), "typed text landed")
	testing.expect(t, event_has(r.s, "Text changed"), "edit event")
	n := len(v)
	key(t, r, .Backspace)
	v2 := buf_string(r.s.text_value[:], r.s.text_value_len)
	testing.expect(t, len(v2) == n - 1, "backspace deletes")
	click_id(t, r, "prop-disabled")
	before := buf_string(r.s.text_value[:], r.s.text_value_len)
	before_buf := make([]u8, len(before))
	defer delete(before_buf)
	copy(before_buf, transmute([]u8)before)
	// Focus is gone with the disabled field; typing must not land.
	send(t, r, ui.Event(ui.Text_Input{bytes = transmute([]u8)string("Y")}))
	pump(t, r)
	after := buf_string(r.s.text_value[:], r.s.text_value_len)
	testing.expect(t, after == string(before_buf), "disabled field rejects edits")
}

@(test)
test_progress_steps :: proc(t: ^testing.T) {
	r := rig_make(t, "progress")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, r.s.progress_pct == 62, "default percent")
	click_id(t, r, "prop-prog-inc")
	testing.expect(t, r.s.progress_pct == 72, "+10 landed")
	testing.expect(t, event_has(r.s, "Progress: 72%"), "progress event")
	idx := find_node(r.s, "spec-progress")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_frac > 0.71 && r.s.ctx.nodes[idx].c_frac < 0.73, "bar fraction follows")
	click_id(t, r, "prop-prog-zero")
	testing.expect(t, r.s.progress_pct == 0, "0% landed")
	click_id(t, r, "prop-prog-dec")
	testing.expect(t, r.s.progress_pct == 0, "percent clamps at 0")
}

@(test)
test_label_props :: proc(t: ^testing.T) {
	r := rig_make(t, "label")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "prop-label-muted")
	idx := find_node(r.s, "spec-label")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_muted, "muted committed")
	testing.expect(t, event_has(r.s, "Label muted: On"), "muted event")
	type_id(t, r, "prop-label-text", "!")
	lbl := buf_string(r.s.label_text[:], r.s.label_text_len)
	testing.expect(t, strings.contains(lbl, "!"), "label text edit landed")
}

@(test)
test_scroll_drag_over_stretched_content :: proc(t: ^testing.T) {
	r := rig_make(t, "scroll")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-scroll")
	testing.expect(t, idx >= 0)
	if idx < 0 {
		return
	}
	area := &r.s.ctx.nodes[idx]
	v := area.c_rect
	x := v.x + v.w - r.s.th.scrollbar_w / 2
	y := v.y + 10
	// The lane below the thumb shows the bare background.
	bare := pixel_at(r, x, v.y + v.h - 3)
	under := [1]u32{bare}
	probe := canvas.Canvas{pixels = under[:], width = 1, height = 1, stride = 1, clip = {0, 0, 1, 1}}
	canvas.fill_rect(&probe, {0, 0, 1, 1}, r.s.th.thumb)
	testing.expect(t, pixel_at(r, x, y) == under[0], "press on the painted thumb")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 7}))
	pump(t, r)
	send(t, r, ui.Event(ui.Pointer_Move{x = x - 30, y = y + 30, buttons = 1}))
	pump(t, r)
	testing.expect(t, area.scroll_y > 0, "thumb retains capture off the track")
	testing.expect(t, pixel_at(r, x, y) == bare, "thumb moved with the pointer")
	send(t, r, ui.Event(ui.Pointer_Up{x = x - 30, y = y + 30, button = 1, serial = 8}))
	pump(t, r)
	offset := area.scroll_y
	send(t, r, ui.Event(ui.Pointer_Move{x = x, y = y}))
	pump(t, r)
	testing.expect(t, area.scroll_y == offset, "release ends the drag")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 9}))
	send(t, r, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 10}))
	pump(t, r)
	testing.expect(t, area.scroll_y == 0, "clicking above the thumb pages back to the top")
}

@(test)
test_scroll_wheel_and_rows :: proc(t: ^testing.T) {
	r := rig_make(t, "scroll")
	defer rig_free(r)
	pump(t, r)
	x, y := center_of(r.s, "spec-scroll")
	send(t, r, ui.Event(ui.Pointer_Wheel{x = x, y = y, dy = 120}))
	pump(t, r)
	idx := find_node(r.s, "spec-scroll")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].scroll_y > 0, "wheel scrolled content")
	before := r.s.scroll_rows
	click_id(t, r, "prop-scroll-inc")
	testing.expect(t, r.s.scroll_rows == before + 1, "add row landed")
	testing.expect(t, event_has(r.s, "Scroll rows: "), "row count event")
}

@(test)
test_row_and_column_layout_props :: proc(t: ^testing.T) {
	r := rig_make(t, "row")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-row-open")
	testing.expect(t, event_has(r.s, "Row button: Open"), "row specimen event")
	g := r.s.row_gap
	click_id(t, r, "prop-row-gap-inc")
	testing.expect(t, r.s.row_gap == g + 4, "row gap stepped")
	testing.expect(t, event_has(r.s, "Row gap: "), "row gap event")
	click_id(t, r, "nav-7") // column
	pump(t, r)
	click_id(t, r, "spec-col-check")
	testing.expect(t, !r.s.col_checked, "column checkbox toggled")
	g2 := r.s.col_gap
	click_id(t, r, "prop-col-gap-inc")
	testing.expect(t, r.s.col_gap == g2 + 4, "column gap stepped")
}

@(test)
test_theme_toggle_and_reset :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	light: theme.Theme
	theme.init(&light)
	click_id(t, r, "dark-toggle")
	testing.expect(t, r.s.dark, "dark on")
	testing.expect(t, r.s.th.bg == dark_bg(), "dark palette from theme")
	testing.expect(t, event_has(r.s, "Theme: Dark"), "theme event")
	testing.expect(t, !r.s.pending_theme_damage, "ack applied deferred damage")
	click_id(t, r, "dark-toggle")
	testing.expect(t, !r.s.dark && r.s.th.bg == light.bg, "light restored from theme")
	// Reset restores specimen defaults but keeps the component.
	click_id(t, r, "prop-kind-ghost")
	type_id(t, r, "prop-btn-label", "!")
	click_id(t, r, "reset")
	testing.expect(t, r.s.btn_kind == .Primary, "reset kind")
	lbl := buf_string(r.s.btn_label[:], r.s.btn_label_len)
	testing.expect(t, lbl == "Save changes", "reset label")
	testing.expect(t, event_has(r.s, "Reset to defaults"), "reset event")
}

dark_bg :: proc() -> canvas.Color {
	d: theme.Theme
	theme.init_dark(&d)
	return d.bg
}

@(test)
test_ack_gate_and_unhandled_input :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	// Unhandled move still succeeds (returns true).
	testing.expect(t, input(r.s, ui.Event(ui.Pointer_Move{x = 3, y = 3})), "unhandled input succeeds")
	free_all(context.temp_allocator)
	// Draw without ack: further input/draw are refused until ack.
	_, ok := draw(r.s, rig_canvas(r))
	testing.expect(t, ok, "draw ok")
	// First draw after pump may paint nothing (needs_ack false) or
	// damage retained from hover; only assert the gate if armed.
	if ui.context_needs_ack(&r.s.ctx) {
		testing.expect(t, !input(r.s, ui.Event(ui.Key{code = .Tab, down = true})), "input gated before ack")
		a2, ok2 := draw(r.s, rig_canvas(r))
		testing.expect(t, !ok2 && !a2, "second draw gated before ack")
	}
	ack(r.s, true)
	free_all(context.temp_allocator)
	testing.expect(t, input(r.s, ui.Event(ui.Pointer_Move{x = 4, y = 4})), "input works after ack")
	free_all(context.temp_allocator)
	pump(t, r)
}

@(test)
test_ack_false_retains_damage :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	x, y := center_of(r.s, "spec-btn")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 9}))
	_, ok := draw(r.s, rig_canvas(r))
	testing.expect(t, ok, "press frame draws")
	ack(r.s, false) // buffer discarded: damage must be retained
	_, ok2 := draw(r.s, rig_canvas(r))
	testing.expect(t, ok2, "redraw after ack(false)")
	ack(r.s, true)
	free_all(context.temp_allocator)
	send(t, r, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 9}))
	pump(t, r)
}

@(test)
test_buffer_switch_forces_full_repaint :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	sentinel: u32 = 0xDEAD_BEEF
	for &p in r.pixels2 {
		p = sentinel
	}
	_, ok := draw(r.s, rig_canvas2(r))
	testing.expect(t, ok, "draw on switched buffer")
	ack(r.s, true)
	left := 0
	for p in r.pixels2 {
		if p == sentinel {
			left += 1
		}
	}
	testing.expect(t, left == 0, "fresh buffer fully repainted, no stale sentinel")
	// Switching back also forces full damage.
	for &p in r.pixels {
		p = sentinel
	}
	_, ok2 := draw(r.s, rig_canvas(r))
	testing.expect(t, ok2, "draw back on first buffer")
	ack(r.s, true)
	left2 := 0
	for p in r.pixels {
		if p == sentinel {
			left2 += 1
		}
	}
	testing.expect(t, left2 == 0, "switch back fully repainted")
	free_all(context.temp_allocator)
}
@(test)
test_close_button_and_should_close :: proc(t: ^testing.T) {
	zero: State
	testing.expect(t, !should_close(&zero), "zero State does not request close")
	testing.expect(t, !should_close(nil), "nil State does not request close")
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, !should_close(r.s), "no close before click")
	click_id(t, r, "reset")
	testing.expect(t, !should_close(r.s), "reset does not close")
	click_id(t, r, "window-close")
	testing.expect(t, should_close(r.s), "committed close click latches should_close")
	testing.expect(t, event_has(r.s, "Close requested"), "close event")
}

@(test)
test_header_nav_status_layout :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	root, rok := rect_of(r.s, "root")
	testing.expect(t, rok && root.w == W && root.h == H, "root fills the whole surface")
	top, tok := rect_of(r.s, "top")
	testing.expect(t, tok && top.h >= 34 && top.h <= 48, "header about 42px tall")
	title, _ := rect_of(r.s, "title")
	testing.expect(t, title.x < 180, "title inside left drag reserve")
	testing.expect(t, find_node(r.s, "theme-state") < 0, "no redundant theme label")
	for id in ([]string{"dark-toggle", "reset", "window-close"}) {
	rc, ok := rect_of(r.s, id)
		testing.expect(t, ok && rc.x >= 180, "header controls clear of the 180px drag reserve")
	}
	close_rc, _ := rect_of(r.s, "window-close")
	reset_rc, _ := rect_of(r.s, "reset")
	testing.expect(t, close_rc.x + close_rc.w > reset_rc.x + reset_rc.w, "close is far right")
	testing.expect(t, close_rc.x + close_rc.w <= W, "close inside surface")
	nav, nok := rect_of(r.s, "nav")
	testing.expect(t, nok && nav.w >= 132 && nav.w <= 160, "single-column scroll nav width")
	col_x: i32 = -1
	col_w: i32 = -1
	for i in 0..<COMPONENT_COUNT {
		idx := find_node(r.s, nav_ids[i])
		testing.expect(t, idx >= 0, "nav entry exists")
		n := &r.s.ctx.nodes[idx]
		if col_x < 0 {
			col_x, col_w = n.c_rect.x, n.c_rect.w
		} else {
			testing.expect(t, n.c_rect.x == col_x && n.c_rect.w == col_w, "nav entries share one column")
		}
		testing.expect(t, n.c_rect.x + n.c_rect.w <= nav.x + nav.w - r.s.th.scrollbar_w, "nav buttons clear the scrollbar lane")
		if i == 0 {
			testing.expect(t, n.c_primary, "selected nav entry is primary")
		} else {
			testing.expect(t, n.c_ghost, "unselected nav entries are ghost")
		}
	}
	sidx := find_node(r.s, "nav-scroll")
	testing.expect(t, sidx >= 0 && r.s.ctx.nodes[sidx].content_h > r.s.ctx.nodes[sidx].c_rect.h, "nav scrolls when the list overflows")
	st, sok := rect_of(r.s, "status")
	testing.expect(t, sok && st.y + st.h == H && st.x == 0 && st.w == W, "status strip fixed at bottom")
	testing.expect(t, find_node(r.s, "eventbox") < 0, "event line lives in the status strip")
}

@(test)
test_theme_separators :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	border := u32(r.s.th.border)
	top, _ := rect_of(r.s, "top")
	nav, _ := rect_of(r.s, "nav")
	st, _ := rect_of(r.s, "status")
	testing.expect(t, pixel_at(r, W / 2, top.y + top.h - 1) == border, "toolbar hairline")
	testing.expect(t, pixel_at(r, nav.x + nav.w - 1, 200) == border, "nav hairline")
	testing.expect(t, pixel_at(r, W / 2, st.y) == border, "status hairline")
	// A partial repaint (activation) must not erase the lines:
	// every committed draw redraws them.
	click_id(t, r, "spec-btn")
	testing.expect(t, pixel_at(r, W / 2, top.y + top.h - 1) == border, "hairline survives partial repaint")
	testing.expect(t, pixel_at(r, nav.x + nav.w - 1, 200) == border, "nav hairline survives partial repaint")
	testing.expect(t, pixel_at(r, W / 2, st.y) == border, "status hairline survives partial repaint")
}

@(test)
test_utf8_safe_truncation :: proc(t: ^testing.T) {
	dst: [8]u8
	n := set_buf(dst[:], "aéééé")
	testing.expect(t, n == 7, "set_buf stops before splitting a rune")
	testing.expect(t, utf8_prefix_len("héllo", 2) == 1, "prefix never splits lead byte")
	testing.expect(t, utf8_prefix_len("héllo", 3) == 3, "whole rune fits exactly")
	r := rig_make(t, "button")
	defer rig_free(r)
	fb_clear(r.s)
	for _ in 0..<159 {
		fb_add(r.s, "a")
	}
	fb_add(r.s, "éx")
	testing.expect(t, r.s.pend_fb_len == 159, "fb_add drops a rune that does not fit whole")
	fb_clear(r.s)
	for _ in 0..<158 {
		fb_add(r.s, "a")
	}
	fb_add(r.s, "é")
	testing.expect(t, r.s.pend_fb_len == 160, "fb_add keeps a rune that fits exactly")
}

@(test)
test_small_window_640x420 :: proc(t: ^testing.T) {
	for ci in 0..<COMPONENT_COUNT {
		r := rig_make_size(t, component_names[ci], 640, 420)
		pump(t, r)
		top, tok := rect_of(r.s, "top")
		testing.expect(t, tok && top.h >= 30 && top.h <= 50, "header fits at 640x420")
		nav, nok := rect_of(r.s, "nav")
		testing.expect(t, nok && nav.w >= 132 && nav.w <= 160, "single-column scroll nav width stable at 640 wide")
		st, sok := rect_of(r.s, "status")
		testing.expect(t, sok && st.y + st.h == 420, "status strip at bottom at 420 high")
		props, pok := rect_of(r.s, "props")
		testing.expect(t, pok && props.y + props.h <= 420, "properties never offscreen")
		spec, spok := rect_of(r.s, specimen_ids[ci])
		testing.expect(t, spok && spec.x + spec.w <= 640 && spec.y + spec.h <= 420, "specimen inside surface")
		if component_names[ci] == "scroll" {
			testing.expect(t, spec.y + spec.h <= props.y, "scroll viewport does not push properties offscreen")
		}
		if component_names[ci] == "text-field" {
			testing.expect(t, spec.h < 60, "text field not stretched vertically")
		}
		rig_free(r)
	}
}
