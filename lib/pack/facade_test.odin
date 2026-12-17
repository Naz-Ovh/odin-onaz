// End-to-end test for the single-Config batteries-included onaz:pack API
// (run_linux, run_windows, run_bash, run_pwsh).
package pack

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import core "onaz:pack/core"

@(test)
test_single_config_facade :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	work, terr := os.make_directory_temp(tmp_base, "onaz-facade-*", context.temp_allocator)
	testing.expect(t, terr == nil, "make_directory_temp")
	defer _ = os.remove_all(work)
	defer free_all(context.temp_allocator)

	bin_dir := fmt.tprintf("%s/bin", work)
	ext_dir := fmt.tprintf("%s/ext/chromium", work)
	out_dir := fmt.tprintf("%s/out", work)
	_ = os.make_directory_all(bin_dir)
	_ = os.make_directory_all(ext_dir)
	testing.expect_value(t, core.write_file_atomic(fmt.tprintf("%s/demo-app", bin_dir), transmute([]u8)string("#!/bin/sh\necho hi\n"), true), Error.None)
	testing.expect_value(t, core.write_file_atomic(fmt.tprintf("%s/demo-app.exe", bin_dir), transmute([]u8)string("MZ-APP"), true), Error.None)
	testing.expect_value(t, core.write_file_atomic(fmt.tprintf("%s/manifest.json", ext_dir), transmute([]u8)string("{\"name\":\"demo\"}\n"), false), Error.None)

	cats := [1]string{"Utility"}
	links := [1]Bin_Link{{name = "demo-app", target_rel = "demo-app"}}
	lfmts := [3]Linux_Format{.Deb, .Rpm, .Bash_Script}
	lbins := [1]Source_File{{rel_path = "demo-app", src_path = "demo-app", part = "app"}}
	wbins := [1]Source_File{{rel_path = "demo-app.exe", src_path = "demo-app.exe", part = "App"}}
	dirs := [1]Source_Dir{{src_dir = ext_dir, dest_prefix = "extension/chromium", required_marker = "manifest.json"}}
	feats := [1]Feature_Spec{{id = "App", title = "App", description = "Main app", checkbox_prop = "INSTALLAPP", default_on = true}}

	cfg := Config{
		name = "Demo App",
		id = "demo-app",
		version = "1.2.3",
		summary = "Demo summary",
		author = "Demo Org",
		maintainer = "Demo Org <dev@example.invalid>",
		homepage = "https://example.invalid/demo",
		license = "MIT",
		categories = cats[:],
		out_dir = out_dir,
		icons = Icon_Files{
			svg = transmute([]u8)string("<svg xmlns='http://www.w3.org/2000/svg'/>"),
			ico = []u8{0, 0, 1, 0, 1, 0, 16, 16, 0, 0, 1, 0, 32, 0},
		},
		additional_dirs = dirs[:],
		linux = Linux_Config{
			arch = "x86_64",
			formats = lfmts[:],
			bin_dir = bin_dir,
			binaries = lbins[:],
			bin_links = links[:],
			desktop_exec = "/usr/bin/demo-app",
		},
		windows = Windows_Config{
			bin_dir = bin_dir,
			binaries = wbins[:],
			upgrade_code = "{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}",
			app_exe_rel = "demo-app.exe",
			features = feats[:],
			create_shortcuts = true,
			emit_pwsh_script = true,
		},
		script = Script_Config{
			bash = Bash_Script_Config{
				download_base_url = "https://dl.example.invalid/linux",
				version_url_template = "https://dl.example.invalid/linux/v@VERSION@",
			},
			pwsh = Pwsh_Script_Config{
				download_base_url = "https://dl.example.invalid/win",
				version_url_template = "https://dl.example.invalid/win/v@VERSION@",
			},
		},
	}

	lrep, lerr := run_linux(&cfg)
	defer run_report_destroy(&lrep)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, len(lrep.artifacts), 2)
	testing.expect(t, len(lrep.script_path) > 0 && os.exists(lrep.script_path), "bash install.sh created")

	wrep, werr := run_windows(&cfg)
	defer run_report_destroy(&wrep)
	testing.expect_value(t, werr, Error.None)
	testing.expect_value(t, len(wrep.artifacts), 1)
	testing.expect(t, strings.has_suffix(wrep.artifacts[0].result.file_name, "-x64.msi"), "msi artifact produced")
	testing.expect(t, len(wrep.script_path) > 0 && os.exists(wrep.script_path), "pwsh install.ps1 created")
	testing.expect(t, os.exists(fmt.tprintf("%s/windows/windows-manifest.json", out_dir)), "windows-manifest.json written")
}

