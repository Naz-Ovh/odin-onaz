// Turnkey preset setup window powered by onaz:app.Runner.
package pack_setup_ui

import "core:fmt"
import "onaz:app"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Setup_Callbacks :: struct {
	user:      rawptr,
	on_action: proc(user: rawptr, act: Wizard_Action, state: ^Wizard_State) -> bool,
	on_tick:   proc(user: rawptr, state: ^Wizard_State) -> bool,
}

@(private = "file")
Run_State :: struct {
	cfg:          Wizard_Config,
	state:        ^Wizard_State,
	cb:           Setup_Callbacks,
	last_progress: f32,
	last_page:    Page,
}

// run_window opens the preset 560x440 Onaz installer window and loops until done.
@(require_results)
run_window :: proc(
	cfg: Wizard_Config,
	state: ^Wizard_State,
	cb: Setup_Callbacks,
	th: ^theme.Theme,
	text: ui.Text_Iface,
	allocator := context.allocator,
) -> bool {
	if state == nil || th == nil {
		return false
	}
	rs := Run_State{
		cfg = cfg,
		state = state,
		cb = cb,
		last_progress = state.progress,
		last_page = state.page,
	}
	rcfg := app.Runner_Config{
		theme = th,
		text = text,
		cb = app.Callbacks{
			user = &rs,
			build = setup_build_cb,
			post_commit = setup_post_commit_cb,
		},
	}
	runner: app.Runner
	if !app.runner_init(&runner, rcfg, allocator) {
		return false
	}
	defer app.runner_destroy(&runner)

	title := fmt.tprintf("%s Setup", cfg.app_name if len(cfg.app_name) > 0 else "Application")
	win := app.open_window(&runner, app.Window_Spec{
		title = title,
		width = 560,
		height = 440,
		min_w = 500,
		min_h = 380,
		titlebar = .Native,
		resizable = true,
	})
	if win == nil {
		return false
	}

	for !runner.quit && !runner.fatal && len(runner.windows) > 0 {
		wait_cap := i32(50) if (rs.state.page == .Progress && cb.on_tick != nil) else i32(-2)
		if !app.step(&runner, wait_cap) {
			break
		}
		if rs.state.page == .Progress && cb.on_tick != nil {
			if !cb.on_tick(cb.user, rs.state) {
				runner.quit = true
			}
			if rs.state.progress != rs.last_progress || rs.state.page != rs.last_page {
				rs.last_progress = rs.state.progress
				rs.last_page = rs.state.page
				app.request_frame(&runner, win)
			}
		}
		free_all(context.temp_allocator)
	}
	return !runner.fatal
}

@(private = "file")
setup_build_cb :: proc(r: ^app.Runner, win: ^app.Window) -> ui.Error {
	_ = win
	rs := cast(^Run_State)r.cb.user
	_, err := wizard_build(&win.ctx, rs.cfg, rs.state)
	return err
}

@(private = "file")
setup_post_commit_cb :: proc(r: ^app.Runner, win: ^app.Window, surface: ^canvas.Canvas) -> bool {
	_ = win
	_ = surface
	rs := cast(^Run_State)r.cb.user
	act := wizard_commit(rs.state)
	if act != .None && rs.cb.on_action != nil {
		if !rs.cb.on_action(rs.cb.user, act, rs.state) {
			r.quit = true
		}
	}
	if rs.state.page != rs.last_page || rs.state.progress != rs.last_progress {
		rs.last_page = rs.state.page
		rs.last_progress = rs.state.progress
		return true
	}
	return false
}
