// Immediate-style widget tree for the reusable installer wizard.
// Zero heap allocations per frame; works inside run_window or any custom
// onaz:ui host. Call wizard_commit(state) when ui.frame_end commits.
package pack_setup_ui

import "core:fmt"
import ui "onaz:ui"

// wizard_build emits one frame of the setup wizard and stages edits/actions.
@(require_results)
wizard_build :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> (Wizard_Action, ui.Error) {
	if ctx == nil || state == nil {
		return .None, ui.Ui_Error.Bad_Input
	}
	init_staged(state)

	if err := ui.column(ctx, "setup_root", {gap = 12, pad = 20, grow = 1}); err != nil {
		return .None, err
	}
	if err := build_header(ctx, cfg); err != nil {
		return .None, err
	}
	if err := ui.separator(ctx, "hdr_sep"); err != nil {
		return .None, err
	}

	switch state.page {
	case .Welcome:
		if err := build_welcome(ctx, cfg, state); err != nil {
			return .None, err
		}
	case .Options:
		if err := build_options(ctx, cfg, state); err != nil {
			return .None, err
		}
	case .Progress:
		if err := build_progress(ctx, cfg, state); err != nil {
			return .None, err
		}
	case .Done:
		if err := build_done(ctx, cfg, state); err != nil {
			return .None, err
		}
	case .Error:
		if err := build_error(ctx, cfg, state); err != nil {
			return .None, err
		}
	}

	if err := ui.end(ctx); err != nil {
		return .None, err
	}
	return state.staged.action, nil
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

@(private = "file", require_results)
build_header :: proc(ctx: ^ui.Context, cfg: Wizard_Config) -> ui.Error {
	if err := ui.row(ctx, "setup_hdr", {gap = 12, pad = 0, align = .Center}); err != nil {
		return err
	}
	if len(cfg.logo.pixels) > 0 && cfg.logo.width > 0 && cfg.logo.height > 0 {
		if err := ui.image(ctx, "setup_logo", cfg.logo, {width = 40, height = 40, fit = .Contain}); err != nil {
			return err
		}
	}
	if err := ui.column(ctx, "setup_hdr_txt", {gap = 2, pad = 0, grow = 1}); err != nil {
		return err
	}
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	if err := ui.label(ctx, "hdr_title", app_name, {style = {font_size = 18, font_weight = 600}}); err != nil {
		return err
	}
	ver_buf: [128]u8
	sub := cfg.subtitle if len(cfg.subtitle) > 0 else "Setup Wizard"
	line := fmt.bprintf(ver_buf[:], "Version %s  -  %s", cfg.version, sub) if len(cfg.version) > 0 else sub
	if err := ui.label(ctx, "hdr_sub", line, {muted = true}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_welcome :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if state.already_installed {
		if err := ui.card(ctx, "maint_card", {gap = 8, pad = 12}); err != nil {
			return err
		}
		if err := ui.label(ctx, "maint_h", "This application is already installed.", {style = {font_weight = 600}}); err != nil {
			return err
		}
		if err := ui.label(ctx, "maint_p", "Choose Repair to restore files, or Uninstall to remove the program.", {muted = true, wrap = true}); err != nil {
			return err
		}
		if err := ui.end(ctx); err != nil {
			return err
		}
		if err := ui.spacer(ctx, "wel_sp", {grow = 1}); err != nil {
			return err
		}
		if err := ui.row(ctx, "maint_btns", {gap = 8, pad = 0}); err != nil {
			return err
		}
		if err := ui.spacer(ctx, "mb_sp", {grow = 1}); err != nil {
			return err
		}
		rm_clk, e1 := ui.button(ctx, "btn_uninstall", "Uninstall", {kind = .Danger})
		if e1 != nil { return e1 }
		rp_clk, e2 := ui.button(ctx, "btn_repair", "Repair", {kind = .Primary})
		if e2 != nil { return e2 }
		cc_clk, e3 := ui.button(ctx, "btn_cancel", "Cancel")
		if e3 != nil { return e3 }
		if rm_clk { state.staged.action = .Start_Uninstall } else if rp_clk { state.staged.action = .Start_Repair } else if cc_clk { state.staged.action = .Cancel }
		return ui.end(ctx)
	}

	if err := ui.card(ctx, "wel_card", {gap = 8, pad = 12}); err != nil {
		return err
	}
	if err := ui.label(ctx, "wel_h", "Ready to install", {style = {font_weight = 600}}); err != nil {
		return err
	}
	note := cfg.note_text if len(cfg.note_text) > 0 else "Your settings and data stay safe across updates."
	if err := ui.label(ctx, "wel_note", note, {muted = true, wrap = true}); err != nil {
		return err
	}
	size_bytes := wizard_selected_bytes(state)
	if size_bytes > 0 {
		sbuf: [64]u8
		sz_txt := fmt_human_bytes(sbuf[:], size_bytes)
		if err := ui.label(ctx, "wel_size", sz_txt, {muted = true}); err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil {
		return err
	}

	if err := ui.spacer(ctx, "wel_sp", {grow = 1}); err != nil {
		return err
	}
	if err := ui.row(ctx, "wel_btns", {gap = 8, pad = 0}); err != nil {
		return err
	}
	has_custom := cfg.allow_scope || cfg.allow_folder || cfg.allow_desktop_shortcut || state.part_count > 1
	if has_custom {
		cust_clk, ce := ui.button(ctx, "btn_customize", "Customize...")
		if ce != nil { return ce }
		if cust_clk {
			state.staged.has_page_change = true
			state.staged.next_page = .Options
		}
	}
	if err := ui.spacer(ctx, "wb_sp", {grow = 1}); err != nil {
		return err
	}
	inst_clk, ie := ui.button(ctx, "btn_install", "Install", {kind = .Primary})
	if ie != nil { return ie }
	can_clk, qe := ui.button(ctx, "btn_cancel", "Cancel")
	if qe != nil { return qe }
	if inst_clk { state.staged.action = .Start_Install } else if can_clk { state.staged.action = .Cancel }
	return ui.end(ctx)
}

@(private = "file", require_results)
build_options :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := ui.column(ctx, "opts_body", {gap = 10, pad = 0, grow = 1}); err != nil {
		return err
	}
	if state.part_count > 0 {
		if err := ui.card(ctx, "parts_card", {gap = 6, pad = 10}); err != nil {
			return err
		}
		if err := ui.label(ctx, "parts_lbl", "What to install", {style = {font_weight = 600}}); err != nil {
			return err
		}
		for i in 0 ..< state.part_count {
			p := state.parts[i]
			cid_buf: [16]u8
			cid := fmt.bprintf(cid_buf[:], "part_%d", i)
			lbl_buf: [160]u8
			lbl := fmt.bprintf(lbl_buf[:], "%s  -  %s", p.title, p.description) if len(p.description) > 0 else p.title
			next_val, cerr := ui.checkbox(ctx, cid, lbl, p.selected, {disabled = p.required})
			if cerr != nil { return cerr }
			state.staged.parts_sel[i] = next_val
		}
		if err := ui.end(ctx); err != nil { return err }
	}
	if cfg.allow_scope {
		if err := ui.card(ctx, "scope_card", {gap = 6, pad = 10}); err != nil {
			return err
		}
		if err := ui.label(ctx, "scope_lbl", "Install for", {style = {font_weight = 600}}); err != nil {
			return err
		}
		u_sel, uerr := ui.radio(ctx, "rad_user", "Just me (current user)", state.scope == .User)
		if uerr != nil { return uerr }
		m_sel, merr := ui.radio(ctx, "rad_mach", "Everyone on this computer (administrator)", state.scope == .Machine)
		if merr != nil { return merr }
		if m_sel && state.scope != .Machine {
			state.staged.scope = .Machine
		} else if u_sel && state.scope != .User {
			state.staged.scope = .User
		}
		if err := ui.end(ctx); err != nil { return err }
	}
	if cfg.allow_folder {
		if err := ui.row(ctx, "dir_row", {gap = 8, pad = 0, align = .Center}); err != nil {
			return err
		}
		tf_res, terr := ui.text_field(ctx, "dir_field", wizard_dir_string(state), {placeholder = "Install location", grow = 1})
		if terr != nil { return terr }
		if tf_res.changed {
			n := min(len(tf_res.value), len(state.staged.dir_buf))
			copy(state.staged.dir_buf[:n], tf_res.value[:n])
			state.staged.dir_len = n
			state.staged.dir_changed = true
		}
		br_clk, berr := ui.button(ctx, "btn_browse", "Browse...")
		if berr != nil { return berr }
		if br_clk { state.staged.action = .Browse_Folder }
		if err := ui.end(ctx); err != nil { return err }
	}
	if cfg.allow_desktop_shortcut {
		dk, derr := ui.checkbox(ctx, "chk_desktop", "Create a desktop shortcut", state.desktop_shortcut)
		if derr != nil { return derr }
		state.staged.desktop_shortcut = dk
	}
	if err := ui.spacer(ctx, "opt_sp", {grow = 1}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}

	if err := ui.row(ctx, "opts_btns", {gap = 8, pad = 0}); err != nil {
		return err
	}
	back_clk, e1 := ui.button(ctx, "btn_back", "Back")
	if e1 != nil { return e1 }
	if err := ui.spacer(ctx, "ob_sp", {grow = 1}); err != nil { return err }
	inst_clk, e2 := ui.button(ctx, "btn_opt_install", "Install", {kind = .Primary})
	if e2 != nil { return e2 }
	if back_clk {
		state.staged.has_page_change = true
		state.staged.next_page = .Welcome
	} else if inst_clk {
		state.staged.action = .Start_Install
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_progress :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	_ = cfg
	if err := ui.card(ctx, "prog_card", {gap = 10, pad = 16}); err != nil {
		return err
	}
	title := "Removing application..." if state.mode_uninstall else "Installing application..."
	if err := ui.label(ctx, "prog_title", title, {style = {font_weight = 600}}); err != nil {
		return err
	}
	status := state.status_text if len(state.status_text) > 0 else "Preparing files..."
	if err := ui.label(ctx, "prog_status", status, {muted = true}); err != nil {
		return err
	}
	if err := ui.progress(ctx, "prog_bar", state.progress, {thickness = 8, indeterminate = state.progress <= 0}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := ui.spacer(ctx, "prog_sp", {grow = 1}); err != nil {
		return err
	}
	if err := ui.row(ctx, "prog_btns", {gap = 8, pad = 0}); err != nil {
		return err
	}
	if err := ui.spacer(ctx, "pb_sp", {grow = 1}); err != nil {
		return err
	}
	cc_clk, ce := ui.button(ctx, "btn_prog_cancel", "Cancel")
	if ce != nil { return ce }
	if cc_clk { state.staged.action = .Cancel }
	return ui.end(ctx)
}

@(private = "file", require_results)
build_done :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	if err := ui.card(ctx, "done_card", {gap = 8, pad = 12}); err != nil {
		return err
	}
	if state.mode_uninstall {
		if err := ui.label(ctx, "done_rm", "Application was removed.", {style = {font_weight = 600}}); err != nil {
			return err
		}
	} else {
		head := cfg.done_steps_heading if len(cfg.done_steps_heading) > 0 else "Installation complete"
		if err := ui.label(ctx, "done_head", head, {style = {font_weight = 600}}); err != nil {
			return err
		}
		for s, idx in cfg.done_steps {
			sid_buf: [16]u8
			sid := fmt.bprintf(sid_buf[:], "dstep_%d", idx)
			if err := ui.label(ctx, sid, s, {muted = true, wrap = true}); err != nil {
				return err
			}
		}
		if len(cfg.done_folder_button) > 0 {
			open_clk, oerr := ui.button(ctx, "btn_done_dir", cfg.done_folder_button)
			if oerr != nil { return oerr }
			if open_clk { state.staged.action = .Open_Done_Folder }
		}
	}
	if err := ui.end(ctx); err != nil {
		return err
	}

	if cfg.allow_launch_after && !state.mode_uninstall {
		la, lerr := ui.checkbox(ctx, "chk_launch", "Launch application now", state.launch_after)
		if lerr != nil { return lerr }
		state.staged.launch_after = la
	}
	if err := ui.spacer(ctx, "done_sp", {grow = 1}); err != nil {
		return err
	}
	if err := ui.row(ctx, "done_btns", {gap = 8, pad = 0}); err != nil {
		return err
	}
	if err := ui.spacer(ctx, "db_sp", {grow = 1}); err != nil {
		return err
	}
	fin_clk, ferr := ui.button(ctx, "btn_finish", "Finish", {kind = .Primary})
	if ferr != nil { return ferr }
	if fin_clk {
		state.staged.action = .Launch_And_Finish if (cfg.allow_launch_after && state.launch_after && !state.mode_uninstall) else .Finish
	}
	return ui.end(ctx)
}

@(private = "file", require_results)
build_error :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) -> ui.Error {
	_ = cfg
	if err := ui.card(ctx, "err_card", {gap = 8, pad = 14}); err != nil {
		return err
	}
	title := state.error_title if len(state.error_title) > 0 else "Setup failed"
	if err := ui.label(ctx, "err_title", title, {style = {font_weight = 600}}); err != nil {
		return err
	}
	detail := state.error_detail if len(state.error_detail) > 0 else "An unexpected error occurred during setup."
	if err := ui.label(ctx, "err_detail", detail, {muted = true, wrap = true}); err != nil {
		return err
	}
	if err := ui.end(ctx); err != nil {
		return err
	}
	if err := ui.spacer(ctx, "err_sp", {grow = 1}); err != nil {
		return err
	}
	if err := ui.row(ctx, "err_btns", {gap = 8, pad = 0}); err != nil {
		return err
	}
	if err := ui.spacer(ctx, "eb_sp", {grow = 1}); err != nil {
		return err
	}
	fin_clk, ferr := ui.button(ctx, "btn_err_close", "Close", {kind = .Primary})
	if ferr != nil { return ferr }
	if fin_clk { state.staged.action = .Finish }
	return ui.end(ctx)
}

@(private = "file")
fmt_human_bytes :: proc(buf: []u8, n: u64) -> string {
	if n >= 1024 * 1024 {
		mb := f64(n) / (1024.0 * 1024.0)
		return fmt.bprintf(buf, "Space required: %.1f MB", mb)
	}
	if n >= 1024 {
		kb := n / 1024
		return fmt.bprintf(buf, "Space required: %d KB", kb)
	}
	return fmt.bprintf(buf, "Space required: %d bytes", n)
}
