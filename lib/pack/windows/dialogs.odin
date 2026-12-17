// Built-in native Windows Installer setup dialogs (Welcome,
// Maintenance, Progress, Exit, UserExit, FatalError, Cancel, Error).
// All wording and optional done steps are driven by App_Info and Windows_Options.
package pack_windows

import "core:fmt"
import "core:strings"
import pack "onaz:pack/core"

UI_VISIBLE :: i32(1)
UI_ENABLED :: i32(2)
UI_TRANSPARENT :: i32(0x1_0000)
UI_NO_PREFIX :: i32(0x2_0000)
UI_FIXED_SIZE :: i32(0x10_0000)
UI_ICON_32 :: i32(0x40_0000)
UI_SHIELD :: i32(0x80_0000)
UI_PROGRESS95 :: i32(0x1_0000)
UI_LABEL :: UI_VISIBLE | UI_TRANSPARENT | UI_NO_PREFIX
UI_ACTIVE :: UI_VISIBLE | UI_ENABLED
UI_MODAL :: i32(1 | 2)
UI_ERROR_DLG :: i32(0x1_0000)

DLG_W :: i32(370)
DLG_H :: i32(270)
DLG_BTN_Y :: i32(243)
COND_REMOVING :: "REMOVE = \"ALL\""
COND_NOT_REMOVING :: "NOT (REMOVE = \"ALL\")"

@(require_results)
populate_dialogs :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options, items: []Prepared_File) -> pack.Error {
	dlg_styles(t) or_return
	dlg_welcome(t, info, opts) or_return
	dlg_maintenance(t) or_return
	dlg_progress(t) or_return
	dlg_done(t, info, opts, items) or_return
	dlg_ended(t, info, opts) or_return
	dlg_cancel(t) or_return
	return dlg_error(t, info)
}

@(private = "file", require_results)
dlg_styles :: proc(t: []Msi_Table) -> pack.Error {
	Row :: struct {
		name:  string,
		size:  i32,
		color: i32,
		bits:  i32,
	}
	styles := [4]Row{
		{"UiText", 9, -1, 0},
		{"UiBold", 9, -1, 1},
		{"UiTitle", 13, -1, 1},
		{"UiMuted", 9, 0x0066_6666, 0},
	}
	for s in styles {
		c := msi_i(s.color) if s.color >= 0 else msi_null()
		b := msi_i(s.bits) if s.bits > 0 else msi_null()
		add_row(t, "TextStyle", msi_s(s.name), msi_s("Segoe UI"), msi_i(s.size), c, b) or_return
	}
	return .None
}

@(private = "file")
dlg_row :: proc(t: []Msi_Table, name: string, w, h, attr: i32, first, def, cancel: string) {
	_ = add_row(
		t, "Dialog", msi_s(name), msi_i(50), msi_i(50), msi_i(w), msi_i(h), msi_i(attr),
		msi_s("[ProductName] Setup"), msi_s(first),
		msi_s(def) if len(def) > 0 else msi_null(),
		msi_s(cancel) if len(cancel) > 0 else msi_null(),
	)
}

@(private = "file")
dlg_ctrl :: proc(t: []Msi_Table, dlg, name, kind: string, x, y, w, h, attr: i32, prop, text, next: string) {
	_ = add_row(
		t, "Control", msi_s(dlg), msi_s(name), msi_s(kind),
		msi_i(x), msi_i(y), msi_i(w), msi_i(h), msi_i(attr),
		msi_s(prop) if len(prop) > 0 else msi_null(),
		msi_s(text) if len(text) > 0 else msi_null(),
		msi_s(next) if len(next) > 0 else msi_null(),
		msi_null(),
	)
}

@(private = "file")
dlg_text :: proc(t: []Msi_Table, dlg, name: string, x, y, w, h: i32, text: string) {
	dlg_ctrl(t, dlg, name, "Text", x, y, w, h, UI_LABEL, "", text, "")
}

