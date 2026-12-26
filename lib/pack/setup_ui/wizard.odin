// Immediate-style widget tree for the modern two-column installer wizard.
// Zero heap allocations per frame; works inside run_window or any custom
// onaz:ui host. Call wizard_commit(state) when ui.frame_end commits.
package pack_setup_ui

import "core:fmt"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// wizard_build emits one frame of the setup wizard: widgets write
// state, page changes and actions are staged. ui errors come from frame_end.
wizard_build :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> Wizard_Action {
	if ctx == nil || state == nil || ctx.theme == nil {
		return .None
	}
	state.staged = {}
	bind_art_state(ctx, cfg, state)
	th := ctx.theme

	ui.column(ctx, {id = "setup_root", gap = 0, pad = 0, grow = 1})
	if state.custom_titlebar {
		build_titlebar(ctx, th, cfg, state)
		ui.separator(ctx)
	}

	hbox(ctx, 0, 1)
	build_sidebar(ctx, th, cfg, state)
	ui.container(ctx, {gap = 0, pad = 0, bg = th.border, style = {width = 1, radius = 0}})
	ui.end(ctx)
	build_right_pane(ctx, th, cfg, state)
	ui.end(ctx)
	ui.end(ctx)
	return state.staged.action
}

@(private, require_results)
lbl_st :: proc(size: i32 = 0, weight: i16 = 0, ink: canvas.Color = {}) -> ui.Style {
	return ui.Style{font_size = size, font_weight = weight, ink = ink, pad_x = 0, pad_y = 0}
}

// hbox opens a transparent row without padding.
@(private)
hbox :: proc(ctx: ^ui.Context, gap: i32 = 8, grow: i32 = 0, align: ui.Align = .Stretch, loc := #caller_location) {
	ui.row(ctx, {gap = gap, pad = 0, grow = grow, align = align, transparent = true}, loc)
}

// vbox opens a transparent column without padding.
@(private)
vbox :: proc(ctx: ^ui.Context, gap: i32 = 6, grow: i32 = 0, align: ui.Align = .Stretch, loc := #caller_location) {
	ui.column(ctx, {gap = gap, pad = 0, grow = grow, align = align, transparent = true}, loc)
}

@(private = "file")
bind_art_state :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) {
	state.art.th = ctx.theme
	state.art.scale = max(i32(1000), ui.scale_of(ctx))
	state.art.logo = cfg.logo
	state.art.tb_mark_cb = ui.Canvas_Cbs{draw = draw_titlebar_mark, user = state}
	state.art.hero_cb = ui.Canvas_Cbs{draw = draw_sidebar_hero, user = state}
	state.art.prog_cb = ui.Canvas_Cbs{draw = draw_progress_bar, user = state}
	state.art.badge_cb = ui.Canvas_Cbs{draw = draw_status_badge, user = state}
	for i in 0 ..< 4 {
		state.art.steps[i] = Step_Art_Bind{
			state = state,
			step_idx = i32(i),
			cbs = ui.Canvas_Cbs{draw = draw_step_dot, user = &state.art.steps[i]},
		}
	}
}

@(private = "file")
build_titlebar :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) {
	ui.container(ctx, {
		id = "setup_titlebar", horizontal = true, gap = 8, pad = 6, bg = theme.chrome_of(th),
		style = {height = 40, pad_x = 14, pad_y = 6, radius = 0},
	})
	if len(cfg.logo.pixels) > 0 && cfg.logo.width > 0 && cfg.logo.height > 0 {
		ui.image(ctx, cfg.logo, {width = 18, height = 18, fit = .Contain, align = .Center})
	} else {
		ui.canvas_view(ctx, {user = &state.art.tb_mark_cb, width = 18, height = 18, align = .Center})
	}
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	tbuf: [128]u8
	ui.label(ctx, fmt.bprintf(tbuf[:], "%s Setup", app_name), {align = .Center, style = lbl_st(12, 600)})
	if len(cfg.version) > 0 {
		vbuf: [48]u8
		ui.label(ctx, fmt.bprintf(vbuf[:], "v%s", cfg.version), {muted = true, align = .Center, style = lbl_st(11, 400)})
	}
	ui.spacer(ctx, {grow = 1})
	caption := ui.Style{width = 34, height = 28, radius = 6}
	if ui.button(ctx, "", {id = "win_min", kind = .Ghost, name = "Minimize", align = .Center, style = caption}) {
		state.staged.minimize_clicked = true
	}
	if ui.button(ctx, "", {id = "win_close", kind = .Ghost, name = "Close", align = .Center, style = caption}) {
		state.staged.close_clicked = true
	}
	ui.end(ctx)
}

@(private = "file")
build_sidebar :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) {
	ui.container(ctx, {
		id = "setup_sidebar", gap = 12, pad = 16, bg = theme.chrome_of(th),
		style = {width = 216, radius = 0},
	})
	if len(cfg.logo.pixels) > 0 && cfg.logo.width > 0 && cfg.logo.height > 0 {
		ui.image(ctx, cfg.logo, {width = 56, height = 56, fit = .Contain, align = .Center})
	} else {
		hbuf: [24]u8
		hname := fmt.bprintf(hbuf[:], "hero_%d", int(state.page))
		ui.canvas_view(ctx, {user = &state.art.hero_cb, width = 184, height = 88, name = hname})
	}
	vbox(ctx, 3)
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	ui.label(ctx, app_name, {style = lbl_st(15, 700)})
	if len(cfg.subtitle) > 0 {
		ui.label(ctx, cfg.subtitle, {muted = true, wrap = true, style = lbl_st(12, 400)})
	}
	if len(cfg.version) > 0 {
		vbuf: [48]u8
		ui.label(ctx, fmt.bprintf(vbuf[:], "Version %s", cfg.version), {muted = true, style = lbl_st(11, 400)})
	}
	ui.end(ctx)
	ui.separator(ctx)
	build_sidebar_steps(ctx, state)
	ui.spacer(ctx, {grow = 1})
	build_sidebar_meta(ctx, cfg, state)
	ui.end(ctx)
}

