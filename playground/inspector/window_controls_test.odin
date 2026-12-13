// Tests for custom/native window chrome: mode configuration,
// caption-button presence and accessible names, one-shot actions,
// drag region geometry, hover-red close, resize grip visibility,
// and coherence across mode switches at 640x420 and 760x480.
package inspector

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"

grip_pixels :: proc(r: ^Rig) -> int {
	col := u32(r.s.th.muted)
	n := 0
	for y := r.h - 24; y < r.h; y += 1 {
		for x := r.w - 24; x < r.w; x += 1 {
			if pixel_at(r, x, y) == col {
				n += 1
			}
		}
	}
	return n
}

rect_pixels :: proc(r: ^Rig, rc: canvas.Rect, col: canvas.Color) -> int {
	want := u32(col)
	n := 0
	for y := rc.y; y < rc.y + rc.h; y += 1 {
		for x := rc.x; x < rc.x + rc.w; x += 1 {
			if x >= 0 && y >= 0 && x < r.w && y < r.h && pixel_at(r, x, y) == want {
				n += 1
			}
		}
	}
	return n
}

node_name :: proc(s: ^State, id: string) -> string {
	idx := find_node(s, id)
	if idx < 0 {
		return ""
	}
	return s.ctx.nodes[idx].c_name
}

@(test)
test_window_defaults_custom_resizable :: proc(t: ^testing.T) {
	zero: State
	testing.expect(t, take_window_action(&zero) == .None, "zero State has no action")
	testing.expect(t, drag_region(&zero) == canvas.Rect{}, "zero State has no drag region")
	testing.expect(t, drag_region(nil) == canvas.Rect{}, "nil State has no drag region")
	configure_window(nil, true, true, false)

	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "title") >= 0, "custom shows title")
	testing.expect(t, find_node(r.s, "window-minimize") >= 0, "minimize present by default")
	testing.expect(t, find_node(r.s, "window-maximize") >= 0, "maximize present by default")
	testing.expect(t, find_node(r.s, "window-close") >= 0, "close present by default")
	testing.expect(t, node_name(r.s, "window-minimize") == "Minimize", "minimize accessible name")
	testing.expect(t, node_name(r.s, "window-maximize") == "Maximize", "maximize accessible name")
	testing.expect(t, node_name(r.s, "window-close") == "Close", "close accessible name")
	testing.expect(t, grip_pixels(r) > 0, "resize grip visible by default")
	testing.expect(t, take_window_action(r.s) == .None, "no pending action")

	top, tok := rect_of(r.s, "top")
	dark, dok := rect_of(r.s, "dark-toggle")
	testing.expect(t, tok && dok, "header rects exist")
	region := drag_region(r.s)
	testing.expect(t, region == canvas.Rect{top.x, top.y, dark.x - top.x, top.h}, "drag region is header before tools")
	testing.expect(t, region.w >= 250, "ample blank drag area at 760 wide")
}

@(test)
test_window_native_mode_and_back :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	configure_window(r.s, false, true, false)
	pump(t, r)
	testing.expect(t, find_node(r.s, "title") < 0, "native omits duplicate title")
	testing.expect(t, find_node(r.s, "window-minimize") < 0, "native omits minimize")
	testing.expect(t, find_node(r.s, "window-maximize") < 0, "native omits maximize")
	testing.expect(t, find_node(r.s, "window-close") < 0, "native omits close")
	testing.expect(t, find_node(r.s, "dark-toggle") >= 0, "native keeps dark tool")
	testing.expect(t, find_node(r.s, "reset") >= 0, "native keeps reset tool")
	testing.expect(t, grip_pixels(r) == 0, "no grip in native mode")
	top, _ := rect_of(r.s, "top")
	dark, _ := rect_of(r.s, "dark-toggle")
	testing.expect(t, drag_region(r.s).w == dark.x - top.x, "native drag region ends at first tool")

	configure_window(r.s, true, true, false)
	pump(t, r)
	testing.expect(t, find_node(r.s, "title") >= 0, "custom title back after switch")
	testing.expect(t, find_node(r.s, "window-close") >= 0, "custom captions back after switch")
	testing.expect(t, grip_pixels(r) > 0, "grip back after switch")
	border := u32(r.s.th.border)
	testing.expect(t, pixel_at(r, W / 2, top.y + top.h - 1) == border, "full redraw coherent after mode switch")
}

