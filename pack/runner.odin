// Top-level packager runners: run_linux, run_windows, run_bash, run_pwsh.
// Callers supply one Config value and this package collects payloads,
// resolves defaults, emits packages/installers, and records manifests.
package pack

import "core:fmt"
import "core:os"
import "core:strings"
import core "onaz:pack/core"
import pack_linux "onaz:pack/linux"
import pack_win "onaz:pack/windows"

DEFAULT_LINUX_FORMATS := [7]Linux_Format{.Deb, .Rpm, .Pacman, .Tar, .Run, .AppImage, .Bash_Script}

// run_linux collects payloads/icons and builds all configured Linux packages + install.sh.
@(require_results)
run_linux :: proc(cfg: ^Config, allocator := context.allocator) -> (report: Run_Report, err: Error) {
	if cfg == nil {
		return {}, .Bad_Input
	}
	pool: Blob_Pool
	blob_pool_init(&pool, allocator)
	defer blob_pool_destroy(&pool)

	version := resolve_version(cfg, &pool) or_return
	max_mtime := cfg.mtime
	svg := load_binary_asset(cfg.icons.svg, cfg.icons.svg_path, &pool, &max_mtime, cfg.verbose) or_return
	png := load_binary_asset(cfg.icons.png, cfg.icons.png_path, &pool, &max_mtime, cfg.verbose) or_return
	setup_exe := load_binary_asset(nil, cfg.linux.setup_exe_path, &pool, &max_mtime, cfg.verbose) or_return

	files := collect_all_files(
		cfg.linux.bin_dir,
		cfg.linux.binaries,
		cfg.linux.extra_files,
		cfg.linux.extra_dirs,
		cfg.additional_files,
		cfg.additional_dirs,
		"app",
		&pool,
		&max_mtime,
		cfg.verbose,
	) or_return

	arch := cfg.linux.arch if len(cfg.linux.arch) > 0 else host_arch()
	runtime_bytes, rt_err := resolve_appimage_runtime(cfg, arch, &pool)
	if rt_err != .None {
		return {}, rt_err
	}

	info := build_app_info(cfg, version, svg, png, nil)
	lopts := core.Linux_Options{
		arch = arch,
		lib_dir = cfg.linux.lib_dir,
		bin_dir = cfg.linux.bin_link_dir,
		bin_links = cfg.linux.bin_links,
		desktop_exec = cfg.linux.desktop_exec,
		desktop_entry_override = cfg.linux.desktop_override,
		deb_depends = cfg.linux.deb_depends,
		rpm_requires = cfg.linux.rpm_requires,
		pacman_depends = cfg.linux.pacman_depends,
		quit_command = cfg.linux.quit_command,
		post_install_user_cmd = cfg.linux.post_install_cmd,
		download_base_url = cfg.script.bash.download_base_url,
		download_version_url_template = cfg.script.bash.version_url_template,
		manifest_file = eff_linux_manifest(cfg),
		file_prefix = cfg.linux.file_prefix,
		setup_exe = setup_exe,
		setup_exe_name = cfg.linux.setup_exe_name,
		appimage_runtime = runtime_bytes,
		mtime = max_mtime,
		keep_existing = cfg.linux.keep_existing,
	}

	out_dir := resolve_linux_out_dir(cfg)
	fmts := cfg.linux.formats if len(cfg.linux.formats) > 0 else DEFAULT_LINUX_FORMATS[:]
	explicit_formats := len(cfg.linux.formats) > 0

	outs := make([dynamic]Artifact_Output, 0, len(fmts), allocator)
	ok := false
	defer if !ok {
		tmp := Run_Report{artifacts = outs[:], script_path = report.script_path}
		run_report_destroy(&tmp, allocator)
	}

	for f in fmts {
		if emit_one_linux(f, explicit_formats, cfg, info, files, lopts, out_dir, &outs, &report.script_path, allocator) or_return {
			continue
		}
	}
	ok = true
	report.artifacts = outs[:]
	return report, .None
}

