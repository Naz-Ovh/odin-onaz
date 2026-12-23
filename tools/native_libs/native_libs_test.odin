package main

import "core:compress/deflate"
import "core:crypto/hash"
import "core:encoding/endian"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

Test_Entry :: struct {
	name:     string,
	data:     string,
	typeflag: u8,
}

// append_entry appends one ustar header block and its padded data.
append_entry :: proc(out: ^[dynamic]u8, entry: Test_Entry) {
	header: [512]u8
	copy(header[0:100], entry.name)
	copy(header[100:108], "0000644")
	copy(header[108:116], "0000000")
	copy(header[116:124], "0000000")
	fmt.bprintf(header[124:135], "%011o", len(entry.data))
	copy(header[136:147], "00000000000")
	header[156] = entry.typeflag
	copy(header[257:265], "ustar\x0000")
	copy(header[148:156], "        ")
	sum := 0
	for b in header {
		sum += int(b)
	}
	fmt.bprintf(header[148:154], "%06o", sum)
	header[154] = 0
	append(out, ..header[:])
	append(out, entry.data)
	for len(out) % 512 != 0 {
		append(out, 0)
	}
}

// make_tar builds an archive shaped like GitHub's: a pax global header first.
make_tar :: proc(entries: []Test_Entry) -> [dynamic]u8 {
	out: [dynamic]u8
	append_entry(&out, {name = "pax_global_header", data = "15 comment=abc\n", typeflag = 'g'})
	for entry in entries {
		append_entry(&out, entry)
	}
	for _ in 0 ..< 1024 {
		append(&out, 0)
	}
	return out
}

make_temp :: proc(t: ^testing.T) -> string {
	dir, err := os.make_directory_temp("", "native_libs_test_*", context.allocator)
	testing.expect_value(t, err, nil)
	return dir
}

remove_temp :: proc(t: ^testing.T, dir: string) {
	testing.expect_value(t, os.remove_all(dir), nil)
	delete(dir)
}

expect_file :: proc(t: ^testing.T, path, expected: string) {
	data, err := os.read_entire_file(path, context.allocator)
	defer delete(data)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(data), expected)
}

GOOD_ENTRIES := [?]Test_Entry{
	{name = "top/", typeflag = '5'},
	{name = "top/a.c", data = "int a;\n", typeflag = '0'},
	{name = "top/include/", typeflag = '5'},
	{name = "top/include/a.h", data = "#pragma once\n", typeflag = '0'},
	{name = "top/deep/er/b.c", data = "int b;\n", typeflag = '0'},
}

@(test)
test_extracts_and_strips_top_folder :: proc(t: ^testing.T) {
	temp := make_temp(t)
	defer remove_temp(t, temp)
	dest := strings.concatenate({temp, "/vendor/src-1"})
	defer delete(dest)
	leftover := strings.concatenate({temp, "/vendor/.src-1.partial"})
	defer delete(leftover)
	stale := strings.concatenate({leftover, "/a.c"})
	defer delete(stale)
	testing.expect_value(t, os.make_directory_all(leftover), nil)
	testing.expect_value(t, os.write_entire_file(stale, "stale"), nil)

	data := make_tar(GOOD_ENTRIES[:])
	defer delete(data)
	testing.expect_value(t, extract_tar(data[:], dest), nil)

	for entry in GOOD_ENTRIES {
		if entry.typeflag != '0' {
			continue
		}
		path := strings.concatenate({dest, "/", entry.name[len("top/"):]})
		defer delete(path)
		expect_file(t, path, entry.data)
	}
	testing.expect(t, !os.exists(leftover))
}