@(test)
test_window_fixed_omits_maximize :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	configure_window(r.s, true, false, false)
	pump(t, r)
	testing.expect(t, find_node(r.s, "window-minimize") >= 0, "fixed keeps minimize")
	testing.expect(t, find_node(r.s, "window-maximize") < 0, "fixed omits maximize")
	testing.expect(t, find_node(r.s, "window-close") >= 0, "fixed keeps close")
	testing.expect(t, grip_pixels(r) == 0, "no grip when fixed-size")
}

@(test)
test_window_maximized_restore :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	configure_window(r.s, true, true, true)
	pump(t, r)
	testing.expect(t, node_name(r.s, "window-maximize") == "Restore", "maximized shows restore name")
	testing.expect(t, grip_pixels(r) == 0, "no grip while maximized")
	click_id(t, r, "window-maximize")
	testing.expect(t, take_window_action(r.s) == .Toggle_Maximize, "restore click requests toggle")
	testing.expect(t, take_window_action(r.s) == .None, "action delivered once")
	testing.expect(t, event_has(r.s, "restore requested"), "restore event")
	configure_window(r.s, true, true, false)
	pump(t, r)
	testing.expect(t, node_name(r.s, "window-maximize") == "Maximize", "unmaximized shows maximize name")
	testing.expect(t, grip_pixels(r) > 0, "grip returns when restored")
}

@(test)
test_window_minimize_action_once :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "window-minimize")
	testing.expect(t, take_window_action(r.s) == .Minimize, "minimize click requests minimize")
	testing.expect(t, take_window_action(r.s) == .None, "minimize delivered once")
	testing.expect(t, !should_close(r.s), "minimize does not close")
	testing.expect(t, event_has(r.s, "minimize requested"), "minimize event")
}

@(test)
test_window_close_not_an_action :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "window-close")
	testing.expect(t, should_close(r.s), "close still latches should_close")
	testing.expect(t, take_window_action(r.s) == .None, "close is not a window action")
}

@(test)
test_window_caption_keyboard :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	// Focus the dark toggle by clicking it, then Tab twice to
	// minimize (dark -> reset -> minimize), then Space activates.
	click_id(t, r, "dark-toggle")
	key(t, r, .Tab)
	key(t, r, .Tab)
	key(t, r, .Space)
	testing.expect(t, take_window_action(r.s) == .Minimize, "keyboard activates caption button")
}

@(test)
test_window_close_hover_red :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	rc, ok := rect_of(r.s, "window-close")
	testing.expect(t, ok, "close rect exists")
	testing.expect(t, rect_pixels(r, rc, close_hover_color()) == 0, "no red before hover")
	cx, cy := center_of(r.s, "window-close")
	send(t, r, ui_event_move(cx, cy))
	pump(t, r)
	testing.expect(t, rect_pixels(r, rc, close_hover_color()) > 0, "close hover paints red")
	send(t, r, ui_event_move(10, 300))
	pump(t, r)
	testing.expect(t, rect_pixels(r, rc, close_hover_color()) == 0, "red clears when hover leaves")
}

ui_event_move :: proc(x: i32, y: i32) -> ui.Event {
	return ui.Event(ui.Pointer_Move{x = x, y = y})
}

@(test)
test_window_small_640x420 :: proc(t: ^testing.T) {
	r := rig_make_size(t, "button", 640, 420)
	defer rig_free(r)
	pump(t, r)
	top, _ := rect_of(r.s, "top")
	close_rc, cok := rect_of(r.s, "window-close")
	testing.expect(t, cok, "close present at 640x420")
	testing.expect(t, close_rc.x + close_rc.w == 640 - 8, "close clear of the 8px right resize band")
	testing.expect(t, close_rc.y >= top.y + 8, "close clear of the 8px top resize band")
	testing.expect(t, find_node(r.s, "window-minimize") >= 0, "minimize at small size")
	testing.expect(t, find_node(r.s, "window-maximize") >= 0, "maximize at small size")
	region := drag_region(r.s)
	dark, _ := rect_of(r.s, "dark-toggle")
	testing.expect(t, region.w == dark.x - top.x && region.w >= 180, "ample drag area at 640 wide, ends at tools")
	testing.expect(t, grip_pixels(r) > 0, "grip at small size")
}

@(test)
test_window_configure_same_no_spin :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	for _ in 0..<3 {
		configure_window(r.s, true, true, false)
		again, ok := draw(r.s, rig_canvas(r))
		testing.expect(t, ok && !again, "repeated same configure does not spin")
		ack(r.s, true)
		free_all(context.temp_allocator)
	}
}