// run_windows collects payloads/icons and builds the Windows .msi (+ optional manifest/install.ps1).
@(require_results)
run_windows :: proc(cfg: ^Config, allocator := context.allocator) -> (report: Run_Report, err: Error) {
	if cfg == nil {
		return {}, .Bad_Input
	}
	pool: Blob_Pool
	blob_pool_init(&pool, allocator)
	defer blob_pool_destroy(&pool)

	version := resolve_version(cfg, &pool) or_return
	max_mtime := cfg.mtime
	ico := load_binary_asset(cfg.icons.ico, cfg.icons.ico_path, &pool, &max_mtime, cfg.verbose) or_return
	dll := load_binary_asset(nil, cfg.windows.setup_ui_dll_path, &pool, &max_mtime, cfg.verbose) or_return

	files := collect_all_files(
		cfg.windows.bin_dir,
		cfg.windows.binaries,
		cfg.windows.extra_files,
		cfg.windows.extra_dirs,
		cfg.additional_files,
		cfg.additional_dirs,
		"App",
		&pool,
		&max_mtime,
		cfg.verbose,
	) or_return

	info := build_app_info(cfg, version, nil, nil, ico)
	wopts := pack_win.Windows_Options{
		upgrade_code = cfg.windows.upgrade_code,
		folder_short = cfg.windows.folder_short,
		own_reg_key = cfg.windows.own_reg_key,
		file_prefix = cfg.windows.file_prefix,
		cabinet_name = cfg.windows.cabinet_name,
		app_exe_rel = cfg.windows.app_exe_rel,
		features = cfg.windows.features,
		registry_entries = cfg.windows.registry_entries,
		path_feature = cfg.windows.path_feature,
		create_shortcuts = cfg.windows.create_shortcuts,
		shortcut_description = cfg.windows.shortcut_description,
		quit_args = cfg.windows.quit_args,
		uninstall_cleanup_args = cfg.windows.uninstall_cleanup_args,
		launch_silent_args = cfg.windows.launch_silent_args,
		firewall_rule_name = cfg.windows.firewall_rule_name,
		done_steps_heading = cfg.windows.done_steps_heading,
		done_steps = cfg.windows.done_steps,
		done_note = cfg.windows.done_note,
		done_folder_rel = cfg.windows.done_folder_rel,
		done_folder_button = cfg.windows.done_folder_button,
		cli_only_hint = cfg.windows.cli_only_hint,
		embedded_ui_dll = dll,
		embedded_ui_filename = cfg.windows.setup_ui_filename,
		manifest_file = eff_windows_manifest(cfg),
		extra_properties = cfg.windows.extra_properties,
		test_mode = cfg.windows.test_mode,
		mtime = max_mtime,
		keep_existing = cfg.windows.keep_existing,
	}

	out_dir := resolve_windows_out_dir(cfg)
	outs := make([dynamic]Artifact_Output, 0, 1, allocator)
	ok := false
	defer if !ok {
		tmp := Run_Report{artifacts = outs[:], script_path = report.script_path}
		run_report_destroy(&tmp, allocator)
	}

	res := pack_win.build_msi(info, files, wopts, out_dir, allocator) or_return
	if cfg.verbose {
		fmt.printfln("packed [%-8s] %s (%d bytes, sha256=%s)", "msi", res.path, res.size, res.sha256[:12])
	}
	append(&outs, Artifact_Output{label = "msi", result = res})

	if cfg.windows.emit_pwsh_script || len(cfg.script.pwsh.download_base_url) > 0 {
		report.script_path = run_pwsh(cfg, allocator) or_return
	}

	ok = true
	report.artifacts = outs[:]
	return report, .None
}

