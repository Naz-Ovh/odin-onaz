// Right-pane page builders (Welcome, Options, Progress, Done, Error)
// for the two-column onaz:pack/setup_ui wizard.
package pack_setup_ui

import "core:fmt"
import "core:strings"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private)
build_right_pane :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) {
	vbox(ctx, 0, 1)
	ui.container(ctx, {gap = 14, pad = 24, grow = 1, bg = th.surface, style = {radius = 0}})
	switch state.page {
	case .Welcome:
		build_welcome_body(ctx, th, cfg, state)
	case .Options:
		build_options_body(ctx, cfg, state)
	case .Progress:
		build_progress_body(ctx, th, cfg, state)
	case .Done:
		build_done_body(ctx, cfg, state)
	case .Error:
		build_error_body(ctx, th, state)
	}
	ui.end(ctx)
	ui.separator(ctx)
	build_footer(ctx, th, cfg, state)
	ui.end(ctx)
}

// card_open opens the wizard's rounded card.
@(private = "file")
card_open :: proc(ctx: ^ui.Context, gap, pad: i32, border: canvas.Color = {}, loc := #caller_location) {
	ui.card(ctx, {gap = gap, pad = pad, style = {border = border, radius = 8}}, loc)
}

@(private = "file")
build_welcome_body :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) {
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	tbuf: [128]u8
	vbox(ctx, 5)
	if state.already_installed {
		ui.label(ctx, fmt.bprintf(tbuf[:], "Manage %s", app_name), {style = lbl_st(21, 700)})
		ui.label(ctx, "Choose Repair to restore application files, or Uninstall to remove it from this computer.", {muted = true, wrap = true, style = lbl_st(13, 400)})
		ui.end(ctx)
		card_open(ctx, 6, 16)
		ui.label(ctx, "Existing installation detected", {style = lbl_st(13, 600)})
		ui.label(ctx, "Your preferences and user data remain intact during repair.", {muted = true, wrap = true, style = lbl_st(12, 400)})
		ui.end(ctx)
	} else {
		ui.label(ctx, fmt.bprintf(tbuf[:], "Install %s", app_name), {style = lbl_st(21, 700)})
		note := cfg.note_text if len(cfg.note_text) > 0 else "Your settings and data stay safe across updates."
		ui.label(ctx, note, {muted = true, wrap = true, style = lbl_st(13, 400)})
		ui.end(ctx)
		build_welcome_card(ctx, th, cfg, state)
	}
	ui.spacer(ctx, {grow = 1})
}

@(private = "file")
build_welcome_card :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) {
	card_open(ctx, 10, 16)
	hbox(ctx, 8)
	ui.label(ctx, "INCLUDED COMPONENTS", {muted = true, align = .Center, style = lbl_st(11, 600)})
	ui.spacer(ctx, {grow = 1})
	if total_sz := wizard_selected_bytes(state); total_sz > 0 {
		sbuf, tbuf: [48]u8
		sz_txt := fmt.bprintf(tbuf[:], "%s total", fmt_compact_bytes(sbuf[:], total_sz))
		ui.label(ctx, sz_txt, {align = .Center, style = lbl_st(12, 600, th.accent)})
	}
	ui.end(ctx)
	for p in state.parts[:state.part_count] {
		szbuf: [24]u8
		hbox(ctx, 12)
		vbox(ctx, 2, 1)
		ui.label(ctx, p.title, {style = lbl_st(13, 600)})
		if len(p.description) > 0 {
			ui.label(ctx, p.description, {muted = true, wrap = true, style = lbl_st(12, 400)})
		}
		ui.end(ctx)
		if p.size_bytes > 0 {
			ui.label(ctx, fmt_compact_bytes(szbuf[:], p.size_bytes), {muted = true, align = .Start, style = lbl_st(12, 600)})
		}
		ui.end(ctx)
	}
	if cfg.allow_folder && state.install_dir_len > 0 {
		ui.separator(ctx)
		vbox(ctx, 3)
		ui.label(ctx, "INSTALL LOCATION", {muted = true, style = lbl_st(11, 600)})
		ui.label(ctx, wizard_dir_string(state), {ellipsis = true, max_lines = 1, style = lbl_st(12, 400)})
		ui.end(ctx)
	}
	ui.end(ctx)
}

@(private = "file")
build_options_body :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) {
	ui.label(ctx, "Customize installation", {style = lbl_st(19, 700)})
	if state.part_count > 0 {
		card_open(ctx, 6, 12)
		ui.label(ctx, "COMPONENTS", {muted = true, style = lbl_st(11, 600)})
		for &p, i in state.parts[:state.part_count] {
			id_buf: [16]u8
			lbl_buf: [160]u8
			lbl := fmt.bprintf(lbl_buf[:], "%s  -  %s", p.title, p.description) if len(p.description) > 0 else p.title
			ui.checkbox(ctx, lbl, &p.selected, {id = fmt.bprintf(id_buf[:], "part_%d", i), disabled = p.required})
		}
		ui.end(ctx)
	}
	if cfg.allow_scope {
		card_open(ctx, 6, 12)
		ui.label(ctx, "INSTALL FOR", {muted = true, style = lbl_st(11, 600)})
		hbox(ctx, 16)
		ui.radio(ctx, "Just me", &state.scope, Scope.User)
		ui.radio(ctx, "Everyone (admin)", &state.scope, Scope.Machine, {id = "rad_mach"})
		ui.end(ctx)
		ui.end(ctx)
	}
	if cfg.allow_folder {
		hbox(ctx, 8)
		// The builder is a view of the state's path buffer and length.
		dir := strings.builder_from_bytes(state.install_dir_buf[:])
		non_zero_resize(&dir.buf, len(wizard_dir_string(state)))
		if ui.text_field(ctx, &dir, {placeholder = "Install folder", grow = 1, align = .Center, style = {height = 34, radius = 6}}) {
			state.install_dir_len = strings.builder_len(dir)
		}
		if ui.button(ctx, "Browse...", {align = .Center, style = {height = 34, pad_x = 14, pad_y = 6, radius = 6}}) {
			state.staged.action = .Browse_Folder
		}
		ui.end(ctx)
	}
	if cfg.allow_desktop_shortcut {
		ui.checkbox(ctx, "Create desktop shortcut", &state.desktop_shortcut)
	}
	ui.spacer(ctx, {grow = 1})
}

