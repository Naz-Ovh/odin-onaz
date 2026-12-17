// Offscreen + host-tool tests for onaz:pack/linux builders. Uses
// generic app metadata (never app-specific names or URLs).
package pack_linux

import "core:compress/deflate"
import "core:encoding/endian"
import "core:os"
import "core:strings"
import "core:testing"
import pack "onaz:pack/core"

@(private = "file")
SAMPLE_CATS := [1]string{"Utility"}

@(private = "file")
SAMPLE_LINKS := [2]pack.Bin_Link{
	{name = "sample-tool", target_rel = "sample-tool"},
	{name = "st", target_rel = "st"},
}

@(private = "file")
sample_app :: proc() -> (pack.App_Info, [3]pack.File_Entry, pack.Linux_Options) {
	info := pack.App_Info{
		name = "Sample Tool",
		id = "sample-tool",
		version = "2.1.0",
		summary = "Fast cross-platform utility",
		description = "Sample Tool downloads and processes streams.",
		maintainer = "Maintainer <dev@example.invalid>",
		homepage = "https://example.invalid/sample-tool",
		license = "MIT",
		categories = SAMPLE_CATS[:],
		icon_svg = transmute([]u8)string("<svg xmlns='http://www.w3.org/2000/svg'/>"),
	}
	elf := transmute([]u8)string("#!/bin/sh\necho ok\n\x00\x7fELF\x00GLIBC_2.31\x00")
	cli := transmute([]u8)string("#!/bin/sh\necho cli\n")
	files := [3]pack.File_Entry{
		{rel_path = "sample-tool", data = elf, part = "app", executable = true},
		{rel_path = "st", data = cli, part = "cli", executable = true},
		{rel_path = "ext/popup.js", data = transmute([]u8)string("console.log(1);"), part = "app"},
	}
	opts := pack.Linux_Options{
		arch = "x86_64",
		desktop_exec = "/usr/bin/sample-tool",
		bin_links = SAMPLE_LINKS[:],
		mtime = 1700000000,
	}
	return info, files, opts
}

@(test)
test_deb_structure :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	out_dir, derr := os.make_directory_temp(tmp_base, "onaz-deb-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer _ = os.remove_all(out_dir)
	defer free_all(context.temp_allocator)

	info, files, opts := sample_app()
	res, err := build_deb(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&res)
	testing.expect_value(t, err, pack.Error.None)
	testing.expect(t, res.written && res.size > 200, "deb written")
	testing.expect(t, strings.has_suffix(res.file_name, "_amd64.deb"), "amd64 suffix")

	raw, rerr := os.read_entire_file(res.path, context.temp_allocator)
	testing.expect(t, rerr == nil, "read deb")
	testing.expect_value(t, string(raw[:8]), "!<arch>\n")
	testing.expect(t, strings.contains(string(raw), "debian-binary"), "debian-binary member")
	testing.expect(t, strings.contains(string(raw), "control.tar.gz"), "control archive")
	testing.expect(t, strings.contains(string(raw), "data.tar.gz"), "data archive")
}

@(test)
test_rpm_structure :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	out_dir, derr := os.make_directory_temp(tmp_base, "onaz-rpm-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer _ = os.remove_all(out_dir)
	defer free_all(context.temp_allocator)

	info, files, opts := sample_app()
	res, err := build_rpm(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&res)
	testing.expect_value(t, err, pack.Error.None)
	testing.expect(t, strings.has_suffix(res.file_name, ".x86_64.rpm"), "rpm filename")

	raw, rerr := os.read_entire_file(res.path, context.temp_allocator)
	testing.expect(t, rerr == nil && len(raw) > 96 + 16, "read rpm")
	// Lead magic.
	testing.expect(t, raw[0] == 0xed && raw[1] == 0xab && raw[2] == 0xee && raw[3] == 0xdb, "rpm lead magic")
	// Signature header magic at offset 96.
	testing.expect(t, raw[96] == 0x8e && raw[97] == 0xad && raw[98] == 0xe8 && raw[99] == 0x01, "sig header magic")
	sig_nidx, _ := endian.get_u32(raw[104:108], .Big)
	sig_hsize, _ := endian.get_u32(raw[108:112], .Big)
	sig_end := 96 + 16 + int(sig_nidx) * 16 + int(sig_hsize)
	if sig_end % 8 != 0 {
		sig_end += 8 - (sig_end % 8)
	}
	testing.expect(t, raw[sig_end] == 0x8e && raw[sig_end + 1] == 0xad && raw[sig_end + 2] == 0xe8 && raw[sig_end + 3] == 0x01, "main header 8-byte aligned")

	// Decompress CPIO payload and verify SVR4 070701 + TRAILER!!!
	main_nidx, _ := endian.get_u32(raw[sig_end + 8:sig_end + 12], .Big)
	main_hsize, _ := endian.get_u32(raw[sig_end + 12:sig_end + 16], .Big)
	payload_off := sig_end + 16 + int(main_nidx) * 16 + int(main_hsize)
	cpio_out: [dynamic]u8
	defer delete(cpio_out)
	testing.expect(t, deflate.decompress_gzip_from_bytes(&cpio_out, raw[payload_off:]) == nil, "rpm gzip payload decompress")
	testing.expect_value(t, string(cpio_out[:6]), "070701")
	testing.expect(t, strings.contains(string(cpio_out[:]), "TRAILER!!!"), "rpm cpio trailer")
}