@(private = "file")
dlg_btn :: proc(t: []Msi_Table, dlg, name: string, x, y, w, h: i32, text, next: string) {
	dlg_ctrl(t, dlg, name, "PushButton", x, y, w, h, UI_ACTIVE, "", text, next)
}

@(private = "file")
dlg_evt :: proc(t: []Msi_Table, dlg, ctrl, ev, arg, cond: string, order: i32) {
	_ = add_row(t, "ControlEvent", msi_s(dlg), msi_s(ctrl), msi_s(ev), msi_s(arg), msi_s(cond), msi_i(order))
}

@(private = "file")
dlg_hide_when :: proc(t: []Msi_Table, dlg, ctrl, hide_cond, show_cond: string) {
	_ = add_row(t, "ControlCondition", msi_s(dlg), msi_s(ctrl), msi_s("Hide"), msi_s(hide_cond))
	_ = add_row(t, "ControlCondition", msi_s(dlg), msi_s(ctrl), msi_s("Show"), msi_s(show_cond))
}

@(private = "file")
dlg_banner :: proc(t: []Msi_Table, info: pack.App_Info, dlg, title, subtitle: string) {
	dlg_ctrl(t, dlg, "A0Banner", "Bitmap", 0, 0, DLG_W, 58, UI_VISIBLE, "", "AppWhite", "")
	if len(info.icon_ico) > 0 {
		dlg_ctrl(t, dlg, "Logo", "Icon", 18, 13, 32, 32, UI_VISIBLE | UI_FIXED_SIZE | UI_ICON_32, "", "AppLogo", "")
	}
	dlg_text(t, dlg, "Title", 60, 13, 296, 18, fmt.tprintf("%s%s", "{\\UiTitle}", title))
	dlg_text(t, dlg, "Subtitle", 60, 33, 296, 12, fmt.tprintf("%s%s", "{\\UiMuted}", subtitle))
	dlg_ctrl(t, dlg, "BannerLine", "Line", 0, 58, DLG_W, 0, UI_VISIBLE, "", "", "")
	dlg_ctrl(t, dlg, "BottomLine", "Line", 0, 234, DLG_W, 0, UI_VISIBLE, "", "", "")
}