@(test)
test_rejects_unsafe_entries :: proc(t: ^testing.T) {
	temp := make_temp(t)
	defer remove_temp(t, temp)
	dest := strings.concatenate({temp, "/src"})
	defer delete(dest)
	partial := strings.concatenate({temp, "/.src.partial"})
	defer delete(partial)

	Case :: struct {
		entry: Test_Entry,
		err:   Install_Error,
	}
	cases := [?]Case{
		{{name = "top/../evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "../evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "/etc/evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "top\\evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "C:/evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "top/C:evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "top//evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "top/./evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "other/evil", typeflag = '0'}, .Unsafe_Entry},
		{{name = "loose", typeflag = '0'}, .Unsafe_Entry},
		{{name = "top/hard", typeflag = '1'}, .Unsupported_Entry},
		{{name = "top/soft", typeflag = '2'}, .Unsupported_Entry},
		{{name = "top/dev", typeflag = '3'}, .Unsupported_Entry},
		{{name = "top/fifo", typeflag = '6'}, .Unsupported_Entry},
	}
	for c in cases {
		data := make_tar({{name = "top/ok", data = "ok", typeflag = '0'}, c.entry})
		defer delete(data)
		err := extract_tar(data[:], dest)
		testing.expectf(t, err == Error(c.err), "%q: got %v", c.entry.name, err)
		testing.expect(t, !os.exists(dest))
		testing.expect(t, !os.exists(partial))
	}
}

@(test)
test_install_verifies_before_writing :: proc(t: ^testing.T) {
	temp := make_temp(t)
	defer remove_temp(t, temp)
	vendor := strings.concatenate({temp, "/vendor"})
	defer delete(vendor)
	dest := strings.concatenate({vendor, "/src"})
	defer delete(dest)

	data := make_tar(GOOD_ENTRIES[:])
	defer delete(data)
	gz: [dynamic]u8
	defer delete(gz)
	testing.expect_value(t, deflate.compress_gzip(&gz, data[:]), nil)

	wrong := strings.repeat("0", 64)
	defer delete(wrong)
	testing.expect_value(t, install_archive(gz[:], wrong, dest), Error(Install_Error.Checksum_Mismatch))
	testing.expect(t, !os.exists(vendor))

	digest: [32]u8
	sum, hex_err := hex.encode(hash.hash_bytes_to_buffer(.SHA256, data[:], digest[:]))
	defer delete(sum)
	testing.expect_value(t, hex_err, nil)

	// The size comes from the gzip trailer; a false one never reaches disk.
	size, size_err := unpacked_size(gz[:])
	testing.expect_value(t, size_err, nil)
	testing.expect_value(t, size, len(data))
	trailer := gz[len(gz) - 4:]
	testing.expect(t, endian.put_u32(trailer, .Little, u32(len(data) - 1)))
	testing.expect(t, install_archive(gz[:], string(sum), dest) != nil)
	testing.expect(t, endian.put_u32(trailer, .Little, max(u32)))
	testing.expect_value(t, install_archive(gz[:], string(sum), dest), Error(Install_Error.Archive_Too_Large))
	testing.expect_value(t, install_archive(gz[:3], string(sum), dest), Error(Install_Error.Invalid_Gzip))
	testing.expect(t, !os.exists(vendor))

	testing.expect(t, endian.put_u32(trailer, .Little, u32(len(data))))
	testing.expect_value(t, install_archive(gz[:], string(sum), dest), nil)
	testing.expect(t, os.exists(dest))
}

// Every binding must let the app's linker drop the C code it does not reach.
@(test)
test_bindings_drop_unused_c_code :: proc(t: ^testing.T) {
	root :: #directory + "/../../"
	for pin in PINS {
		script_path := strings.concatenate({root, pin.build_sh})
		defer delete(script_path)
		script, script_err := os.read_entire_file(script_path, context.allocator)
		defer delete(script)
		testing.expectf(t, script_err == nil, "%s: cannot read %s: %v", pin.target, script_path, script_err)
		testing.expectf(
			t,
			strings.contains(string(script), "-O2 -ffunction-sections -fdata-sections"),
			"%s: %s must build with -ffunction-sections -fdata-sections",
			pin.target,
			pin.build_sh,
		)

		ffi_path := strings.concatenate({root, strings.trim_suffix(pin.build_sh, "build_lib.sh"), "ffi_linux.odin"})
		defer delete(ffi_path)
		ffi, ffi_err := os.read_entire_file(ffi_path, context.allocator)
		defer delete(ffi)
		testing.expectf(t, ffi_err == nil, "%s: cannot read %s: %v", pin.target, ffi_path, ffi_err)
		testing.expectf(
			t,
			strings.contains(string(ffi), `@(extra_linker_flags="-Wl,--gc-sections")`),
			"%s: ffi_linux.odin must pass --gc-sections",
			pin.target,
		)
	}
}
