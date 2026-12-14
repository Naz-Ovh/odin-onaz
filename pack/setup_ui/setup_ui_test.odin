// Offscreen headless tests for all 5 pages and actions of onaz:pack/setup_ui.
package pack_setup_ui

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private = "file")
Fake_Text :: struct {
	char_w: i32,
}

@(private = "file")
fake_measure :: proc(ctx: rawptr, text: string, style: ui.Text_Style) -> (i32, i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	return i32(len(text)) * ft.char_w, style.size_px, nil
}

@(private = "file")
fake_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x: i32, baseline: i32, text: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	w := min(i32(len(text)) * ft.char_w, max_w)
	h := max(1, style.size_px * 2 / 3)
	canvas.fill_rect(c, {x, baseline - h, w, h}, color)
	return w, nil
}

@(private = "file")
fake_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (i32, i32, i32) {
	_ = ctx
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

@(private = "file")
Headless_Rig :: struct {
	ctx:    ui.Context,
	th:     theme.Theme,
	ft:     Fake_Text,
	nodes:  []ui.Node,
	sa:     []u8,
	sb:     []u8,
	dmg:    []canvas.Rect,
	pixels: []u32,
}

@(private = "file")
rig_init :: proc(r: ^Headless_Rig, t: ^testing.T) {
	r.ft.char_w = 7
	theme.init(&r.th)
	r.nodes = make([]ui.Node, 256)
	r.sa = make([]u8, 16384)
	r.sb = make([]u8, 16384)
	r.dmg = make([]canvas.Rect, 32)
	r.pixels = make([]u32, 560 * 440)
	ucfg := ui.Config{
		nodes = r.nodes, strings_a = r.sa, strings_b = r.sb,
		damage = r.dmg, theme = &r.th,
		text = ui.Text_Iface{ctx = &r.ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics},
	}
	err := ui.context_init(&r.ctx, ucfg)
	testing.expect(t, err == nil, "context_init")
}

@(private = "file")
rig_free :: proc(r: ^Headless_Rig) {
	delete(r.nodes)
	delete(r.sa)
	delete(r.sb)
	delete(r.dmg)
	delete(r.pixels)
}

@(private = "file")
run_frame :: proc(t: ^testing.T, r: ^Headless_Rig, cfg: Wizard_Config, state: ^Wizard_State) -> Wizard_Action {
	c := canvas.canvas_make(r.pixels, 560, 440, 560)
	ferr := ui.frame_begin(&r.ctx, c, 560, 440, 1000)
	testing.expect(t, ferr == nil, "frame_begin")
	_, berr := wizard_build(&r.ctx, cfg, state)
	testing.expect(t, berr == nil, "wizard_build")
	committed, eerr := ui.frame_end(&r.ctx)
	testing.expect(t, committed && eerr == nil, "frame_end")
	_ = ui.context_present_ack(&r.ctx, true)
	return wizard_commit(state)
}

@(private = "file")
click_id :: proc(t: ^testing.T, r: ^Headless_Rig, id: string) {
	for i in 0 ..< len(r.ctx.nodes) {
		n := &r.ctx.nodes[i]
		if n.used && !n.staged_new && n.c_id == id {
			cx := n.c_rect.x + n.c_rect.w / 2
			cy := n.c_rect.y + n.c_rect.h / 2
			_, derr := ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Down{x = cx, y = cy, button = 1, serial = 1}))
			testing.expect(t, derr == nil, "dispatch down")
			_, uerr := ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Up{x = cx, y = cy, button = 1, serial = 1}))
			testing.expect(t, uerr == nil, "dispatch up")
			return
		}
	}
	testing.expect(t, false, "click target id not found")
}

@(test)
test_setup_ui_all_pages_and_actions :: proc(t: ^testing.T) {
	r: Headless_Rig
	rig_init(&r, t)
	defer rig_free(&r)

	steps := [2]string{"1. Step one", "2. Step two"}
	cfg := Wizard_Config{
		app_name = "Sample App",
		version = "1.0.0",
		subtitle = "Desktop Installer",
		allow_scope = true,
		allow_folder = true,
		allow_desktop_shortcut = true,
		allow_launch_after = true,
		done_steps_heading = "Ready to use",
		done_steps = steps[:],
		done_folder_button = "Open folder",
	}
	state: Wizard_State
	wizard_state_init(&state, "/opt/sample", false)
	testing.expect(t, wizard_add_part(&state, {id = "app", title = "Application", size_bytes = 2 * 1024 * 1024, required = true, selected = true}), "add part 1")
	testing.expect(t, wizard_add_part(&state, {id = "cli", title = "CLI tool", size_bytes = 512 * 1024, selected = true}), "add part 2")
	testing.expect_value(t, wizard_selected_bytes(&state), u64(2 * 1024 * 1024 + 512 * 1024))

	// Welcome -> Customize -> Options.
	_ = run_frame(t, &r, cfg, &state)
	click_id(t, &r, "btn_customize")
	act := run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.None)
	testing.expect_value(t, state.page, Page.Options)

	// Toggle CLI off and switch to Machine scope, then click Install.
	_ = run_frame(t, &r, cfg, &state)
	click_id(t, &r, "part_1")
	_ = run_frame(t, &r, cfg, &state)
	testing.expect(t, !state.parts[1].selected, "part 1 unchecked")

	click_id(t, &r, "rad_mach")
	_ = run_frame(t, &r, cfg, &state)
	testing.expect_value(t, state.scope, Scope.Machine)

	click_id(t, &r, "btn_opt_install")
	act = run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.Start_Install)

	// Progress page + Cancel click.
	state.page = .Progress
	state.progress = 0.65
	state.status_text = "Writing files..."
	_ = run_frame(t, &r, cfg, &state)
	click_id(t, &r, "btn_prog_cancel")
	act = run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.Cancel)

	// Done page + Open folder + Launch_And_Finish.
	state.page = .Done
	_ = run_frame(t, &r, cfg, &state)
	click_id(t, &r, "btn_done_dir")
	act = run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.Open_Done_Folder)
	click_id(t, &r, "btn_finish")
	act = run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.Launch_And_Finish)

	// Error page + Close -> Finish.
	state.page = .Error
	state.error_title = "Permission denied"
	state.error_detail = "Run as administrator."
	_ = run_frame(t, &r, cfg, &state)
	click_id(t, &r, "btn_err_close")
	act = run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.Finish)
}