// run_bash generates the configured POSIX install.sh online installer script.
@(require_results)
run_bash :: proc(cfg: ^Config, allocator := context.allocator) -> (path: string, err: Error) {
	if cfg == nil {
		return "", .Bad_Input
	}
	out_dir := cfg.script.bash.out_dir if len(cfg.script.bash.out_dir) > 0 else resolve_linux_out_dir(cfg)
	quit_cmd := cfg.script.bash.quit_command if len(cfg.script.bash.quit_command) > 0 else cfg.linux.quit_command
	post_cmd := cfg.script.bash.post_install_cmd if len(cfg.script.bash.post_install_cmd) > 0 else cfg.linux.post_install_cmd
	sopts := pack_linux.Script_Options{
		app_name = cfg.name,
		pkg_id = cfg.id,
		default_base_url = cfg.script.bash.download_base_url,
		version_url_template = cfg.script.bash.version_url_template,
		manifest_file = eff_linux_manifest(cfg),
		quit_command = quit_cmd,
		post_install_user_cmd = post_cmd,
		script_file_name = cfg.script.bash.file_name,
	}
	path = pack_linux.write_install_script(sopts, out_dir, "install.sh", allocator) or_return
	if cfg.verbose {
		fmt.printfln("packed [%-8s] %s", "bash", path)
	}
	return path, .None
}

// run_pwsh generates the configured PowerShell 7 install.ps1 online installer script.
@(require_results)
run_pwsh :: proc(cfg: ^Config, allocator := context.allocator) -> (path: string, err: Error) {
	if cfg == nil {
		return "", .Bad_Input
	}
	out_dir := cfg.script.pwsh.out_dir if len(cfg.script.pwsh.out_dir) > 0 else resolve_windows_out_dir(cfg)
	up_code := cfg.script.pwsh.upgrade_code if len(cfg.script.pwsh.upgrade_code) > 0 else cfg.windows.upgrade_code
	sopts := pack_win.Pwsh_Script_Options{
		app_name = cfg.name,
		pkg_id = cfg.id,
		upgrade_code = up_code,
		default_base_url = cfg.script.pwsh.download_base_url,
		version_url_template = cfg.script.pwsh.version_url_template,
		manifest_file = eff_windows_manifest(cfg),
		script_file_name = cfg.script.pwsh.file_name,
	}
	path = pack_win.write_pwsh_script(sopts, out_dir, "install.ps1", allocator) or_return
	if cfg.verbose {
		fmt.printfln("packed [%-8s] %s", "pwsh", path)
	}
	return path, .None
}

@(private = "file")
emit_one_linux :: proc(
	f: Linux_Format,
	explicit: bool,
	cfg: ^Config,
	info: core.App_Info,
	files: []core.File_Entry,
	lopts: core.Linux_Options,
	out_dir: string,
	outs: ^[dynamic]Artifact_Output,
	script_out: ^string,
	allocator: type_of(context.allocator),
) -> (skipped: bool, err: Error) {
	switch f {
	case .Deb:
		res := pack_linux.build_deb(info, files, lopts, out_dir, allocator) or_return
		record_artifact("deb", res, outs, cfg.verbose)
	case .Rpm:
		res := pack_linux.build_rpm(info, files, lopts, out_dir, allocator) or_return
		record_artifact("rpm", res, outs, cfg.verbose)
	case .Pacman:
		if !core.zstd_available() {
			if cfg.verbose { fmt.println("pack: skipping pacman (zstd not installed)") }
			return true, .None
		}
		res := pack_linux.build_pacman(info, files, lopts, out_dir, allocator) or_return
		record_artifact("pacman", res, outs, cfg.verbose)
	case .Tar:
		if core.zstd_available() {
			res := pack_linux.build_tarball(info, files, lopts, .Zstd, out_dir, allocator) or_return
			record_artifact("tar.zst", res, outs, cfg.verbose)
		} else {
			res := pack_linux.build_tarball(info, files, lopts, .Gzip, out_dir, allocator) or_return
			record_artifact("tar.gz", res, outs, cfg.verbose)
		}
	case .Run:
		res := pack_linux.build_run(info, files, lopts, out_dir, allocator) or_return
		record_artifact("run", res, outs, cfg.verbose)
	case .AppImage:
		if len(lopts.appimage_runtime) == 0 {
			if explicit {
				return false, .Bad_Input
			}
			if cfg.verbose {
				fmt.printfln("pack: skipping appimage (no runtime at build/cache/appimage-runtime-%s)", core.effective_arch(lopts))
			}
			return true, .None
		}
		res := pack_linux.build_appimage(info, files, lopts, out_dir, allocator) or_return
		record_artifact("appimage", res, outs, cfg.verbose)
	case .Bash_Script:
		if len(cfg.script.bash.download_base_url) == 0 {
			if explicit {
				return false, .Bad_Input
			}
			return true, .None
		}
		if len(script_out^) == 0 {
			script_out^ = run_bash(cfg, allocator) or_return
		}
	}
	return false, .None
}

