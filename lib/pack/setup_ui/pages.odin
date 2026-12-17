// Right-pane page builders (Welcome, Options, Progress, Done, Error)
// for the two-column onaz:pack/setup_ui wizard.
package pack_setup_ui

import "core:fmt"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private, require_results)
build_right_pane :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := vbox(ctx, "setup_right", 0, 1); err != nil {
		return err
	}
	if err := ui.container(ctx, "setup_body", {
		horizontal = false,
		gap = 14,
		pad = 24,
		grow = 1,
		bg = th.surface,
		style = {has_radius = true, radius = 0},
	}); err != nil {
		return err
	}
	switch state.page {
	case .Welcome:
		if err := build_welcome_body(ctx, th, cfg, state); err != nil {
			return err
		}
	case .Options:
		if err := build_options_body(ctx, cfg, state); err != nil {
			return err
		}
	case .Progress:
		if err := build_progress_body(ctx, th, cfg, state); err != nil {
			return err
		}
	case .Done:
		if err := build_done_body(ctx, cfg, state); err != nil {
			return err
		}
	case .Error:
		if err := build_error_body(ctx, th, state); err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := ui.separator(ctx, "foot_sep"); err != nil {
		return err
	}
	if err := build_footer(ctx, th, cfg, state); err != nil {
		return err
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_welcome_body :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	tbuf: [128]u8
	if state.already_installed {
		if err := vbox(ctx, "wel_top", 5); err != nil {
			return err
		}
		heading := fmt.bprintf(tbuf[:], "Manage %s", app_name)
		if err := ui.label(ctx, "wel_title", heading, {style = lbl_st(21, 700)}); err != nil {
			return err
		}
		if err := ui.label(ctx, "maint_p", "Choose Repair to restore application files, or Uninstall to remove it from this computer.", {muted = true, wrap = true, style = lbl_st(13, 400)}); err != nil {
			return err
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
		if err := ui.card(ctx, "maint_card", {gap = 6, pad = 16, style = {has_radius = true, radius = 8}}); err != nil {
			return err
		}
		if err := ui.label(ctx, "maint_h", "Existing installation detected", {style = lbl_st(13, 600)}); err != nil {
			return err
		}
		if err := ui.label(ctx, "maint_desc", "Your preferences and user data remain intact during repair.", {muted = true, wrap = true, style = lbl_st(12, 400)}); err != nil {
			return err
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
		return ui.spacer(ctx, "wel_sp", {grow = 1})
	}

	if err := vbox(ctx, "wel_top", 5); err != nil {
		return err
	}
	heading := fmt.bprintf(tbuf[:], "Install %s", app_name)
	if err := ui.label(ctx, "wel_title", heading, {style = lbl_st(21, 700)}); err != nil {
		return err
	}
	note := cfg.note_text if len(cfg.note_text) > 0 else "Your settings and data stay safe across updates."
	if err := ui.label(ctx, "wel_note", note, {muted = true, wrap = true, style = lbl_st(13, 400)}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := build_welcome_card(ctx, th, cfg, state); err != nil {
		return err
	}
	return ui.spacer(ctx, "wel_sp", {grow = 1})
}

@(private = "file", require_results)
build_welcome_card :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := ui.card(ctx, "wel_card", {gap = 10, pad = 16, style = {has_radius = true, radius = 8}}); err != nil {
		return err
	}
	if err := hbox(ctx, "wel_hdr_row", 8); err != nil {
		return err
	}
	if err := ui.label(ctx, "wel_comp_lbl", "INCLUDED COMPONENTS", {muted = true, align = .Center, style = lbl_st(11, 600)}); err != nil {
		return err
	}
	if err := ui.spacer(ctx, "wel_comp_sp", {grow = 1}); err != nil {
		return err
	}
	total_sz := wizard_selected_bytes(state)
	if total_sz > 0 {
		sbuf, tbuf: [48]u8
		sz_txt := fmt.bprintf(tbuf[:], "%s total", fmt_compact_bytes(sbuf[:], total_sz))
		if err := ui.label(ctx, "wel_size", sz_txt, {align = .Center, style = lbl_st(12, 600, th.accent)}); err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	for i in 0 ..< state.part_count {
		p := state.parts[i]
		rbuf, cbuf, nbuf, dbuf, sbuf, szbuf: [24]u8
		if err := hbox(ctx, fmt.bprintf(rbuf[:], "wpart_%d", i), 12); err != nil {
			return err
		}
		if err := vbox(ctx, fmt.bprintf(cbuf[:], "wp_col_%d", i), 2, 1); err != nil {
			return err
		}
		if err := ui.label(ctx, fmt.bprintf(nbuf[:], "wp_t_%d", i), p.title, {style = lbl_st(13, 600)}); err != nil {
			return err
		}
		if len(p.description) > 0 {
			if err := ui.label(ctx, fmt.bprintf(dbuf[:], "wp_d_%d", i), p.description, {muted = true, wrap = true, style = lbl_st(12, 400)}); err != nil {
				return err
			}
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
		if p.size_bytes > 0 {
			if err := ui.label(ctx, fmt.bprintf(sbuf[:], "wp_s_%d", i), fmt_compact_bytes(szbuf[:], p.size_bytes), {muted = true, align = .Start, style = lbl_st(12, 600)}); err != nil {
				return err
			}
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
	}
	if cfg.allow_folder && state.install_dir_len > 0 {
		if err := ui.separator(ctx, "wel_dir_sep"); err != nil {
			return err
		}
		if err := vbox(ctx, "wel_dir_box", 3); err != nil {
			return err
		}
		if err := ui.label(ctx, "wel_dir_k", "INSTALL LOCATION", {muted = true, style = lbl_st(11, 600)}); err != nil {
			return err
		}
		if err := ui.label(ctx, "wel_dir_v", wizard_dir_string(state), {ellipsis = true, max_lines = 1, style = lbl_st(12, 400)}); err != nil {
			return err
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_options_body :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := ui.label(ctx, "opt_title", "Customize installation", {style = lbl_st(19, 700)}); err != nil {
		return err
	}
	if state.part_count > 0 {
		if err := ui.card(ctx, "parts_card", {gap = 6, pad = 12, style = {has_radius = true, radius = 8}}); err != nil {
			return err
		}
		if err := ui.label(ctx, "parts_lbl", "COMPONENTS", {muted = true, style = lbl_st(11, 600)}); err != nil {
			return err
		}
		for i in 0 ..< state.part_count {
			p := state.parts[i]
			cid_buf: [16]u8
			cid := fmt.bprintf(cid_buf[:], "part_%d", i)
			lbl_buf: [160]u8
			lbl := fmt.bprintf(lbl_buf[:], "%s  -  %s", p.title, p.description) if len(p.description) > 0 else p.title
			next_val, cerr := ui.checkbox(ctx, cid, lbl, p.selected, {disabled = p.required})
			if cerr != nil {
				return cerr
			}
			state.staged.parts_sel[i] = next_val
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
	}
	if cfg.allow_scope {
		if err := ui.card(ctx, "scope_card", {gap = 6, pad = 12, style = {has_radius = true, radius = 8}}); err != nil {
			return err
		}
		if err := ui.label(ctx, "scope_lbl", "INSTALL FOR", {muted = true, style = lbl_st(11, 600)}); err != nil {
			return err
		}
		if err := hbox(ctx, "scope_row", 16); err != nil {
			return err
		}
		u_sel, uerr := ui.radio(ctx, "rad_user", "Just me", state.scope == .User)
		if uerr != nil {
			return uerr
		}
		m_sel, merr := ui.radio(ctx, "rad_mach", "Everyone (admin)", state.scope == .Machine)
		if merr != nil {
			return merr
		}
		if m_sel && state.scope != .Machine {
			state.staged.scope = .Machine
		} else if u_sel && state.scope != .User {
			state.staged.scope = .User
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
	}
	if cfg.allow_folder {
		if err := hbox(ctx, "dir_row", 8); err != nil {
			return err
		}
		tf_res, terr := ui.text_field(ctx, "dir_field", wizard_dir_string(state), {
			placeholder = "Install folder",
			grow = 1,
			align = .Center,
			style = {has_height = true, height = 34, has_radius = true, radius = 6},
		})
		if terr != nil {
			return terr
		}
		if tf_res.changed {
			n := min(len(tf_res.value), len(state.staged.dir_buf))
			copy(state.staged.dir_buf[:n], tf_res.value[:n])
			state.staged.dir_len = n
			state.staged.dir_changed = true
		}
		br_clk, berr := ui.button(ctx, "btn_browse", "Browse...", {
			align = .Center,
			style = {has_height = true, height = 34, has_pad_x = true, pad_x = 14, has_pad_y = true, pad_y = 6, has_radius = true, radius = 6},
		})
		if berr != nil {
			return berr
		}
		if br_clk {
			state.staged.action = .Browse_Folder
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
	}
	if cfg.allow_desktop_shortcut {
		dk, derr := ui.checkbox(ctx, "chk_desktop", "Create desktop shortcut", state.desktop_shortcut)
		if derr != nil {
			return derr
		}
		state.staged.desktop_shortcut = dk
	}
	return ui.spacer(ctx, "opt_sp", {grow = 1})
}

@(private = "file", require_results)
build_progress_body :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	tbuf: [128]u8
	title := fmt.bprintf(tbuf[:], "Removing %s..." if state.mode_uninstall else "Installing %s...", app_name)
	if err := ui.label(ctx, "prog_title", title, {style = lbl_st(19, 700)}); err != nil {
		return err
	}
	if err := hbox(ctx, "prog_meta", 8); err != nil {
		return err
	}
	status := state.status_text if len(state.status_text) > 0 else "Preparing files..."
	if err := ui.label(ctx, "prog_status", status, {muted = true, grow = 1, align = .Center, style = lbl_st(13, 400)}); err != nil {
		return err
	}
	pct := i32(clamp(state.progress, 0.0, 1.0) * 100.0 + 0.5)
	pbuf, nbuf: [32]u8
	pct_str := fmt.bprintf(pbuf[:], "%d%%", pct) if state.progress > 0 else "..."
	if err := ui.label(ctx, "prog_pct", pct_str, {align = .Center, style = lbl_st(13, 700, th.accent)}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	bar_tag := fmt.bprintf(nbuf[:], "p_%d_%d", i32(state.progress * 1000.0), i32(state.anim_phase * 60.0))
	if err := ui.canvas_view(ctx, "prog_bar", {user = &state.art.prog_cb, width = 390, height = 14, name = bar_tag}); err != nil {
		return err
	}
	if err := ui.card(ctx, "prog_card", {gap = 7, pad = 16, style = {has_radius = true, radius = 8}}); err != nil {
		return err
	}
	stages := [4]string{
		"Checking installation" if state.mode_uninstall else "Preparing installation",
		"Removing application files" if state.mode_uninstall else "Extracting application files",
		"Cleaning shortcuts" if state.mode_uninstall else "Creating shortcuts",
		"Finalizing removal" if state.mode_uninstall else "Finalizing setup",
	}
	thresh := [4]f32{0.05, 0.25, 0.68, 0.90}
	for s, i in stages {
		marker := "[done]" if state.progress >= thresh[i] else "[...]"
		lbuf, cbuf: [96]u8
		lid := fmt.bprintf(lbuf[:], "p_st_%d", i)
		line := fmt.bprintf(cbuf[:], "%s  %s", marker, s)
		if err := ui.label(ctx, lid, line, {muted = state.progress < thresh[i], style = lbl_st(12, 400)}); err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	return ui.spacer(ctx, "prog_sp", {grow = 1})
}

@(private = "file", require_results)
build_done_body :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	if err := hbox(ctx, "done_hdr", 14); err != nil {
		return err
	}
	if err := ui.canvas_view(ctx, "done_badge", {user = &state.art.badge_cb, width = 46, height = 46, name = "badge_done", align = .Center}); err != nil {
		return err
	}
	if err := vbox(ctx, "done_htxt", 3, 1, .Center); err != nil {
		return err
	}
	tbuf: [128]u8
	head := fmt.bprintf(tbuf[:], "%s was removed" if state.mode_uninstall else "%s is ready", app_name)
	if err := ui.label(ctx, "done_title", head, {style = lbl_st(19, 700)}); err != nil {
		return err
	}
	sub := "All application files and shortcuts were cleaned up." if state.mode_uninstall else "Installation completed successfully."
	if err := ui.label(ctx, "done_sub", sub, {muted = true, wrap = true, style = lbl_st(13, 400)}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}

	if err := ui.card(ctx, "done_card", {gap = 8, pad = 16, style = {has_radius = true, radius = 8}}); err != nil {
		return err
	}
	if state.mode_uninstall {
		if err := ui.label(ctx, "done_rm", "Thank you for trying the application.", {muted = true, style = lbl_st(12, 400)}); err != nil {
			return err
		}
	} else {
		card_head := cfg.done_steps_heading if len(cfg.done_steps_heading) > 0 else "Next steps"
		if err := ui.label(ctx, "done_head", card_head, {style = lbl_st(13, 600)}); err != nil {
			return err
		}
		for s, idx in cfg.done_steps {
			sid_buf: [16]u8
			sid := fmt.bprintf(sid_buf[:], "dstep_%d", idx)
			if err := ui.label(ctx, sid, s, {muted = true, wrap = true, style = lbl_st(12, 400)}); err != nil {
				return err
			}
		}
		if len(cfg.done_folder_button) > 0 {
			open_clk, oerr := ui.button(ctx, "btn_done_dir", cfg.done_folder_button, {
				style = {has_height = true, height = 32, has_pad_x = true, pad_x = 14, has_pad_y = true, pad_y = 6, has_radius = true, radius = 6},
			})
			if oerr != nil {
				return oerr
			}
			if open_clk {
				state.staged.action = .Open_Done_Folder
			}
		}
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if cfg.allow_launch_after && !state.mode_uninstall {
		la, lerr := ui.checkbox(ctx, "chk_launch", "Launch application now", state.launch_after)
		if lerr != nil {
			return lerr
		}
		state.staged.launch_after = la
	}
	return ui.spacer(ctx, "done_sp", {grow = 1})
}

@(private = "file", require_results)
build_error_body :: proc(ctx: ^ui.Context, th: ^theme.Theme, state: ^Wizard_State) -> ui.Error {
	if err := hbox(ctx, "err_hdr", 14); err != nil {
		return err
	}
	if err := ui.canvas_view(ctx, "err_badge", {user = &state.art.badge_cb, width = 46, height = 46, name = "badge_err", align = .Center}); err != nil {
		return err
	}
	if err := vbox(ctx, "err_htxt", 3, 1, .Center); err != nil {
		return err
	}
	title := state.error_title if len(state.error_title) > 0 else "Setup failed"
	if err := ui.label(ctx, "err_title", title, {style = lbl_st(18, 700)}); err != nil {
		return err
	}
	if err := ui.label(ctx, "err_sub", "No permanent changes remain on your system.", {muted = true, wrap = true, style = lbl_st(13, 400)}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := ui.card(ctx, "err_card", {gap = 8, pad = 16, style = {border = th.danger_border, has_radius = true, radius = 8}}); err != nil {
		return err
	}
	detail := state.error_detail if len(state.error_detail) > 0 else "An unexpected error occurred during setup."
	if err := ui.label(ctx, "err_detail", detail, {wrap = true, style = lbl_st(13, 400)}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	return ui.spacer(ctx, "err_sp", {grow = 1})
}