@(test)
test_tarball_gzip_and_run_roundtrip :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	out_dir, derr := os.make_directory_temp(tmp_base, "onaz-run-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer _ = os.remove_all(out_dir)
	defer free_all(context.temp_allocator)

	info, files, opts := sample_app()
	tgz_res, terr := build_tarball(info, files[:], opts, .Gzip, out_dir)
	defer pack.build_result_destroy(&tgz_res)
	testing.expect_value(t, terr, pack.Error.None)
	testing.expect(t, strings.has_suffix(tgz_res.file_name, ".tar.gz"), "tar.gz filename")

	run_res, rerr := build_run(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&run_res)
	testing.expect_value(t, rerr, pack.Error.None)
	testing.expect(t, strings.has_suffix(run_res.file_name, ".run"), "run filename")

	when ODIN_OS == .Linux {
		fake_home := strings.concatenate([]string{out_dir, "/home"}, context.temp_allocator)
		inst_dir := strings.concatenate([]string{out_dir, "/inst"}, context.temp_allocator)
		_ = os.make_directory_all(fake_home)
		// Test built-in POSIX shell installer --user --dir --quiet then --uninstall.
		st, out_b, err_b, perr := os.process_exec(os.Process_Desc{
			command = []string{"sh", run_res.path, "--user", "--dir", inst_dir, "--quiet"},
			env = []string{strings.concatenate([]string{"HOME=", fake_home}, context.temp_allocator), "PATH=/usr/bin:/bin"},
		}, context.temp_allocator)
		delete(out_b, context.temp_allocator)
		delete(err_b, context.temp_allocator)
		testing.expect(t, perr == nil && st.exit_code == 0, "run --user install succeeds")
		testing.expect(t, os.exists(strings.concatenate([]string{inst_dir, "/sample-tool"}, context.temp_allocator)), "installed binary exists")
		testing.expect(t, os.exists(strings.concatenate([]string{fake_home, "/.local/bin/sample-tool"}, context.temp_allocator)), "bin link exists")
		testing.expect(t, os.exists(strings.concatenate([]string{fake_home, "/.local/share/applications/sample-tool.desktop"}, context.temp_allocator)), "desktop entry exists")

		ust, uo, ue, uerr := os.process_exec(os.Process_Desc{
			command = []string{"sh", run_res.path, "--user", "--dir", inst_dir, "--uninstall", "--quiet"},
			env = []string{strings.concatenate([]string{"HOME=", fake_home}, context.temp_allocator), "PATH=/usr/bin:/bin"},
		}, context.temp_allocator)
		delete(uo, context.temp_allocator)
		delete(ue, context.temp_allocator)
		testing.expect(t, uerr == nil && ust.exit_code == 0, "run --uninstall succeeds")
		testing.expect(t, !os.exists(inst_dir), "uninstall removes install dir")
	}
}

@(test)
test_install_script_and_zstd_packages :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	out_dir, derr := os.make_directory_temp(tmp_base, "onaz-script-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer _ = os.remove_all(out_dir)
	defer free_all(context.temp_allocator)

	sopts := Script_Options{
		app_name = "Custom Tool",
		pkg_id = "custom-tool",
		default_base_url = "https://dl.custom.invalid/releases/latest",
		version_url_template = "https://dl.custom.invalid/releases/v@VERSION@",
		quit_command = "/usr/lib/custom-tool/custom-tool --quit",
	}
	script_path, serr := write_install_script(sopts, out_dir)
	defer delete(script_path)
	testing.expect_value(t, serr, pack.Error.None)

	sraw, rerr := os.read_entire_file(script_path, context.temp_allocator)
	testing.expect(t, rerr == nil, "read install.sh")
	stxt := string(sraw)
	testing.expect(t, strings.contains(stxt, "https://dl.custom.invalid/releases/latest"), "uses configurable URL")
	testing.expect(t, !strings.contains(stxt, "fastdownloadmanager") && !strings.contains(stxt, "Naz-Ovh"), "zero hardcoded app URLs")

	when ODIN_OS == .Linux {
		st, o, e, perr := os.process_exec(os.Process_Desc{command = []string{"sh", "-n", script_path}}, context.temp_allocator)
		delete(o, context.temp_allocator)
		delete(e, context.temp_allocator)
		testing.expect(t, perr == nil && st.exit_code == 0, "sh -n syntax valid")
	}

	if pack.zstd_available() {
		info, files, opts := sample_app()
		pac_res, perr := build_pacman(info, files[:], opts, out_dir)
		defer pack.build_result_destroy(&pac_res)
		testing.expect_value(t, perr, pack.Error.None)
		testing.expect(t, strings.has_suffix(pac_res.file_name, ".pkg.tar.zst"), "pacman zst suffix")

		tz_res, tzerr := build_tarball(info, files[:], opts, .Zstd, out_dir)
		defer pack.build_result_destroy(&tz_res)
		testing.expect_value(t, tzerr, pack.Error.None)
		testing.expect(t, strings.has_suffix(tz_res.file_name, ".tar.zst"), "tar.zst suffix")
	}
}

@(test)
test_appimage_with_stub_runtime :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	out_dir, derr := os.make_directory_temp(tmp_base, "onaz-appimg-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer _ = os.remove_all(out_dir)
	defer free_all(context.temp_allocator)

	info, files, opts := sample_app()
	opts.appimage_runtime = []u8{0x7f, 'E', 'L', 'F', 'A', 'I', 0x02, 0x00}
	res, err := build_appimage(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&res)
	testing.expect_value(t, err, pack.Error.None)
	testing.expect(t, strings.has_suffix(res.file_name, ".AppImage"), "AppImage suffix")

	raw, rerr := os.read_entire_file(res.path, context.temp_allocator)
	testing.expect(t, rerr == nil && len(raw) > 8 + 96, "read AppImage")
	sqfs_magic, _ := endian.get_u32(raw[8:12], .Little)
	testing.expect_value(t, sqfs_magic, u32(0x73717368))
}
