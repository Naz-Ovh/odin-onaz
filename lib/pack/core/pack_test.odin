package pack_core

import "core:compress/deflate"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_digests_and_build_id :: proc(t: ^testing.T) {
	// Known empty SHA-256 and MD5 vectors.
	s256, err1 := sha256_hex(nil)
	defer delete(s256)
	testing.expect_value(t, err1, Error.None)
	testing.expect_value(t, s256, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

	m5, err2 := md5_hex(transmute([]u8)string("abc"))
	defer delete(m5)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, m5, "900150983cd24fb0d6963f7d28e17f72")

	f1 := File_Entry{rel_path = "a.bin", data = transmute([]u8)string("hello"), part = "app", executable = true}
	f2 := File_Entry{rel_path = "b.txt", data = transmute([]u8)string("world"), part = "app"}
	id_a, ea := compute_build_id("1.0.0", []File_Entry{f1, f2})
	defer delete(id_a)
	id_b, eb := compute_build_id("1.0.0", []File_Entry{f2, f1})
	defer delete(id_b)
	testing.expect_value(t, ea, Error.None)
	testing.expect_value(t, eb, Error.None)
	testing.expect_value(t, len(id_a), 9)
	testing.expect_value(t, id_a, id_b) // Order-independent!

	f2_mod := File_Entry{rel_path = "b.txt", data = transmute([]u8)string("world!"), part = "app"}
	id_c, ec := compute_build_id("1.0.0", []File_Entry{f1, f2_mod})
	defer delete(id_c)
	testing.expect_value(t, ec, Error.None)
	testing.expect(t, id_a != id_c, "content change updates build_id")
}

@(test)
test_tar_ar_cpio_and_gzip :: proc(t: ^testing.T) {
	// POSIX ustar tar including >100-byte path split and symlink.
	long_path := strings.concatenate([]string{
		"usr/lib/sample-app/extension/chromium/very/nested/directory/structure/that/exceeds/one/hundred/",
		"characters/for/prefix/split/popup.js",
	})
	defer delete(long_path)

	entries := []Tar_Entry{
		{path = "usr/", kind = .Dir, mode = 0o755, mtime = 1700000000},
		{path = long_path, kind = .File, mode = 0o644, mtime = 1700000000, data = transmute([]u8)string("console.log(1);")},
		{path = "usr/bin/app", kind = .Symlink, mode = 0o777, mtime = 1700000000, link_target = "../lib/sample-app/app"},
	}
	tar_bytes, terr := tar_write(entries)
	defer delete(tar_bytes)
	testing.expect_value(t, terr, Error.None)
	testing.expect(t, len(tar_bytes) >= 512 * 5 && len(tar_bytes) % 512 == 0, "tar aligned to 512")

	// Gzip compress & decompress round-trip.
	gz, gerr := gzip_compress(tar_bytes)
	defer delete(gz)
	testing.expect_value(t, gerr, Error.None)
	out_buf: [dynamic]u8
	defer delete(out_buf)
	derr := deflate.decompress_gzip_from_bytes(&out_buf, gz)
	testing.expect(t, derr == nil, "gzip round-trip decompress")
	testing.expect_value(t, string(out_buf[:]), string(tar_bytes))

	// `ar` archive with odd-length member padding.
	members := []Ar_Member{
		{name = "odd.txt", data = transmute([]u8)string("abc")},
		{name = "even.txt", data = transmute([]u8)string("wxyz")},
	}
	ar_bytes, aerr := ar_write(members, 1700000000)
	defer delete(ar_bytes)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, string(ar_bytes[:8]), "!<arch>\n")
	// 8 + (60 + 3 + 1 pad) + (60 + 4) = 136 bytes.
	testing.expect_value(t, len(ar_bytes), 136)

	// SVR4 newc CPIO archive.
	cpio_entries := []Cpio_Entry{
		{path = "./usr", mode = 0o755, mtime = 1700000000, is_dir = true},
		{path = "./usr/bin/a", mode = 0o755, mtime = 1700000000, data = transmute([]u8)string("hi")},
		{path = "./usr/bin/b", mode = 0o777, mtime = 1700000000, link_target = "a"},
	}
	cpio_bytes, cerr := cpio_newc_write(cpio_entries)
	defer delete(cpio_bytes)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, string(cpio_bytes[:6]), "070701")
	testing.expect(t, len(cpio_bytes) % 4 == 0, "cpio 4-byte aligned")
	testing.expect(t, strings.contains(string(cpio_bytes), "TRAILER!!!"), "cpio trailer")
}