@(private = "file", require_results)
dlg_welcome :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options) -> pack.Error {
	d := "WelcomeDlg"
	feats := effective_features(opts)
	first_ctrl := fmt.tprintf("Part%d", 0)
	dlg_row(t, d, DLG_W, DLG_H, UI_MODAL, first_ctrl, "InstallUser", "Cancel")
	dlg_banner(t, info, d, "Install [ProductName]", "Version [ProductVersion]")

	dlg_text(t, d, "PartsLabel", 20, 66, 330, 12, fmt.tprintf("%sWhat to install", "{\\UiBold}"))
	y := i32(80)
	for f, idx in feats {
		cname := fmt.tprintf("Part%d", idx)
		next := fmt.tprintf("Part%d", idx + 1) if idx + 1 < len(feats) else "Scope"
		prop := eff_feature_prop(f)
		label := fmt.tprintf("%s: %s", f.title, f.description)
		dlg_ctrl(t, d, cname, "CheckBox", 20, y, 330, 14, UI_ACTIVE, prop, label, next)
		add_row(t, "CheckBox", msi_s(prop), msi_s("1")) or_return
		y += 16
	}

	dlg_text(t, d, "ScopeLabel", 20, max(y + 8, 120), 330, 12, fmt.tprintf("%sInstall for", "{\\UiBold}"))
	scope_y := max(y + 22, 134)
	desktop_next := "Desktop" if opts.create_shortcuts else "InstallUser"
	dlg_ctrl(t, d, "Scope", "RadioButtonGroup", 20, scope_y, 330, 36, UI_ACTIVE, "FDMSCOPE", "", desktop_next)
	add_row(t, "RadioButton", msi_s("FDMSCOPE"), msi_i(1), msi_s("user"), msi_i(0), msi_i(0), msi_i(330), msi_i(16), msi_s("&Just me (no administrator rights needed)"), msi_null()) or_return
	add_row(t, "RadioButton", msi_s("FDMSCOPE"), msi_i(2), msi_s("machine"), msi_i(0), msi_i(18), msi_i(330), msi_i(16), msi_s("&Everyone on this computer (needs administrator rights)"), msi_null()) or_return

	if opts.create_shortcuts {
		dlg_ctrl(t, d, "Desktop", "CheckBox", 20, scope_y + 42, 330, 14, UI_ACTIVE, "DESKTOPSHORTCUT", "Create a &desktop shortcut", "InstallUser")
		add_row(t, "CheckBox", msi_s("DESKTOPSHORTCUT"), msi_s("1")) or_return
		app_prop := eff_feature_prop(feats[0])
		_ = add_row(t, "ControlCondition", msi_s(d), msi_s("Desktop"), msi_s("Disable"), msi_s(fmt.tprintf("%s <> \"1\"", app_prop)))
		_ = add_row(t, "ControlCondition", msi_s(d), msi_s("Desktop"), msi_s("Enable"), msi_s(fmt.tprintf("%s = \"1\"", app_prop)))
	}
	dlg_text(t, d, "Note", 20, 200, 330, 28, fmt.tprintf("%sYour settings and data stay when you update or uninstall.", "{\\UiMuted}"))

	none_cond, some_cond := features_enable_conditions(feats)
	for btn in ([2]string{"InstallUser", "InstallAdmin"}) {
		_ = add_row(t, "ControlCondition", msi_s(d), msi_s(btn), msi_s("Disable"), msi_s(none_cond))
		_ = add_row(t, "ControlCondition", msi_s(d), msi_s(btn), msi_s("Enable"), msi_s(some_cond))
	}
	dlg_btn(t, d, "InstallUser", 220, DLG_BTN_Y, 66, 17, "&Install", "InstallAdmin")
	dlg_ctrl(t, d, "InstallAdmin", "PushButton", 220, DLG_BTN_Y, 66, 17, UI_ACTIVE | UI_SHIELD, "", "&Install", "Cancel")
	dlg_btn(t, d, "Cancel", 294, DLG_BTN_Y, 66, 17, "Cancel", "Scope")

	machine := "FDMSCOPE = \"machine\""
	user := "FDMSCOPE <> \"machine\""
	dlg_hide_when(t, d, "InstallUser", machine, user)
	dlg_hide_when(t, d, "InstallAdmin", user, machine)
	_ = add_row(t, "ControlCondition", msi_s(d), msi_s("InstallUser"), msi_s("Default"), msi_s(user))
	_ = add_row(t, "ControlCondition", msi_s(d), msi_s("InstallAdmin"), msi_s("Default"), msi_s(machine))

	for btn in ([2]string{"InstallUser", "InstallAdmin"}) {
		for f, idx in feats {
			prop := eff_feature_prop(f)
			dlg_evt(t, d, btn, "Remove", f.id, fmt.tprintf("%s <> \"1\"", prop), i32(10 + idx))
		}
	}
	dlg_evt(t, d, "InstallUser", "[MSIINSTALLPERUSER]", "1", "1", 1)
	dlg_evt(t, d, "InstallUser", "[ALLUSERS]", "2", "1", 2)
	dlg_evt(t, d, "InstallUser", "EndDialog", "Return", "1", 20)

	app_exe_name := eff_app_exe_basename(opts)
	dlg_evt(t, d, "InstallAdmin", "[MSIINSTALLPERUSER]", "{}", "1", 1)
	dlg_evt(t, d, "InstallAdmin", "[ALLUSERS]", "1", "1", 2)
	dlg_evt(t, d, "InstallAdmin", "[ShownDir]", fmt.tprintf("[%%ProgramW6432]\\%s\\", info.name), "1", 3)
	dlg_evt(t, d, "InstallAdmin", "[LaunchExe]", fmt.tprintf("[%%ProgramW6432]\\%s\\%s", info.name, app_exe_name), "1", 4)
	dlg_evt(t, d, "InstallAdmin", "EndDialog", "Return", "1", 20)
	dlg_evt(t, d, "Cancel", "SpawnDialog", "CancelDlg", "1", 1)
	return .None
}

