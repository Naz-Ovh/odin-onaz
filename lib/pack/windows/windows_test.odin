// Offscreen tests for onaz:pack/windows (CFB v3, MSZIP CAB round-trip,
// MSI catalog/streams, native & embedded UI MSI builds).
package pack_windows

import "core:compress/deflate"
import "core:encoding/endian"
import "core:os"
import "core:strings"
import "core:testing"
import pack "onaz:pack/core"

@(test)
test_cfb_header_and_ministream :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	big := make([]u8, 5000, context.temp_allocator)
	for i in 0 ..< len(big) {
		big[i] = u8(i & 0xff)
	}
	s1_name := msi_encode_name("Small", false)
	s2_name := msi_encode_name("Large", false)
	streams := [2]Cfb_Stream{
		{name = s1_name, data = transmute([]u8)string("mini-payload")},
		{name = s2_name, data = big},
	}
	cfb, err := cfb_write(streams[:], MSI_CLSID)
	defer delete(cfb)
	testing.expect_value(t, err, pack.Error.None)
	testing.expect(t, len(cfb) >= 512 * 3 && len(cfb) % 512 == 0, "512-byte sector aligned")
	sig := [8]u8{0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1}
	testing.expect(t, strings.compare(string(cfb[:8]), string(sig[:])) == 0, "CFB magic")

	dir_start, _ := endian.get_u32(cfb[48:52], .Little)
	dir_off := (int(dir_start) + 1) * CFB_SECTOR
	testing.expect_value(t, cfb[dir_off + 66], u8(5))
	testing.expect(t, strings.compare(string(cfb[dir_off + 80:dir_off + 96]), string(MSI_CLSID[:])) == 0, "Root CLSID")
}

@(test)
test_cab_mszip_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	big := make([]u8, 45_000, context.temp_allocator)
	for i in 0 ..< len(big) {
		big[i] = u8((i * 19 + (i >> 7)) & 0xff)
	}
	small := transmute([]u8)string("cabinet small text\n")
	entries := [2]Cab_Entry{
		{name = "F0_small.txt", data = small},
		{name = "F1_big.bin", data = big},
	}
	dd, dt := cab_dos_time(2026, 12, 14, 10, 30)
	cab, err := cab_write(entries[:], dd, dt)
	defer delete(cab)
	testing.expect_value(t, err, pack.Error.None)
	testing.expect_value(t, string(cab[:4]), "MSCF")

	data_start, _ := endian.get_u32(cab[36:40], .Little)
	n_blocks, _ := endian.get_u16(cab[40:42], .Little)
	comp_type, _ := endian.get_u16(cab[42:44], .Little)
	testing.expect_value(t, n_blocks, u16(2))
	testing.expect_value(t, comp_type, CAB_MSZIP)

	rebuilt := make([dynamic]u8, 0, len(small) + len(big), context.temp_allocator)
	pos := int(data_start)
	for _ in 0 ..< int(n_blocks) {
		cb_data, _ := endian.get_u16(cab[pos + 4:pos + 6], .Little)
		cb_uncomp, _ := endian.get_u16(cab[pos + 6:pos + 8], .Little)
		blk := cab[pos + 8:pos + 8 + int(cb_data)]
		testing.expect_value(t, string(blk[:2]), "CK")
		dec: [dynamic]u8
		defer delete(dec)
		derr := deflate.decompress_raw_from_bytes(&dec, blk[2:])
		testing.expect(t, derr == nil && len(dec) == int(cb_uncomp), "MSZIP block decompress")
		append(&rebuilt, ..dec[:])
		pos += 8 + int(cb_data)
	}
	testing.expect_value(t, len(rebuilt), len(small) + len(big))
	testing.expect(t, strings.compare(string(rebuilt[:len(small)]), string(small)) == 0, "small file roundtrip")
	testing.expect(t, strings.compare(string(rebuilt[len(small):]), string(big)) == 0, "big file roundtrip")
}

