// App-agnostic configuration types for onaz:pack/windows.
package pack_windows

// Feature_Spec describes one selectable Windows Installer feature.
Feature_Spec :: struct {
	id:            string,
	title:         string,
	description:   string,
	checkbox_prop: string,
	default_on:    bool,
}

// Registry_Entry writes one MSI Registry table entry. Root -1 resolves to
// HKCU per-user or HKLM per-machine (or HKCU=1, HKLM=2).
// If value_is_file_ref is true, Value is formatted as `[#<file_key>]`
// targeting target_file_rel inside that file's component.
Registry_Entry :: struct {
	root:              i32,
	key:               string,
	name:              string,
	value:             string,
	target_file_rel:   string,
	value_is_file_ref: bool,
	feature:           string,
}

Property_KV :: struct {
	name:  string,
	value: string,
}

// Windows_Options configures build_msi. Zero app-specific defaults exist;
// upgrade_code must be a braced GUID like `{83E1A2D6-...}`.
Windows_Options :: struct {
	upgrade_code:           string,
	folder_short:           string,
	own_reg_key:            string,
	file_prefix:            string,
	cabinet_name:           string,
	app_exe_rel:            string,
	features:               []Feature_Spec,
	registry_entries:       []Registry_Entry,
	path_feature:           string,
	create_shortcuts:       bool,
	shortcut_description:   string,
	quit_args:              string,
	uninstall_cleanup_args: string,
	launch_silent_args:     string,
	firewall_rule_name:     string,
	done_steps_heading:     string,
	done_steps:             []string,
	done_note:              string,
	done_folder_rel:        string,
	done_folder_button:     string,
	cli_only_hint:          string,
	embedded_ui_dll:        []u8,
	embedded_ui_filename:   string,
	embedded_ui_messages:   i32,
	manifest_file:          string,
	extra_properties:       []Property_KV,
	test_mode:              bool,
	mtime:                  u64,
	keep_existing:          bool,
}

@(private)
REG_EMBEDDED_UI_DEFAULT :: i32(0x0C00_77FF)
@(private)
ATTR_WIN64 :: i32(256)
@(private)
ATTR_REG_KEY_PATH :: i32(4)

@(private)
Prepared_File :: struct {
	rel:     string,
	key:     string,
	data:    []u8,
	version: string,
	feature: string,
}
