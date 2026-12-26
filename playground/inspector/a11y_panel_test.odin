#+build !js
// Inspector accessibility dev panel tests (U10): the dump
// for a live page, and the disabled-by-default empty dump.
package inspector

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"

@(test)
test_inspector_a11y_dump_disabled_by_default :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	buf: [4096]u8
	testing.expect_value(t, a11y_dump(r.s, buf[:]), 0)
}

@(test)
test_inspector_a11y_dump_live_page :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	s2 := new(State)
	defer {
		destroy(s2)
		free(s2)
	}
	nodes := make([]ui.A11y_Node, A11Y_POOL)
	defer delete(nodes)
	prev := make([]ui.A11y_Node, A11Y_POOL)
	defer delete(prev)
	changes := make([]ui.A11y_Change, A11Y_POOL)
	defer delete(changes)
	overrides := make([]ui.A11y_Override, A11Y_OVERRIDES)
	defer delete(overrides)
	iface := ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	testing.expect(t, init_with_a11y(s2, iface, "button", nil, nil, nil, nodes, prev, changes, overrides), "a11y init")
	pixels := make([]u32, W * H)
	defer delete(pixels)
	for _ in 0..<4 {
		_, ok := draw(s2, canvas.canvas_make(pixels, W, H, W))
		testing.expect(t, ok, "a11y draw ok")
		ack(s2, true)
		free_all(context.temp_allocator)
	}
	buf := make([]u8, 16384)
	defer delete(buf)
	n := a11y_dump(s2, buf)
	text := string(buf[:n])
	testing.expect(t, n > 0, "dump non-empty")
	testing.expect(t, strings.contains(text, "button"), "dump has the button role")
	testing.expect(t, strings.contains(text, "Save changes"), "dump has the specimen label")
	testing.expect(t, strings.contains(text, "window"), "dump root is the window role")
}
