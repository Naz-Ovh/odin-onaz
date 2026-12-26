// Offscreen headless tests for all 5 pages, custom titlebar chrome,
// drag region, dark mode, and maintenance flows of onaz:pack/setup_ui.
package pack_setup_ui

import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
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
	dl:     dl.List,
	pixels: []u32,
}

@(private = "file")
rig_init :: proc(r: ^Headless_Rig, t: ^testing.T, dark := false) {
	r.ft.char_w = 7
	if dark {
		theme.init_dark(&r.th)
	} else {
		theme.init(&r.th)
	}
	r.nodes = make([]ui.Node, 512)
	r.sa = make([]u8, 32768)
	r.sb = make([]u8, 32768)
	r.dmg = make([]canvas.Rect, 64)
	r.pixels = make([]u32, 680 * 460)
	dl.init(&r.dl)
	ucfg := ui.Config{
		nodes = r.nodes, strings_a = r.sa, strings_b = r.sb,
		damage = r.dmg, display_list = &r.dl, theme = &r.th,
		text = ui.Text_Iface{ctx = &r.ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics},
	}
	err := ui.context_init(&r.ctx, ucfg)
	testing.expect(t, err == nil, "context_init")
}

@(private = "file")
rig_free :: proc(r: ^Headless_Rig) {
	dl.destroy(&r.dl)
	delete(r.nodes)
	delete(r.sa)
	delete(r.sb)
	delete(r.dmg)
	delete(r.pixels)
}

@(private = "file")
run_frame :: proc(t: ^testing.T, r: ^Headless_Rig, cfg: Wizard_Config, state: ^Wizard_State) -> Wizard_Action {
	c := canvas.canvas_make(r.pixels, 680, 460, 680)
	ferr := ui.frame_begin(&r.ctx, c, 680, 460, 1000)
	testing.expect(t, ferr == nil, "frame_begin")
	_, berr := wizard_build(&r.ctx, cfg, state)
	testing.expect(t, berr == nil, "wizard_build")
	committed, eerr := ui.frame_end(&r.ctx)
	testing.expect(t, committed && eerr == nil, "frame_end")
	stamp_window_chrome(&r.ctx, &c, &r.th, state.custom_titlebar)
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

@(private = "file", require_results)
rects_overlap :: proc(a, b: canvas.Rect) -> bool {
	if a.w <= 0 || a.h <= 0 || b.w <= 0 || b.h <= 0 {
		return false
	}
	return a.x < b.x + b.w && a.x + a.w > b.x && a.y < b.y + b.h && a.y + a.h > b.y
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

	// Welcome -> check button heights and transition Customize -> Options.
	_ = run_frame(t, &r, cfg, &state)
	for id in ([3]string{"btn_customize", "btn_cancel", "btn_install"}) {
		br, ok := find_node_rect(&r.ctx, id)
		testing.expect(t, ok && br.h >= 30, "footer buttons must not be squished")
	}
	click_id(t, &r, "btn_customize")
	act := run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.None)
	testing.expect_value(t, state.page, Page.Options)
	testing.expect(t, state.visited_options, "visited_options recorded")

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
	state.anim_phase = 0.4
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

@(test)
test_setup_ui_custom_titlebar_and_drag :: proc(t: ^testing.T) {
	r: Headless_Rig
	rig_init(&r, t, true)
	defer rig_free(&r)

	cfg := Wizard_Config{
		app_name = "Sample App",
		version = "2.1.0",
		subtitle = "Desktop Installer",
		allow_scope = true,
		allow_folder = true,
	}
	state: Wizard_State
	wizard_state_init(&state, "/opt/sample", true)
	state.custom_titlebar = true
	_ = wizard_add_part(&state, {id = "app", title = "Application", size_bytes = 1024 * 1024, required = true, selected = true})

	_ = run_frame(t, &r, cfg, &state)
	drag := titlebar_drag_rect(&r.ctx, 680, 1000)
	testing.expect(t, drag.w >= 400 && drag.h >= 32, "titlebar drag rect spans header")

	r_tb, ok_tb := find_node_rect(&r.ctx, "setup_titlebar")
	r_ft, ok_ft := find_node_rect(&r.ctx, "setup_footer")
	testing.expect(t, ok_tb && r_tb.h >= 38 && r_tb.w >= 660, "titlebar spans full width and height")
	testing.expect(t, ok_ft && r_ft.h >= 56 && r_ft.w >= 440, "footer spans right pane width and height")

	r_min, ok_min := find_node_rect(&r.ctx, "win_min")
	r_cls, ok_cls := find_node_rect(&r.ctx, "win_close")
	testing.expect(t, ok_min && ok_cls, "caption buttons present")
	testing.expect(t, r_min.h >= 24 && r_cls.h >= 24, "caption buttons not squished")
	testing.expect(t, !rects_overlap(drag, r_min), "drag_rect must not overlap win_min")
	testing.expect(t, !rects_overlap(drag, r_cls), "drag_rect must not overlap win_close")

	for id in ([3]string{"btn_uninstall", "btn_cancel", "btn_repair"}) {
		br, ok := find_node_rect(&r.ctx, id)
		testing.expect(t, ok && br.h >= 30, "maintenance footer buttons not squished")
	}

	r_side, ok_side := find_node_rect(&r.ctx, "setup_sidebar")
	testing.expect(t, ok_side && r_side.w >= 200 && r_side.h >= 380, "sidebar spans left column")

	click_id(t, &r, "win_min")
	_ = run_frame(t, &r, cfg, &state)
	testing.expect(t, state.minimize_requested, "win_min triggers minimize_requested")

	click_id(t, &r, "win_close")
	act := run_frame(t, &r, cfg, &state)
	testing.expect_value(t, act, Wizard_Action.Cancel)
}