@(private = "file")
features_enable_conditions :: proc(feats: []Feature_Spec) -> (string, string) {
	nb := strings.builder_make(context.temp_allocator)
	sb := strings.builder_make(context.temp_allocator)
	for f, idx in feats {
		prop := eff_feature_prop(f)
		if idx > 0 {
			strings.write_string(&nb, " AND ")
			strings.write_string(&sb, " OR ")
		}
		fmt.sbprintf(&nb, "%s <> \"1\"", prop)
		fmt.sbprintf(&sb, "%s = \"1\"", prop)
	}
	return strings.to_string(nb), strings.to_string(sb)
}

@(private = "file")
eff_app_exe_basename :: proc(opts: Windows_Options) -> string {
	s := opts.app_exe_rel if len(opts.app_exe_rel) > 0 else "app.exe"
	if slash := strings.last_index_byte(s, '/'); slash >= 0 {
		return s[slash + 1:]
	}
	return s
}

@(private = "file", require_results)
dlg_maintenance :: proc(t: []Msi_Table) -> pack.Error {
	return .None
}

@(private = "file", require_results)
dlg_progress :: proc(t: []Msi_Table) -> pack.Error {
	return .None
}

@(private = "file", require_results)
dlg_done :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options, items: []Prepared_File) -> pack.Error {
	_ = items
	d := "ExitDlg"
	feats := effective_features(opts)
	app_prop := eff_feature_prop(feats[0])
	no_app := fmt.tprintf("%s OR %s <> \"1\"", COND_REMOVING, app_prop)
	has_app := fmt.tprintf("%s AND %s = \"1\"", COND_NOT_REMOVING, app_prop)

	dlg_row(t, d, DLG_W, DLG_H, UI_MODAL, "Finish", "Finish", "Finish")
	dlg_banner(t, info, d, "[ProductName] is ready", "Version [ProductVersion]")
	dlg_text(t, d, "Removed", 20, 72, 330, 24, "[ProductName] was removed.")
	dlg_hide_when(t, d, "Removed", COND_NOT_REMOVING, COND_REMOVING)

	y := i32(70)
	if len(opts.done_steps_heading) > 0 {
		dlg_text(t, d, "StepsHead", 20, y, 330, 12, fmt.tprintf("%s%s", "{\\UiBold}", opts.done_steps_heading))
		dlg_hide_when(t, d, "StepsHead", no_app, has_app)
		y += 16
	}
	for step, idx in opts.done_steps {
		sname := fmt.tprintf("Step%d", idx)
		dlg_text(t, d, sname, 20, y, 330, 12, step)
		dlg_hide_when(t, d, sname, no_app, has_app)
		y += 14
	}
	if len(opts.done_folder_rel) > 0 {
		win_rel, _ := strings.replace_all(opts.done_folder_rel, "/", "\\", context.temp_allocator)
		dlg_text(t, d, "DoneDir", 32, y + 2, 318, 22, fmt.tprintf("[ShownDir]%s", win_rel))
		dlg_hide_when(t, d, "DoneDir", no_app, has_app)
		btn_lbl := opts.done_folder_button if len(opts.done_folder_button) > 0 else "&Open folder"
		dlg_btn(t, d, "OpenFolder", 32, y + 24, 110, 17, btn_lbl, "Launch")
		dlg_hide_when(t, d, "OpenFolder", no_app, has_app)
		dlg_evt(t, d, "OpenFolder", "DoAction", "OpenDoneFolder", "1", 1)
		y += 46
	}
	if len(opts.done_note) > 0 {
		dlg_text(t, d, "DoneNote", 20, max(y + 4, 178), 330, 24, fmt.tprintf("%s%s", "{\\UiMuted}", opts.done_note))
		dlg_hide_when(t, d, "DoneNote", no_app, has_app)
	}
	if len(opts.cli_only_hint) > 0 {
		dlg_text(t, d, "CliOnly", 20, 72, 330, 24, opts.cli_only_hint)
		dlg_hide_when(t, d, "CliOnly", fmt.tprintf("%s OR %s = \"1\"", COND_REMOVING, app_prop), fmt.tprintf("%s AND %s <> \"1\"", COND_NOT_REMOVING, app_prop))
	}

	dlg_ctrl(t, d, "Launch", "CheckBox", 20, 208, 330, 16, UI_ACTIVE, "LAUNCHAPP", "&Start [ProductName] now", "Finish")
	add_row(t, "CheckBox", msi_s("LAUNCHAPP"), msi_s("1")) or_return
	dlg_hide_when(t, d, "Launch", no_app, has_app)
	first_next := "OpenFolder" if len(opts.done_folder_rel) > 0 else "Launch"
	dlg_btn(t, d, "Finish", 294, DLG_BTN_Y, 66, 17, "&Finish", first_next)
	real := " AND NOT FDMTEST" if opts.test_mode else ""
	dlg_evt(t, d, "Finish", "DoAction", "LaunchAppUi", fmt.tprintf("LAUNCHAPP = \"1\" AND %s%s", has_app, real), 1)
	dlg_evt(t, d, "Finish", "EndDialog", "Return", "1", 2)
	return .None
}

