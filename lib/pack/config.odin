// Single-config, batteries-included public API for onaz:pack.
// Callers construct one Config value describing app identity, binaries,
// additional files/folders, Linux/Windows options, and Bash/PowerShell 7
// online script options, then invoke run_linux, run_windows, run_bash,
// or run_pwsh.
package pack

import core "onaz:pack/core"
import pack_win "onaz:pack/windows"

Error :: core.Error
Bin_Link :: core.Bin_Link
Build_Result :: core.Build_Result
Feature_Spec :: pack_win.Feature_Spec
Registry_Entry :: pack_win.Registry_Entry
Property_KV :: pack_win.Property_KV

Linux_Format :: enum u8 {
	Deb,
	Rpm,
	Pacman,
	Tar,
	Run,
	AppImage,
	Bash_Script,
}

// Source_File describes a single binary, payload file, or symlink.
// Provide inline data or a disk path (src_path); if src_path is empty
// for non-symlinks, rel_path is read from disk (or bin_dir for binaries).
Source_File :: struct {
	rel_path:       string,
	src_path:       string,
	data:           []u8,
	part:           string,
	executable:     bool,
	symlink_target: string,
}

// Source_Dir recursively collects all files under src_dir and places them
// under dest_prefix (e.g. "extension/chromium"). Optional required_marker
// checks <src_dir>/<required_marker> exists before walking.
Source_Dir :: struct {
	src_dir:         string,
	dest_prefix:     string,
	part:            string,
	required_marker: string,
}

// Icon_Files holds app icon paths or preloaded bytes.
Icon_Files :: struct {
	svg_path: string,
	png_path: string,
	ico_path: string,
	svg:      []u8,
	png:      []u8,
	ico:      []u8,
}

Bash_Script_Config :: struct {
	out_dir:              string,
	file_name:            string,
	download_base_url:    string,
	version_url_template: string,
	manifest_file:        string,
	quit_command:         string,
	post_install_cmd:     string,
}

Pwsh_Script_Config :: struct {
	out_dir:              string,
	file_name:            string,
	download_base_url:    string,
	version_url_template: string,
	manifest_file:        string,
	upgrade_code:         string,
}

Script_Config :: struct {
	bash: Bash_Script_Config,
	pwsh: Pwsh_Script_Config,
}

Linux_Config :: struct {
	out_dir:               string,
	arch:                  string,
	formats:               []Linux_Format,
	bin_dir:               string,
	binaries:              []Source_File,
	extra_files:           []Source_File,
	extra_dirs:            []Source_Dir,
	lib_dir:               string,
	bin_link_dir:          string,
	bin_links:             []Bin_Link,
	desktop_exec:          string,
	desktop_override:      string,
	deb_depends:           []string,
	rpm_requires:          []string,
	pacman_depends:        []string,
	quit_command:          string,
	post_install_cmd:      string,
	setup_exe_path:        string,
	setup_exe_name:        string,
	appimage_runtime_path: string,
	manifest_file:         string,
	file_prefix:           string,
	keep_existing:         bool,
}

Windows_Config :: struct {
	out_dir:                string,
	bin_dir:                string,
	binaries:               []Source_File,
	extra_files:            []Source_File,
	extra_dirs:             []Source_Dir,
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
	setup_ui_dll_path:      string,
	setup_ui_filename:      string,
	manifest_file:          string,
	extra_properties:       []Property_KV,
	test_mode:              bool,
	keep_existing:          bool,
	emit_pwsh_script:       bool,
}

// Config is the single top-level configuration passed to run_linux,
// run_windows, run_bash, and run_pwsh.
Config :: struct {
	name:             string,
	id:               string,
	version:          string,
	version_file:     string,
	release:          u32,
	summary:          string,
	description:      string,
	author:           string,
	maintainer:       string,
	license:          string,
	homepage:         string,
	section:          string,
	group:            string,
	generic_name:     string,
	categories:       []string,
	keywords:         []string,
	wm_class:         string,
	out_dir:          string,
	icons:            Icon_Files,
	additional_files: []Source_File,
	additional_dirs:  []Source_Dir,
	linux:            Linux_Config,
	windows:          Windows_Config,
	script:           Script_Config,
	mtime:            u64,
	verbose:          bool,
}

Artifact_Output :: struct {
	label:  string,
	result: Build_Result,
}

Run_Report :: struct {
	artifacts:   []Artifact_Output,
	script_path: string,
}

// run_report_destroy frees all memory owned by a Run_Report.
run_report_destroy :: proc(r: ^Run_Report, allocator := context.allocator) {
	if r == nil {
		return
	}
	for i in 0 ..< len(r.artifacts) {
		core.build_result_destroy(&r.artifacts[i].result, allocator)
	}
	if r.artifacts != nil {
		delete(r.artifacts, allocator)
	}
	if len(r.script_path) > 0 {
		delete(r.script_path, allocator)
	}
	r^ = {}
}

// host_arch returns the normalized target architecture name ("x86_64" or "aarch64").
@(require_results)
host_arch :: proc() -> string {
	when ODIN_ARCH == .arm64 {
		return "aarch64"
	} else {
		return "x86_64"
	}
}