@(test)
test_glibc_detection_and_tree :: proc(t: ^testing.T) {
	elf := transmute([]u8)string("\x7fELF\x00GLIBC_2.2.5\x00GLIBC_2.34\x00GLIBC_2.31\x00")
	files := []File_Entry{
		{rel_path = "app", data = elf, part = "app", executable = true},
		{rel_path = "cli", data = transmute([]u8)string("script"), part = "cli", executable = true},
	}
	floor, gerr := detect_glibc_floor(files)
	defer delete(floor)
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, floor, "2.34")

	info := App_Info{
		id = "sample-app",
		name = "Sample App",
		version = "1.2.3",
		summary = "Demo app",
		icon_svg = transmute([]u8)string("<svg/>"),
		categories = []string{"Utility"},
	}
	opts := Linux_Options{
		desktop_exec = "/usr/bin/app",
		bin_links = []Bin_Link{{name = "app", target_rel = "app"}},
	}
	tree, terr := build_linux_tree(info, files, opts)
	defer tree_destroy(tree)
	testing.expect_value(t, terr, Error.None)

	has_bin_link := false
	has_desktop := false
	has_icon := false
	has_parent_dir := false
	for e in tree {
		if e.path == "usr/bin/app" && e.symlink == "../lib/sample-app/app" {
			has_bin_link = true
		}
		if e.path == "usr/share/applications/sample-app.desktop" {
			has_desktop = true
		}
		if e.path == "usr/share/icons/hicolor/scalable/apps/sample-app.svg" {
			has_icon = true
		}
		if e.path == "usr/lib/sample-app" && e.is_dir {
			has_parent_dir = true
		}
	}
	testing.expect(t, has_bin_link && has_desktop && has_icon && has_parent_dir, "linux tree complete")
}

@(test)
test_manifest_upsert :: proc(t: ^testing.T) {
	tmp_base, terr := os.temp_directory(context.temp_allocator)
	testing.expect(t, terr == nil, "temp_directory")
	dir, derr := os.make_directory_temp(tmp_base, "onaz-pack-man-*", context.temp_allocator)
	testing.expect(t, derr == nil, "make_directory_temp")
	defer free_all(context.temp_allocator)
	defer _ = os.remove_all(dir)

	parts := make(map[string]Part_Stats, 2, context.temp_allocator)
	parts["app"] = {size = 100, files = 2}
	e1 := manifest_upsert(dir, "", "1.0.0-abc", "2.31", "x86_64", "deb", Artifact_Meta{
		file = "app_1.0.0.deb", version = "1.0.0.abc-1", sha256 = "deadbeef", size = 50,
	}, parts)
	testing.expect_value(t, e1, Error.None)

	e2 := manifest_upsert(dir, "", "1.0.0-abc", "2.31", "x86_64", "rpm", Artifact_Meta{
		file = "app-1.0.0.rpm", version = "1.0.0.abc-1", sha256 = "cafebabe", size = 60,
	})
	testing.expect_value(t, e2, Error.None)

	mpath := strings.concatenate([]string{dir, "/linux-manifest.json"}, context.temp_allocator)
	bytes, rerr := os.read_entire_file(mpath, context.temp_allocator)
	testing.expect(t, rerr == nil, "read manifest")
	txt := string(bytes)
	testing.expect(t, strings.contains(txt, "\"deb\":"), "keeps deb entry")
	testing.expect(t, strings.contains(txt, "\"rpm\":"), "adds rpm entry")
	testing.expect(t, strings.contains(txt, "\"parts\":"), "keeps parts")
}