@(test)
test_build_msi_native_and_embedded :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	out_dir, derr := os.make_directory_temp(tmp_base, "onaz-msi-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer _ = os.remove_all(out_dir)
	defer free_all(context.temp_allocator)

	info := pack.App_Info{
		name = "Sample App",
		id = "sample-app",
		version = "1.2.3",
		summary = "Sample Windows installer payload",
		publisher = "Example Org",
		icon_ico = []u8{0, 0, 1, 0, 1, 0, 16, 16, 0, 0, 1, 0, 32, 0},
	}
	files := [2]pack.File_Entry{
		{rel_path = "sample-app.exe", data = transmute([]u8)string("MZ-APP"), part = "App", executable = true},
		{rel_path = "assets/config.json", data = transmute([]u8)string("{\"ok\":true}\n"), part = "App"},
	}
	steps := [2]string{"1. Open Example.", "2. Enable Integration."}
	feats := [1]Feature_Spec{
		{id = "App", title = "Application", description = "Core files and browser support.", checkbox_prop = "INSTALLAPP", default_on = true},
	}
	opts := Windows_Options{
		upgrade_code = "{11111111-2222-3333-4444-555555555555}",
		file_prefix = "SampleApp",
		app_exe_rel = "sample-app.exe",
		features = feats[:],
		create_shortcuts = true,
		quit_args = "--quit",
		done_steps_heading = "Setup complete",
		done_steps = steps[:],
		keep_existing = true,
		mtime = 1700000000,
	}

	r1, e1 := build_msi(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&r1)
	testing.expect_value(t, e1, pack.Error.None)
	testing.expect(t, r1.written && strings.has_suffix(r1.file_name, "-x64.msi"), "native UI MSI written")

	// Second call with keep_existing returns written=false cleanly.
	r2, e2 := build_msi(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&r2)
	testing.expect_value(t, e2, pack.Error.None)
	testing.expect(t, !r2.written && r2.sha256 == r1.sha256, "deterministic keep_existing")

	// With optional embedded UI DLL: distinct build_id and valid CFB output.
	opts.embedded_ui_dll = transmute([]u8)string("MZ-UI-DLL")
	r3, e3 := build_msi(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&r3)
	testing.expect_value(t, e3, pack.Error.None)
	testing.expect(t, r3.written && r3.build_id != r1.build_id, "embedded UI alters build_id")

	raw, rerr := os.read_entire_file(r3.path, context.temp_allocator)
	testing.expect(t, rerr == nil && len(raw) > 2048, "read MSI")
	sig := [8]u8{0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1}
	testing.expect(t, strings.compare(string(raw[:8]), string(sig[:])) == 0, "MSI CFB signature")
}

@(test)
test_pwsh_script_and_windows_manifest :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	out_dir, derr := os.make_directory_temp(tmp_base, "onaz-pwsh-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer _ = os.remove_all(out_dir)
	defer free_all(context.temp_allocator)

	info := pack.App_Info{name = "Custom Tool", id = "custom-tool", version = "1.0.0"}
	files := [1]pack.File_Entry{{rel_path = "custom.exe", data = transmute([]u8)string("MZ"), part = "App", executable = true}}
	opts := Windows_Options{
		upgrade_code = "{11111111-2222-3333-4444-555555555555}",
		manifest_file = "windows-manifest.json",
	}
	res, err := build_msi(info, files[:], opts, out_dir)
	defer pack.build_result_destroy(&res)
	testing.expect_value(t, err, pack.Error.None)

	man_raw, merr := os.read_entire_file(strings.concatenate([]string{out_dir, "/windows-manifest.json"}, context.temp_allocator), context.temp_allocator)
	testing.expect(t, merr == nil, "windows-manifest.json written")
	man_txt := string(man_raw)
	testing.expect(t, strings.contains(man_txt, "\"msi\"") && strings.contains(man_txt, res.file_name), "manifest contains msi entry")

	spath, serr := write_pwsh_script(Pwsh_Script_Options{
		app_name = "Custom Tool",
		pkg_id = "custom-tool",
		upgrade_code = opts.upgrade_code,
		default_base_url = "https://dl.custom.invalid/win",
		version_url_template = "https://dl.custom.invalid/win/v@VERSION@",
		manifest_file = "windows-manifest.json",
	}, out_dir)
	defer delete(spath)
	testing.expect_value(t, serr, pack.Error.None)

	ps_raw, perr := os.read_entire_file(spath, context.temp_allocator)
	testing.expect(t, perr == nil, "install.ps1 written")
	ps_txt := string(ps_raw)
	testing.expect(t, strings.contains(ps_txt, "#Requires -Version 7.0"), "requires pwsh 7")
	testing.expect(t, strings.contains(ps_txt, "https://dl.custom.invalid/win"), "configurable url")
	testing.expect(t, strings.contains(ps_txt, "Get-FileHash") && strings.contains(ps_txt, "msiexec.exe"), "hash + msiexec")
	testing.expect(t, !strings.contains(ps_txt, "fastdownloadmanager") && !strings.contains(ps_txt, "Naz-Ovh"), "zero hardcoded app URLs")
}
