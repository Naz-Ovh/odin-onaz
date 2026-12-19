// Turnkey preset setup window powered by onaz:ui/app.Runner.
package pack_setup_ui

import "core:fmt"
import "core:time"
import "onaz:ui/app"
import "onaz:gfx/canvas"
import plat "onaz:platform"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Setup_Callbacks :: struct {
	user:      rawptr,
	on_action: proc(user: rawptr, act: Wizard_Action, state: ^Wizard_State) -> bool,
	on_tick:   proc(user: rawptr, state: ^Wizard_State) -> bool,
}

@(private = "file")
Run_State :: struct {
	cfg:           Wizard_Config,
	state:         ^Wizard_State,
	cb:            Setup_Callbacks,
	t0:            time.Tick,
	last_progress: f32,
	last_page:     Page,
}

// run_window opens the 680x460 two-column Onaz installer window and loops until done.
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
		t0 = time.tick_now(),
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
			drag_rect = setup_drag_rect_cb,
			on_close_request = setup_close_req_cb,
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
		width = 680,
		height = 460,
		min_w = 620,
		min_h = 430,
		titlebar = .Custom,
		resizable = true,
	})
	if win == nil {
		return false
	}
	if win.custom_titlebar {
		dr := titlebar_drag_rect(&win.ctx, win.phys_w, win.scale_permille)
		_ = plat.window_set_drag_region(runner.platform, win.handle, plat.Rect{x = dr.x, y = dr.y, w = dr.w, h = dr.h})
	}

	for !runner.quit && !runner.fatal && len(runner.windows) > 0 {
		wait_cap := i32(16) if rs.state.page == .Progress else i32(-2)
		if !app.step(&runner, wait_cap) {
			break
		}
		if rs.state.page == .Progress {
			rs.state.anim_phase = f32(time.duration_seconds(time.tick_since(rs.t0)))
			if cb.on_tick != nil && !cb.on_tick(cb.user, rs.state) {
				runner.quit = true
			}
			app.request_frame(&runner, win)
			rs.last_progress = rs.state.progress
			rs.last_page = rs.state.page
		}
		free_all(context.temp_allocator)
	}
	return !runner.fatal
}

@(private = "file")
setup_build_cb :: proc(r: ^app.Runner, win: ^app.Window) -> ui.Error {
	rs := cast(^Run_State)r.cb.user
	rs.state.custom_titlebar = win.custom_titlebar
	_, err := wizard_build(&win.ctx, rs.cfg, rs.state)
	return err
}

@(private = "file")
setup_post_commit_cb :: proc(r: ^app.Runner, win: ^app.Window, surface: ^canvas.Canvas) -> bool {
	rs := cast(^Run_State)r.cb.user
	stamp_window_chrome(&win.ctx, surface, r.theme, win.custom_titlebar)
	act := wizard_commit(rs.state)
	if rs.state.minimize_requested {
		rs.state.minimize_requested = false
		_ = plat.window_minimize(r.platform, win.handle)
	}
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

@(private = "file")
setup_drag_rect_cb :: proc(r: ^app.Runner, win: ^app.Window) -> canvas.Rect {
	_ = r
	return titlebar_drag_rect(&win.ctx, win.phys_w, win.scale_permille)
}

@(private = "file")
setup_close_req_cb :: proc(r: ^app.Runner, win: ^app.Window) -> bool {
	rs := cast(^Run_State)r.cb.user
	if rs.cb.on_action != nil {
		if rs.cb.on_action(rs.cb.user, .Cancel, rs.state) {
			app.request_frame(r, win)
			return false
		}
	}
	return true
}
