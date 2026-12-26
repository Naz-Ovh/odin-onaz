#+build !js
// Dialog ui.Context binding tests: a bound modal dialog
// traps Tab inside the bound subtree and closing restores
// the pre-dialog focus; footer buttons also accept a
// matched right-click release. Shares the fake text rig
// from dialog_test.odin (same package).
package dialog

import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Bind_Rig :: struct {
	ctx:    ui.Context,
	fake:   Fake_Text,
	th:     theme.Theme,
	nodes:  []ui.Node,
	sa:     []u8,
	sb:     []u8,
	dmg:    []canvas.Rect,
	dl:     dl.List,
	pixels: []u32,
	st:     State,
}

bind_rig_make :: proc(t: ^testing.T) -> ^Bind_Rig {
	r := new(Bind_Rig)
	r.nodes = make([]ui.Node, 64)
	r.sa = make([]u8, 4096)
	r.sb = make([]u8, 4096)
	r.dmg = make([]canvas.Rect, 16)
	r.pixels = make([]u32, 800 * 600)
	r.fake.char_w = 6
	theme.init(&r.th)
	dl.init(&r.dl)
	iface := ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	cfg := ui.Config{nodes = r.nodes, strings_a = r.sa, strings_b = r.sb, damage = r.dmg, display_list = &r.dl, theme = &r.th, text = iface}
	testing.expect(t, ui.context_init(&r.ctx, cfg) == nil, "bind rig context_init")
	return r
}

bind_rig_free :: proc(r: ^Bind_Rig) {
	dl.destroy(&r.dl)
	delete(r.nodes)
	delete(r.sa)
	delete(r.sb)
	delete(r.dmg)
	delete(r.pixels)
	free(r)
}

bind_canvas :: proc(r: ^Bind_Rig) -> canvas.Canvas {
	return canvas.canvas_make(r.pixels, 800, 600, 800)
}

bind_iface :: proc(r: ^Bind_Rig) -> ui.Text_Iface {
	return ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
}

// bind_frame builds outside + dlg{in1, in2} and commits it.
bind_frame :: proc(t: ^testing.T, r: ^Bind_Rig) {
	testing.expect(t, ui.frame_begin(&r.ctx, bind_canvas(r), 800, 600, 1000) == nil)
	ui.column(&r.ctx, {id = "root", gap = 4, pad = 8})
	_ = ui.button(&r.ctx, "Outside", {id = "outside"})
	ui.column(&r.ctx, {id = "dlg", gap = 4, pad = 8})
	_ = ui.button(&r.ctx, "One", {id = "in1"})
	_ = ui.button(&r.ctx, "Two", {id = "in2"})
	ui.end(&r.ctx)
	ui.end(&r.ctx)
	committed, ferr := ui.frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil)
	if ui.context_needs_ack(&r.ctx) {
		testing.expect(t, ui.context_present_ack(&r.ctx, true) == nil)
	}
}

bind_focused_is :: proc(r: ^Bind_Rig, id: string) -> bool {
	return ui.focused_handle(&r.ctx) == ui.handle_of_id(&r.ctx, id)
}

@(test)
test_dialog_bind_modal_trap_and_restore :: proc(t: ^testing.T) {
	r := bind_rig_make(t)
	defer bind_rig_free(r)
	bind_frame(t, r)
	// Focus lands on the outside button via its committed rect.
	out := ui.handle_of_id(&r.ctx, "outside")
	testing.expect(t, out != (ui.Node_Handle{}), "outside button committed")
	rect := r.ctx.nodes[out.index].c_rect
	_, derr := ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Down{x = rect.x + rect.w / 2, y = rect.y + rect.h / 2, button = 1, serial = 1}))
	testing.expect(t, derr == nil)
	_, uerr := ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Up{x = rect.x + rect.w / 2, y = rect.y + rect.h / 2, button = 1, serial = 1}))
	testing.expect(t, uerr == nil)
	testing.expect(t, bind_focused_is(r, "outside"), "outside button focused")
	// Bind + open modal: trap pushes, focus moves inside.
	bind_context(&r.st, &r.ctx, ui.handle_of_id(&r.ctx, "dlg"))
	open(&r.st, Config{title = "Confirm", modal = true, primary_label = "OK", secondary_label = "Cancel"})
	testing.expect(t, ui.modal_depth(&r.ctx) == 1, "modal open pushes the trap")
	testing.expect(t, bind_focused_is(r, "in1"), "focus starts inside the dialog subtree")
	// Tab in the bound context wraps inside the subtree.
	_, terr := ui.dispatch(&r.ctx, ui.Event(ui.Key{code = .Tab, down = true}))
	testing.expect(t, terr == nil)
	testing.expect(t, bind_focused_is(r, "in2"), "tab moves inside")
	_, terr2 := ui.dispatch(&r.ctx, ui.Event(ui.Key{code = .Tab, down = true}))
	testing.expect(t, terr2 == nil)
	testing.expect(t, bind_focused_is(r, "in1"), "tab wraps inside the dialog subtree")
	// Escape closes: trap pops and focus returns outside.
	res := input(&r.st, ui.Event(ui.Key{code = .Escape, down = true}))
	testing.expect(t, res.closed && res.action == .Escape, "escape closes the dialog")
	testing.expect(t, ui.modal_depth(&r.ctx) == 0, "close pops the trap")
	testing.expect(t, bind_focused_is(r, "outside"), "close restores the pre-dialog focus")
	// Modeless open never traps.
	open(&r.st, Config{title = "Confirm", modal = false, primary_label = "OK"})
	testing.expect(t, ui.modal_depth(&r.ctx) == 0, "modeless dialog does not trap")
	close(&r.st)
}

@(test)
test_dialog_footer_right_click :: proc(t: ^testing.T) {
	r := bind_rig_make(t)
	defer bind_rig_free(r)
	cfg := Config{title = "Confirm", primary_label = "OK"}
	open(&r.st, cfg)
	_, ok := draw_frame(&r.st, bind_canvas(r), cfg, bind_iface(r), r.th)
	testing.expect(t, ok, "dialog draws")
	cx := r.st.primary_r.x + r.st.primary_r.w / 2
	cy := r.st.primary_r.y + r.st.primary_r.h / 2
	res := input(&r.st, ui.Event(ui.Pointer_Down{x = cx, y = cy, button = 3, serial = 1, time_ms = 1000}))
	testing.expect(t, res.handled && !res.closed, "right press arms the footer button")
	res = input(&r.st, ui.Event(ui.Pointer_Up{x = cx, y = cy, button = 3, serial = 1, time_ms = 1010}))
	testing.expect(t, res.closed && res.action == .Primary, "right release activates the footer button")
	testing.expect(t, res.button == 3 && res.clicks == 1, "result reports the right button")
}
