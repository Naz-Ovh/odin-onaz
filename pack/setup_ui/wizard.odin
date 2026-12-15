// Immediate-style widget tree for the modern two-column installer wizard.
// Zero heap allocations per frame; works inside run_window or any custom
// onaz:ui host. Call wizard_commit(state) when ui.frame_end commits.
package pack_setup_ui

import "core:fmt"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// wizard_build emits one frame of the setup wizard and stages edits/actions.
@(require_results)
wizard_build :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> (Wizard_Action, ui.Error) {
	if ctx == nil || state == nil || ctx.theme == nil {
		return .None, ui.Ui_Error.Bad_Input
	}
	init_staged(state)
	bind_art_state(ctx, cfg, state)
	th := ctx.theme

	if err := ui.column(ctx, "setup_root", {gap = 0, pad = 0, grow = 1}); err != nil {
		return .None, err
	}
	if state.custom_titlebar {
		if err := build_titlebar(ctx, th, cfg, state); err != nil {
			return .None, err
		}
		if err := ui.separator(ctx, "tb_sep"); err != nil {
			return .None, err
		}
	}

	if err := hbox(ctx, "setup_split", 0, 1); err != nil {
		return .None, err
	}
	if err := build_sidebar(ctx, th, cfg, state); err != nil {
		return .None, err
	}
	if err := ui.container(ctx, "split_divider", {
		horizontal = false,
		gap = 0,
		pad = 0,
		bg = th.border,
		style = {has_width = true, width = 1, has_radius = true, radius = 0},
	}); err != nil {
		return .None, err
	}
	if err := ui.end(ctx); err != nil {
		return .None, err
	}
	if err := build_right_pane(ctx, th, cfg, state); err != nil {
		return .None, err
	}
	if err := ui.end(ctx); err != nil {
		return .None, err
	}
	if err := ui.end(ctx); err != nil {
		return .None, err
	}
	return state.staged.action, nil
}

@(private, require_results)
lbl_st :: proc(size: i32 = 0, weight: i16 = 0, ink: canvas.Color = {}) -> ui.Style {
	return ui.Style{
		font_size = size,
		font_weight = weight,
		ink = ink,
		has_pad_x = true,
		pad_x = 0,
		has_pad_y = true,
		pad_y = 0,
	}
}

@(private, require_results)
hbox :: proc(ctx: ^ui.Context, id: string, gap: i32 = 8, grow: i32 = 0, align: ui.Align = .Stretch) -> ui.Error {
	return ui.row(ctx, id, {
		gap = gap,
		pad = 0,
		grow = grow,
		align = align,
		transparent = true,
	})
}

@(private, require_results)
vbox :: proc(ctx: ^ui.Context, id: string, gap: i32 = 6, grow: i32 = 0, align: ui.Align = .Stretch) -> ui.Error {
	return ui.column(ctx, id, {
		gap = gap,
		pad = 0,
		grow = grow,
		align = align,
		transparent = true,
	})
}