@(private = "file")
record_artifact :: proc(label: string, res: Build_Result, outs: ^[dynamic]Artifact_Output, verbose: bool) {
	if verbose {
		fmt.printfln("packed [%-8s] %s (%d bytes, sha256=%s)", label, res.path, res.size, res.sha256[:12])
	}
	append(outs, Artifact_Output{label = label, result = res})
}

@(private = "file")
build_app_info :: proc(cfg: ^Config, version: string, svg, png, ico: []u8) -> core.App_Info {
	pub := cfg.author if len(cfg.author) > 0 else cfg.name
	return core.App_Info{
		name = cfg.name,
		id = cfg.id,
		version = version,
		release = cfg.release,
		summary = cfg.summary,
		description = cfg.description,
		publisher = pub,
		maintainer = cfg.maintainer,
		license = cfg.license,
		homepage = cfg.homepage,
		section = cfg.section,
		group = cfg.group,
		generic_name = cfg.generic_name,
		categories = cfg.categories,
		keywords = cfg.keywords,
		wm_class = cfg.wm_class,
		icon_svg = svg,
		icon_png = png,
		icon_ico = ico,
	}
}

@(private = "file", require_results)
resolve_appimage_runtime :: proc(cfg: ^Config, arch: string, pool: ^Blob_Pool) -> ([]u8, Error) {
	path := cfg.linux.appimage_runtime_path
	if len(path) > 0 {
		return load_binary_asset(nil, path, pool, nil, cfg.verbose)
	}
	cand := fmt.tprintf("build/cache/appimage-runtime-%s", arch)
	if os.exists(cand) {
		return load_binary_asset(nil, cand, pool, nil, cfg.verbose)
	}
	return nil, .None
}

@(private = "file")
resolve_linux_out_dir :: proc(cfg: ^Config) -> string {
	if len(cfg.linux.out_dir) > 0 {
		return strings.trim_right(cfg.linux.out_dir, "/\\")
	}
	if len(cfg.out_dir) > 0 {
		return fmt.tprintf("%s/linux", strings.trim_right(cfg.out_dir, "/\\"))
	}
	return "build/package/linux"
}

@(private = "file")
resolve_windows_out_dir :: proc(cfg: ^Config) -> string {
	if len(cfg.windows.out_dir) > 0 {
		return strings.trim_right(cfg.windows.out_dir, "/\\")
	}
	if len(cfg.out_dir) > 0 {
		return fmt.tprintf("%s/windows", strings.trim_right(cfg.out_dir, "/\\"))
	}
	return "build/package/windows"
}

@(private = "file")
eff_linux_manifest :: proc(cfg: ^Config) -> string {
	if len(cfg.script.bash.manifest_file) > 0 { return cfg.script.bash.manifest_file }
	if len(cfg.linux.manifest_file) > 0 { return cfg.linux.manifest_file }
	return "linux-manifest.json"
}

@(private = "file")
eff_windows_manifest :: proc(cfg: ^Config) -> string {
	if len(cfg.script.pwsh.manifest_file) > 0 { return cfg.script.pwsh.manifest_file }
	if len(cfg.windows.manifest_file) > 0 { return cfg.windows.manifest_file }
	return "windows-manifest.json"
}