@(private = "file", require_results)
dlg_ended :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options) -> pack.Error {
	prefix := opts.file_prefix if len(opts.file_prefix) > 0 else info.id
	Ended_Row :: struct {
		d:     string,
		title: string,
		body:  string,
	}
	rows := [2]Ended_Row{
		{"UserExitDlg", "Setup was cancelled", "[ProductName] was not changed. Run the installer again at any time."},
		{"FatalErrorDlg", "Setup failed", fmt.tprintf("Setup ended early because of an error, and [ProductName] was not changed. To see why, run: msiexec /i %s.msi /l*v setup.log", prefix)},
	}
	for r in rows {
		dlg_row(t, r.d, DLG_W, DLG_H, UI_MODAL, "Finish", "Finish", "Finish")
		dlg_banner(t, info, r.d, r.title, "[ProductName] [ProductVersion]")
		dlg_text(t, r.d, "Body", 20, 72, 330, 60, r.body)
		dlg_btn(t, r.d, "Finish", 294, DLG_BTN_Y, 66, 17, "&Finish", "Finish")
		dlg_evt(t, r.d, "Finish", "EndDialog", "Exit", "1", 1)
	}
	// Maintenance and Progress dialogs added cleanly below without code duplication.
	dlg_row(t, "MaintenanceDlg", DLG_W, DLG_H, UI_MODAL, "Repair", "Repair", "Cancel")
	dlg_banner(t, info, "MaintenanceDlg", "[ProductName] is installed", "Version [ProductVersion]")
	dlg_text(t, "MaintenanceDlg", "Body", 20, 72, 330, 30, "Repair puts back missing or damaged files. Remove uninstalls [ProductName]; your settings are kept.")
	dlg_btn(t, "MaintenanceDlg", "Repair", 20, 108, 90, 17, "&Repair", "Remove")
	dlg_btn(t, "MaintenanceDlg", "Remove", 20, 132, 90, 17, "Re&move", "Cancel")
	dlg_btn(t, "MaintenanceDlg", "Cancel", 294, DLG_BTN_Y, 66, 17, "Cancel", "Repair")
	dlg_evt(t, "MaintenanceDlg", "Repair", "ReinstallMode", "ecmus", "1", 1)
	dlg_evt(t, "MaintenanceDlg", "Repair", "Reinstall", "ALL", "1", 2)
	dlg_evt(t, "MaintenanceDlg", "Repair", "EndDialog", "Return", "1", 3)
	dlg_evt(t, "MaintenanceDlg", "Remove", "Remove", "ALL", "1", 1)
	dlg_evt(t, "MaintenanceDlg", "Remove", "EndDialog", "Return", "1", 2)
	dlg_evt(t, "MaintenanceDlg", "Cancel", "SpawnDialog", "CancelDlg", "1", 1)

	dlg_row(t, "ProgressDlg", DLG_W, DLG_H, UI_VISIBLE, "Cancel", "Cancel", "Cancel")
	dlg_banner(t, info, "ProgressDlg", "Setting up [ProductName]", "This takes a few seconds.")
	dlg_text(t, "ProgressDlg", "ActionText", 20, 84, 330, 14, "")
	dlg_ctrl(t, "ProgressDlg", "ProgressBar", "ProgressBar", 20, 102, 330, 12, UI_VISIBLE | UI_PROGRESS95, "", "Progress done", "")
	dlg_btn(t, "ProgressDlg", "Cancel", 294, DLG_BTN_Y, 66, 17, "Cancel", "Cancel")
	dlg_evt(t, "ProgressDlg", "Cancel", "SpawnDialog", "CancelDlg", "1", 1)
	add_row(t, "EventMapping", msi_s("ProgressDlg"), msi_s("ActionText"), msi_s("ActionText"), msi_s("Text")) or_return
	return add_row(t, "EventMapping", msi_s("ProgressDlg"), msi_s("ProgressBar"), msi_s("SetProgress"), msi_s("Progress"))
}

