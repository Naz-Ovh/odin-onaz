package a11y

import "core:testing"
import ui "onaz:ui"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// Headless tests for the portable bridge core: lazy-pool
// enable/disable cycle, snapshot tree walking and change
// classification. No OS calls (backends add those).

A11y_Rig :: struct {
	ctx:     ui.Context,
	nodes:   []ui.Node,
	sa:      []u8,
	sb:      []u8,
	dmg:     []canvas.Rect,
	dl:      dl.List,
	pixels:  []u32,
	th:      theme.Theme,
	fake:    Fake_Text,
}

Fake_Text :: struct {
	char_w: i32,
}

fake_measure :: proc(user: rawptr, text: string, st: ui.Text_Style) -> (i32, i32, ui.Error) {
	f := cast(^Fake_Text)user
	_ = st
	return i32(len(text)) * f.char_w, st.size_px, nil
}

fake_draw :: proc(user: rawptr, c: ^canvas.Canvas, x, baseline: i32, text: string, st: ui.Text_Style, color: canvas.Color, max_w: i32) -> (i32, ui.Error) {
	_ = user
	_ = st
	_ = baseline
	_ = color
	_ = max_w
	_ = c
	_ = x
	_ = text
	return 0, nil
}

fake_metrics :: proc(user: rawptr, st: ui.Text_Style) -> (i32, i32, i32) {
	_ = user
	return st.size_px * 4 / 5, st.size_px / 5, st.size_px * 6 / 5
}

a11y_make_rig :: proc(t: ^testing.T) -> ^A11y_Rig {
	r := new(A11y_Rig)
	r.nodes = make([]ui.Node, 64)
	r.sa = make([]u8, 8192)
	r.sb = make([]u8, 8192)
	r.dmg = make([]canvas.Rect, 16)
	r.pixels = make([]u32, 400 * 400)
	r.fake.char_w = 6
	theme.init(&r.th)
	dl.init(&r.dl)
	cfg := ui.Config{
		nodes = r.nodes, strings_a = r.sa, strings_b = r.sb,
		damage = r.dmg, display_list = &r.dl, theme = &r.th,
		text = ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics},
		a11y_enabled = false,
	}
	err := ui.context_init(&r.ctx, cfg)
	testing.expect(t, err == nil, "rig context_init")
	return r
}

a11y_rig_frame :: proc(t: ^testing.T, r: ^A11y_Rig) {
	err := ui.frame_begin(&r.ctx, canvas.canvas_make(r.pixels, 400, 400, 400), 400, 400, 1000)
	testing.expect(t, err == nil, "frame_begin")
	_ = ui.column(&r.ctx, "root", {})
	_, _ = ui.button(&r.ctx, "go", "Go")
	_ = ui.end(&r.ctx)
	committed, ferr := ui.frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "frame committed")
	if ui.context_needs_ack(&r.ctx) {
		testing.expect(t, ui.context_present_ack(&r.ctx, true) == nil, "present ack")
	}
}

@(test)
test_a11y_bridge_lazy_enable_cycle :: proc(t: ^testing.T) {
	r := a11y_make_rig(t)
	defer {
		dl.destroy(&r.dl)
		delete(r.nodes)
		delete(r.sa)
		delete(r.sb)
		delete(r.dmg)
		delete(r.pixels)
		free(r)
	}
	a11y_rig_frame(t, r)
	testing.expect(t, ui.a11y_snapshot(&r.ctx) == nil, "no snapshot while off")

	br: A11y_Bridge
	testing.expect_value(t, a11y_bridge_attach(&br, {ctx = &r.ctx}), A11y_Error.None)
	testing.expect(t, !a11y_bridge_enabled(&br))
	testing.expect_value(t, a11y_bridge_enable(&br), A11y_Error.None)
	testing.expect(t, a11y_bridge_enabled(&br))
	// Pools allocated lazily at default sizes.
	testing.expect_value(t, len(br.cfg.nodes), A11Y_NODES_DEFAULT)
	testing.expect_value(t, len(br.cfg.changes), A11Y_CHANGES_DEFAULT)

	// One committed frame with the snapshot on.
	a11y_rig_frame(t, r)
	snap := a11y_bridge_snapshot(&br)
	testing.expect(t, len(snap) > 0, "snapshot after enable + frame")

	// Tree walking: root has a button child.
	kids: [16]ui.A11y_Id
	nk := a11y_children(snap, snap[0].id, kids[:])
	testing.expect(t, nk >= 1, "root has children")

	_ = a11y_bridge_flush(&br)
	testing.expect(t, br.version >= 2, "version advanced on first snapshot")

	a11y_bridge_disable(&br)
	testing.expect(t, !a11y_bridge_enabled(&br))
	a11y_bridge_detach(&br)
	testing.expect(t, !br.attached)
}

@(test)
test_a11y_classify_and_focus :: proc(t: ^testing.T) {
	added := ui.A11y_Change{kind = .Added, id = 1, parent = 0}
	testing.expect_value(t, a11y_classify_change(added), A11y_Bridge_EventKind.Structure_Changed)
	changed := ui.A11y_Change{kind = .Changed, id = 2}
	testing.expect_value(t, a11y_classify_change(changed), A11y_Bridge_EventKind.Properties_Changed)

	ch := ui.A11y_Changes{focus_changed = true, prev_focus = 5, focus = 9}
	prev, cur, moved := a11y_focus_pair(ch)
	testing.expect(t, moved)
	testing.expect_value(t, prev, ui.A11y_Id(5))
	testing.expect_value(t, cur, ui.A11y_Id(9))

	testing.expect(t, a11y_is_enabled_state(ui.A11y_Node{states = {}}))
	testing.expect(t, !a11y_is_enabled_state(ui.A11y_Node{states = {.Disabled}}))
	testing.expect(t, !a11y_is_enabled_state(ui.A11y_Node{states = {.Hidden}}))
}

@(test)
test_a11y_bounds_offset :: proc(t: ^testing.T) {
	br: A11y_Bridge
	br.cfg.x_off = 100
	br.cfg.y_off = 200
	e := ui.A11y_Node{bounds = {10, 20, 30, 40}}
	x, y, w, h := a11y_node_abs_bounds(&br, e)
	testing.expect_value(t, x, i64(110))
	testing.expect_value(t, y, i64(220))
	testing.expect_value(t, w, i64(30))
	testing.expect_value(t, h, i64(40))
}