@(private = "file")
build_sidebar_steps :: proc(ctx: ^ui.Context, state: ^Wizard_State) {
	labels := [4]string{
		"Welcome",
		"Options",
		"Remove" if state.mode_uninstall else "Install",
		"Complete",
	}
	vbox(ctx, 0)
	active_idx := 0
	switch state.page {
	case .Welcome:  active_idx = 0
	case .Options:  active_idx = 1
	case .Progress: active_idx = 2
	case .Error:    active_idx = 2
	case .Done:     active_idx = 3
	}
	for lbl, i in labels {
		nbuf: [24]u8
		dname := fmt.bprintf(nbuf[:], "s_%d_%d_%v", int(state.page), i, state.visited_options)
		hbox(ctx, 10)
		ui.canvas_view(ctx, {user = &state.art.steps[i].cbs, width = 22, height = 30, name = dname, align = .Center})
		ui.label(ctx, lbl, {muted = i > active_idx, align = .Center, style = lbl_st(13, 600 if i == active_idx else 400)})
		ui.end(ctx)
	}
	ui.end(ctx)
}

@(private = "file")
build_sidebar_meta :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) {
	vbox(ctx, 4)
	if sz := wizard_selected_bytes(state); sz > 0 {
		sbuf: [48]u8
		lbuf: [64]u8
		line := fmt.bprintf(lbuf[:], "Size: %s", fmt_compact_bytes(sbuf[:], sz))
		ui.label(ctx, line, {muted = true, style = lbl_st(11, 400)})
	}
	if cfg.allow_scope {
		scope_line := "Scope: All users" if state.scope == .Machine else "Scope: Just me"
		ui.label(ctx, scope_line, {muted = true, style = lbl_st(11, 400)})
	}
	ui.end(ctx)
}

@(private)
build_footer :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) {
	ui.container(ctx, {
		id = "setup_footer", horizontal = true, gap = 8, pad = 12, bg = theme.surface_2_of(th),
		style = {height = 60, pad_x = 20, pad_y = 12, radius = 0},
	})
	st := ui.Style{height = 34, pad_x = 16, pad_y = 6, radius = 6}
	switch state.page {
	case .Welcome:
		if state.already_installed {
			if ui.button(ctx, "Uninstall", {id = "btn_uninstall", kind = .Danger, align = .Center, style = st}) {
				state.staged.action = .Start_Uninstall
			}
			ui.spacer(ctx, {grow = 1})
			if ui.button(ctx, "Cancel", {id = "btn_cancel", align = .Center, style = st}) {
				state.staged.action = .Cancel
			}
			if ui.button(ctx, "Repair", {id = "btn_repair", kind = .Primary, align = .Center, style = st}) {
				state.staged.action = .Start_Repair
			}
		} else {
			has_custom := cfg.allow_scope || cfg.allow_folder || cfg.allow_desktop_shortcut || state.part_count > 1
			if has_custom && ui.button(ctx, "Customize...", {id = "btn_customize", align = .Center, style = st}) {
				state.staged.next_page = .Options
			}
			ui.spacer(ctx, {grow = 1})
			if ui.button(ctx, "Cancel", {id = "btn_cancel", align = .Center, style = st}) {
				state.staged.action = .Cancel
			}
			if ui.button(ctx, "Install", {id = "btn_install", kind = .Primary, align = .Center, style = st}) {
				state.staged.action = .Start_Install
			}
		}
	case .Options:
		if ui.button(ctx, "Back", {id = "btn_back", align = .Center, style = st}) {
			state.staged.next_page = .Welcome
		}
		ui.spacer(ctx, {grow = 1})
		if ui.button(ctx, "Install", {id = "btn_opt_install", kind = .Primary, align = .Center, style = st}) {
			state.staged.action = .Start_Install
		}
	case .Progress:
		ui.spacer(ctx, {grow = 1})
		if ui.button(ctx, "Cancel", {id = "btn_prog_cancel", align = .Center, style = st}) {
			state.staged.action = .Cancel
		}
	case .Done:
		ui.spacer(ctx, {grow = 1})
		if ui.button(ctx, "Finish", {id = "btn_finish", kind = .Primary, align = .Center, style = st}) {
			state.staged.action = .Launch_And_Finish if (cfg.allow_launch_after && state.launch_after && !state.mode_uninstall) else .Finish
		}
	case .Error:
		ui.spacer(ctx, {grow = 1})
		if ui.button(ctx, "Close", {id = "btn_err_close", kind = .Primary, align = .Center, style = st}) {
			state.staged.action = .Finish
		}
	}
	ui.end(ctx)
}

@(private)
fmt_compact_bytes :: proc(buf: []u8, n: u64) -> string {
	if n >= 1024 * 1024 {
		mb := f64(n) / (1024.0 * 1024.0)
		return fmt.bprintf(buf, "%.1f MB", mb)
	}
	if n >= 1024 {
		kb := n / 1024
		return fmt.bprintf(buf, "%d KB", kb)
	}
	return fmt.bprintf(buf, "%d B", n)
}