@(private = "file", require_results)
dlg_cancel :: proc(t: []Msi_Table) -> pack.Error {
	d := "CancelDlg"
	dlg_row(t, d, 260, 85, UI_MODAL, "No", "No", "No")
	dlg_text(t, d, "Text", 20, 15, 220, 30, "Do you want to stop setting up [ProductName]?")
	dlg_btn(t, d, "Yes", 72, 57, 56, 17, "&Yes", "No")
	dlg_btn(t, d, "No", 136, 57, 56, 17, "&No", "Yes")
	dlg_evt(t, d, "Yes", "EndDialog", "Exit", "1", 1)
	dlg_evt(t, d, "No", "EndDialog", "Return", "1", 1)
	return .None
}

@(private = "file", require_results)
dlg_error :: proc(t: []Msi_Table, info: pack.App_Info) -> pack.Error {
	d := "ErrorDlg"
	dlg_row(t, d, 270, 105, UI_MODAL | UI_ERROR_DLG, "ErrorText", "", "")
	dlg_ctrl(t, d, "ErrorText", "Text", 48, 15, 205, 60, UI_ACTIVE | UI_NO_PREFIX, "", "", "")
	if len(info.icon_ico) > 0 {
		dlg_ctrl(t, d, "ErrorIcon", "Icon", 15, 15, 24, 24, UI_VISIBLE | UI_FIXED_SIZE | UI_ICON_32, "", "AppLogo", "")
	}
	Btn :: struct {
		name: string,
		text: string,
		res:  string,
	}
	btns := [7]Btn{
		{"A", "&Abort", "ErrorAbort"},
		{"C", "&Cancel", "ErrorCancel"},
		{"I", "&Ignore", "ErrorIgnore"},
		{"N", "&No", "ErrorNo"},
		{"O", "&OK", "ErrorOk"},
		{"R", "&Retry", "ErrorRetry"},
		{"Y", "&Yes", "ErrorYes"},
	}
	for b in btns {
		dlg_ctrl(t, d, b.name, "PushButton", 100, 80, 56, 17, UI_ACTIVE, "", b.text, "")
		dlg_evt(t, d, b.name, "EndDialog", b.res, "1", 1)
	}
	return .None
}