@(private = "file")
build_progress_body :: proc(ctx: ^ui.Context, th: ^theme.Theme, cfg: Wizard_Config, state: ^Wizard_State) {
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	tbuf: [128]u8
	title := fmt.bprintf(tbuf[:], "Removing %s..." if state.mode_uninstall else "Installing %s...", app_name)
	ui.label(ctx, title, {style = lbl_st(19, 700)})
	hbox(ctx, 8)
	status := state.status_text if len(state.status_text) > 0 else "Preparing files..."
	ui.label(ctx, status, {muted = true, grow = 1, align = .Center, style = lbl_st(13, 400)})
	pct := i32(clamp(state.progress, 0.0, 1.0) * 100.0 + 0.5)
	pbuf, nbuf: [32]u8
	pct_str := fmt.bprintf(pbuf[:], "%d%%", pct) if state.progress > 0 else "..."
	ui.label(ctx, pct_str, {align = .Center, style = lbl_st(13, 700, th.accent)})
	ui.end(ctx)
	bar_tag := fmt.bprintf(nbuf[:], "p_%d_%d", i32(state.progress * 1000.0), i32(state.anim_phase * 60.0))
	ui.canvas_view(ctx, {user = &state.art.prog_cb, width = 390, height = 14, name = bar_tag})
	card_open(ctx, 7, 16)
	stages := [4]string{
		"Checking installation" if state.mode_uninstall else "Preparing installation",
		"Removing application files" if state.mode_uninstall else "Extracting application files",
		"Cleaning shortcuts" if state.mode_uninstall else "Creating shortcuts",
		"Finalizing removal" if state.mode_uninstall else "Finalizing setup",
	}
	thresh := [4]f32{0.05, 0.25, 0.68, 0.90}
	for s, i in stages {
		cbuf: [96]u8
		line := fmt.bprintf(cbuf[:], "%s  %s", "[done]" if state.progress >= thresh[i] else "[...]", s)
		ui.label(ctx, line, {muted = state.progress < thresh[i], style = lbl_st(12, 400)})
	}
	ui.end(ctx)
	ui.spacer(ctx, {grow = 1})
}

@(private = "file")
build_done_body :: proc(ctx: ^ui.Context, cfg: Wizard_Config, state: ^Wizard_State) {
	app_name := cfg.app_name if len(cfg.app_name) > 0 else "Application"
	hbox(ctx, 14)
	ui.canvas_view(ctx, {user = &state.art.badge_cb, width = 46, height = 46, name = "badge_done", align = .Center})
	vbox(ctx, 3, 1, .Center)
	tbuf: [128]u8
	head := fmt.bprintf(tbuf[:], "%s was removed" if state.mode_uninstall else "%s is ready", app_name)
	ui.label(ctx, head, {style = lbl_st(19, 700)})
	sub := "All application files and shortcuts were cleaned up." if state.mode_uninstall else "Installation completed successfully."
	ui.label(ctx, sub, {muted = true, wrap = true, style = lbl_st(13, 400)})
	ui.end(ctx)
	ui.end(ctx)

	card_open(ctx, 8, 16)
	if state.mode_uninstall {
		ui.label(ctx, "Thank you for trying the application.", {muted = true, style = lbl_st(12, 400)})
	} else {
		card_head := cfg.done_steps_heading if len(cfg.done_steps_heading) > 0 else "Next steps"
		ui.label(ctx, card_head, {style = lbl_st(13, 600)})
		for s in cfg.done_steps {
			ui.label(ctx, s, {muted = true, wrap = true, style = lbl_st(12, 400)})
		}
		if len(cfg.done_folder_button) > 0 && ui.button(ctx, cfg.done_folder_button, {id = "btn_done_dir", style = {height = 32, pad_x = 14, pad_y = 6, radius = 6}}) {
			state.staged.action = .Open_Done_Folder
		}
	}
	ui.end(ctx)
	if cfg.allow_launch_after && !state.mode_uninstall {
		ui.checkbox(ctx, "Launch application now", &state.launch_after)
	}
	ui.spacer(ctx, {grow = 1})
}

@(private = "file")
build_error_body :: proc(ctx: ^ui.Context, th: ^theme.Theme, state: ^Wizard_State) {
	hbox(ctx, 14)
	ui.canvas_view(ctx, {user = &state.art.badge_cb, width = 46, height = 46, name = "badge_err", align = .Center})
	vbox(ctx, 3, 1, .Center)
	title := state.error_title if len(state.error_title) > 0 else "Setup failed"
	ui.label(ctx, title, {style = lbl_st(18, 700)})
	ui.label(ctx, "No permanent changes remain on your system.", {muted = true, wrap = true, style = lbl_st(13, 400)})
	ui.end(ctx)
	ui.end(ctx)
	card_open(ctx, 8, 16, th.danger_border)
	detail := state.error_detail if len(state.error_detail) > 0 else "An unexpected error occurred during setup."
	ui.label(ctx, detail, {wrap = true, style = lbl_st(13, 400)})
	ui.end(ctx)
	ui.spacer(ctx, {grow = 1})
}