@(test)
test_load_yaml_and_run_all :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	work, terr := os.make_directory_temp(tmp_base, "onaz-yml-pack-*", context.temp_allocator)
	testing.expect(t, terr == nil, "make_directory_temp")
	defer _ = os.remove_all(work)
	defer free_all(context.temp_allocator)

	bin_dir := fmt.tprintf("%s/bin", work)
	ext_dir := fmt.tprintf("%s/ext", work)
	out_dir := fmt.tprintf("%s/out", work)
	_ = os.make_directory_all(bin_dir)
	_ = os.make_directory_all(ext_dir)
	svg_p := fmt.tprintf("%s/icon.svg", work)
	ico_p := fmt.tprintf("%s/app.ico", work)
	testing.expect_value(t, core.write_file_atomic(fmt.tprintf("%s/demo-app", bin_dir), transmute([]u8)string("#!/bin/sh\necho hi\n"), true), Error.None)
	testing.expect_value(t, core.write_file_atomic(fmt.tprintf("%s/demo-app.exe", bin_dir), transmute([]u8)string("MZ-APP"), true), Error.None)
	testing.expect_value(t, core.write_file_atomic(fmt.tprintf("%s/manifest.json", ext_dir), transmute([]u8)string("{\"ok\":true}\n"), false), Error.None)
	testing.expect_value(t, core.write_file_atomic(svg_p, transmute([]u8)string("<svg xmlns='http://www.w3.org/2000/svg'/>"), false), Error.None)
	testing.expect_value(t, core.write_file_atomic(ico_p, []u8{0, 0, 1, 0, 1, 0, 16, 16, 0, 0, 1, 0, 32, 0}, false), Error.None)

	yml := fmt.tprintf(`
name: "YAML Demo App"
id: yaml-demo
version: "2.3.4"
author: Demo Org
maintainer: "Demo Org <dev@example.invalid>"
homepage: "https://example.invalid/demo"
out_dir: "%s"
icons:
  svg: "%s"
  ico: "%s"
additional_dirs:
  - src_dir: "%s"
    dest_prefix: ext
    required_marker: manifest.json
linux:
  formats: [deb, rpm, bash]
  bin_dir: "%s"
  desktop_exec: /usr/bin/demo-app
  binaries:
    - rel_path: demo-app
      src_path: demo-app
      part: app
windows:
  bin_dir: "%s"
  upgrade_code: "%s"
  app_exe_rel: demo-app.exe
  emit_pwsh_script: true
  binaries:
    - rel_path: demo-app.exe
      src_path: demo-app.exe
      part: App
script:
  bash:
    download_base_url: "https://dl.example.invalid/linux"
  pwsh:
    download_base_url: "https://dl.example.invalid/win"
`, out_dir, svg_p, ico_p, ext_dir, bin_dir, bin_dir, "{11111111-2222-3333-4444-555555555555}")

	lc, lerr := load_yaml_bytes(transmute([]u8)yml)
	defer loaded_config_destroy(&lc)
	testing.expect_value(t, lerr, Error.None)

	lrep, lrerr := run_linux(&lc.config)
	defer run_report_destroy(&lrep)
	testing.expect_value(t, lrerr, Error.None)
	testing.expect_value(t, len(lrep.artifacts), 2)
	testing.expect(t, os.exists(lrep.script_path), "yaml bash script created")

	wrep, wrerr := run_windows(&lc.config)
	defer run_report_destroy(&wrep)
	testing.expect_value(t, wrerr, Error.None)
	testing.expect_value(t, len(wrep.artifacts), 1)
	testing.expect(t, os.exists(wrep.script_path), "yaml pwsh script created")
}