@(private = "file")
init_staged :: proc(state: ^Wizard_State) {
	state.staged = Wizard_Staged{
		dirty = true,
		scope = state.scope,
		desktop_shortcut = state.desktop_shortcut,
		launch_after = state.launch_after,
	}
	for i in 0 ..< state.part_count {
		state.staged.parts_sel[i] = state.parts[i].selected
	}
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

@(private = "file", require_results)
build_titlebar :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := ui.container(ctx, "setup_titlebar", {
		horizontal = true,
		gap = 8,
		pad = 6,
		bg = theme.chrome_of(th),
		style = {has_height = true, height = 40, has_pad_x = true, pad_x = 14, has_pad_y = true, pad_y = 6, has_radius = true, radius = 0},
	}); err != nil {
		return err
	}
	if len(cfg.logo.pixels) > 0 && cfg.logo.width > 0 && cfg.logo.height > 0 {
		if err := ui.image(ctx, "tb_logo", cfg.logo, {width = 18, height = 18, fit = .Contain, align = .Center}); err != nil {
			return err
		}
	} else {
		if err := ui.canvas_view(ctx, "tb_mark", {user = &state.art.tb_mark_cb, width = 18, height = 18, align = .Center}); err != nil {
			return err
		}
	}
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	tbuf: [128]u8
	title := fmt.bprintf(tbuf[:], "%s Setup", app_name)
	if err := ui.label(ctx, "tb_title", title, {align = .Center, style = lbl_st(12, 600)}); err != nil {
		return err
	}
	if len(cfg.version) > 0 {
		vbuf: [48]u8
		ver := fmt.bprintf(vbuf[:], "v%s", cfg.version)
		if err := ui.label(ctx, "tb_ver", ver, {muted = true, align = .Center, style = lbl_st(11, 400)}); err != nil {
			return err
		}
	}
	if err := ui.spacer(ctx, "setup_tb_drag", {grow = 1}); err != nil {
		return err
	}
	min_clk, merr := ui.button(ctx, "win_min", "", {
		kind = .Ghost,
		name = "Minimize",
		align = .Center,
		style = {has_width = true, width = 34, has_height = true, height = 28, has_radius = true, radius = 6},
	})
	if merr != nil {
		return merr
	}
	cls_clk, cerr := ui.button(ctx, "win_close", "", {
		kind = .Ghost,
		name = "Close",
		align = .Center,
		style = {has_width = true, width = 34, has_height = true, height = 28, has_radius = true, radius = 6},
	})
	if cerr != nil {
		return cerr
	}
	if min_clk {
		state.staged.minimize_clicked = true
	}
	if cls_clk {
		state.staged.close_clicked = true
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_sidebar :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := ui.container(ctx, "setup_sidebar", {
		horizontal = false,
		gap = 12,
		pad = 16,
		bg = theme.chrome_of(th),
		style = {has_width = true, width = 216, has_radius = true, radius = 0},
	}); err != nil {
		return err
	}
	if len(cfg.logo.pixels) > 0 && cfg.logo.width > 0 && cfg.logo.height > 0 {
		if err := ui.image(ctx, "setup_logo", cfg.logo, {width = 56, height = 56, fit = .Contain, align = .Center}); err != nil {
			return err
		}
	} else {
		hbuf: [24]u8
		hname := fmt.bprintf(hbuf[:], "hero_%d", int(state.page))
		if err := ui.canvas_view(ctx, "hero_art", {user = &state.art.hero_cb, width = 184, height = 88, name = hname}); err != nil {
			return err
		}
	}
	if err := vbox(ctx, "side_brand", 3); err != nil {
		return err
	}
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	if err := ui.label(ctx, "side_app", app_name, {style = lbl_st(15, 700)}); err != nil {
		return err
	}
	if len(cfg.subtitle) > 0 {
		if err := ui.label(ctx, "side_sub", cfg.subtitle, {muted = true, wrap = true, style = lbl_st(12, 400)}); err != nil {
			return err
		}
	}
	if len(cfg.version) > 0 {
		vbuf: [48]u8
		ver := fmt.bprintf(vbuf[:], "Version %s", cfg.version)
		if err := ui.label(ctx, "side_ver", ver, {muted = true, style = lbl_st(11, 400)}); err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := ui.separator(ctx, "side_sep"); err != nil {
		return err
	}
	if err := build_sidebar_steps(ctx, state); err != nil {
		return err
	}
	if err := ui.spacer(ctx, "side_sp", {grow = 1}); err != nil {
		return err
	}
	if err := build_sidebar_meta(ctx, cfg, state); err != nil {
		return err
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_sidebar_steps :: proc(ctx: ^ui.Context, state: ^Wizard_State) -> ui.Error {
	labels := [4]string{
		"Welcome",
		"Options",
		"Remove" if state.mode_uninstall else "Install",
		"Complete",
	}
	if err := vbox(ctx, "side_steps", 0); err != nil {
		return err
	}
	active_idx := 0
	switch state.page {
	case .Welcome:  active_idx = 0
	case .Options:  active_idx = 1
	case .Progress: active_idx = 2
	case .Error:    active_idx = 2
	case .Done:     active_idx = 3
	}
	for lbl, i in labels {
		rbuf, dbuf, lbuf, nbuf: [24]u8
		rid := fmt.bprintf(rbuf[:], "step_row_%d", i)
		did := fmt.bprintf(dbuf[:], "step_dot_%d", i)
		lid := fmt.bprintf(lbuf[:], "step_lbl_%d", i)
		dname := fmt.bprintf(nbuf[:], "s_%d_%d_%v", int(state.page), i, state.visited_options)
		if err := hbox(ctx, rid, 10); err != nil {
			return err
		}
		if err := ui.canvas_view(ctx, did, {user = &state.art.steps[i].cbs, width = 22, height = 30, name = dname, align = .Center}); err != nil {
			return err
		}
		is_cur := i == active_idx
		st := lbl_st(13, 600 if is_cur else 400)
		if err := ui.label(ctx, lid, lbl, {muted = i > active_idx, align = .Center, style = st}); err != nil {
			return err
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_sidebar_meta :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := vbox(ctx, "side_meta_box", 4); err != nil {
		return err
	}
	sz := wizard_selected_bytes(state)
	if sz > 0 {
		sbuf: [48]u8
		sz_str := fmt_compact_bytes(sbuf[:], sz)
		lbuf: [64]u8
		line := fmt.bprintf(lbuf[:], "Size: %s", sz_str)
		if err := ui.label(ctx, "side_size", line, {muted = true, style = lbl_st(11, 400)}); err != nil {
			return err
		}
	}
	if cfg.allow_scope {
		scope_line := "Scope: All users" if state.scope == .Machine else "Scope: Just me"
		if err := ui.label(ctx, "side_scope", scope_line, {muted = true, style = lbl_st(11, 400)}); err != nil {
			return err
		}
	}
	return ui.end(ctx)
}

@(private, require_results)
build_footer :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := ui.container(ctx, "setup_footer", {
		horizontal = true,
		gap = 8,
		pad = 12,
		bg = theme.surface_2_of(th),
		style = {has_height = true, height = 60, has_pad_x = true, pad_x = 20, has_pad_y = true, pad_y = 12, has_radius = true, radius = 0},
	}); err != nil {
		return err
	}
	btn_st := ui.Style{has_height = true, height = 34, has_pad_x = true, pad_x = 16, has_pad_y = true, pad_y = 6, has_radius = true, radius = 6}
	switch state.page {
	case .Welcome:
		if state.already_installed {
			rm_clk, e1 := ui.button(ctx, "btn_uninstall", "Uninstall", {kind = .Danger, align = .Center, style = btn_st})
			if e1 != nil { return e1 }
			if err := ui.spacer(ctx, "mb_sp", {grow = 1}); err != nil { return err }
			cc_clk, e3 := ui.button(ctx, "btn_cancel", "Cancel", {align = .Center, style = btn_st})
			if e3 != nil { return e3 }
			rp_clk, e2 := ui.button(ctx, "btn_repair", "Repair", {kind = .Primary, align = .Center, style = btn_st})
			if e2 != nil { return e2 }
			if rm_clk { state.staged.action = .Start_Uninstall } else if rp_clk { state.staged.action = .Start_Repair } else if cc_clk { state.staged.action = .Cancel }
		} else {
			has_custom := cfg.allow_scope || cfg.allow_folder || cfg.allow_desktop_shortcut || state.part_count > 1
			if has_custom {
				cust_clk, ce := ui.button(ctx, "btn_customize", "Customize...", {align = .Center, style = btn_st})
				if ce != nil { return ce }
				if cust_clk {
					state.staged.has_page_change = true
					state.staged.next_page = .Options
				}
			}
			if err := ui.spacer(ctx, "wb_sp", {grow = 1}); err != nil { return err }
			can_clk, qe := ui.button(ctx, "btn_cancel", "Cancel", {align = .Center, style = btn_st})
			if qe != nil { return qe }
			inst_clk, ie := ui.button(ctx, "btn_install", "Install", {kind = .Primary, align = .Center, style = btn_st})
			if ie != nil { return ie }
			if inst_clk { state.staged.action = .Start_Install } else if can_clk { state.staged.action = .Cancel }
		}
	case .Options:
		back_clk, e1 := ui.button(ctx, "btn_back", "Back", {align = .Center, style = btn_st})
		if e1 != nil { return e1 }
		if err := ui.spacer(ctx, "ob_sp", {grow = 1}); err != nil { return err }
		inst_clk, e2 := ui.button(ctx, "btn_opt_install", "Install", {kind = .Primary, align = .Center, style = btn_st})
		if e2 != nil { return e2 }
		if back_clk {
			state.staged.has_page_change = true
			state.staged.next_page = .Welcome
		} else if inst_clk {
			state.staged.action = .Start_Install
		}
	case .Progress:
		if err := ui.spacer(ctx, "pb_sp", {grow = 1}); err != nil { return err }
		cc_clk, ce := ui.button(ctx, "btn_prog_cancel", "Cancel", {align = .Center, style = btn_st})
		if ce != nil { return ce }
		if cc_clk { state.staged.action = .Cancel }
	case .Done:
		if err := ui.spacer(ctx, "db_sp", {grow = 1}); err != nil { return err }
		fin_clk, ferr := ui.button(ctx, "btn_finish", "Finish", {kind = .Primary, align = .Center, style = btn_st})
		if ferr != nil { return ferr }
		if fin_clk {
			state.staged.action = .Launch_And_Finish if (cfg.allow_launch_after && state.launch_after && !state.mode_uninstall) else .Finish
		}
	case .Error:
		if err := ui.spacer(ctx, "eb_sp", {grow = 1}); err != nil { return err }
		fin_clk, ferr := ui.button(ctx, "btn_err_close", "Close", {kind = .Primary, align = .Center, style = btn_st})
		if ferr != nil { return ferr }
		if fin_clk { state.staged.action = .Finish }
	}
	return ui.end(ctx)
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
