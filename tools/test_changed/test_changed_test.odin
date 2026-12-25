package main

import "core:mem/virtual"
import "core:os"
import "core:testing"

// Fixture is a throwaway collection: base <- middle <- top, and alone.
Fixture :: struct {
	arena: virtual.Arena,
	root:  string,
}

fixture_init :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	if !testing.expect_value(t, virtual.arena_init_growing(&f.arena), nil) {
		return false
	}
	root, err := os.make_directory_temp("", "onaz-test-changed-*", virtual.arena_allocator(&f.arena))
	f.root = root
	return testing.expect_value(t, err, nil) &&
		put(t, f, "lib/base", "base.odin", "package base\n") &&
		put(t, f, "lib/base", "base_test.odin", "package base\n") &&
		put(t, f, "lib/middle", "middle.odin", "package middle\nimport \"onaz:base\"\n") &&
		put(t, f, "lib/middle", "middle_test.odin", "package middle\n") &&
		put(t, f, "lib/top", "top.odin", "package top\nimport m \"../middle\"\n") &&
		put(t, f, "lib/top", "top_test.odin", "package top\n") &&
		put(t, f, "lib/alone", "alone.odin", "package alone\nimport \"core:fmt\"\n") &&
		put(t, f, "lib/alone", "alone_test.odin", "package alone\n") &&
		put(t, f, "lib/alone/testdata/deep", "case.txt", "one")
}

fixture_destroy :: proc(t: ^testing.T, f: ^Fixture) {
	testing.expect_value(t, os.remove_all(f.root), nil)
	virtual.arena_destroy(&f.arena)
}

put :: proc(t: ^testing.T, f: ^Fixture, dir, name, text: string) -> bool {
	allocator := virtual.arena_allocator(&f.arena)
	folder, folder_err := os.join_path({f.root, dir}, allocator)
	path, path_err := os.join_path({folder, name}, allocator)
	testing.expect(t, folder_err == nil && path_err == nil)
	if err := os.make_directory_all(folder); err != nil && err != .Exist {
		return testing.expect_value(t, err, nil)
	}
	return testing.expect_value(t, os.write_entire_file(path, text), nil)
}

scan :: proc(t: ^testing.T, f: ^Fixture, toolchain := "v1") -> []Package {
	allocator := virtual.arena_allocator(&f.arena)
	pkgs, err := scan_packages(f.root, allocator)
	testing.expect_value(t, err, nil)
	fingerprint_packages(pkgs, toolchain, allocator)
	return pkgs
}

// expect_changed compares two scans; want is ordered alone, base, middle, top.
expect_changed :: proc(t: ^testing.T, before, after: []Package, want: [4]bool, loc := #caller_location) {
	if !testing.expect(t, len(before) == 4 && len(after) == 4, loc = loc) {
		return
	}
	for changed, i in want {
		testing.expect_value(t, before[i].fingerprint != after[i].fingerprint, changed, loc = loc)
	}
}

@(test)
test_change_reaches_importers_only :: proc(t: ^testing.T) {
	f: Fixture
	defer fixture_destroy(t, &f)
	if !fixture_init(t, &f) {
		return
	}
	before := scan(t, &f)
	expect_changed(t, before, scan(t, &f), {})
	expect_changed(t, before, scan(t, &f, "v2"), {true, true, true, true})

	put(t, &f, "lib/base", "base.odin", "package base\nx :: 1\n")
	expect_changed(t, before, scan(t, &f), {false, true, true, true})
	put(t, &f, "lib/base", "base.odin", "package base\n")
	expect_changed(t, before, scan(t, &f), {})

	put(t, &f, "lib/top", "extra.odin", "package top\n")
	expect_changed(t, before, scan(t, &f), {false, false, false, true})
}

@(test)
test_change_in_test_data :: proc(t: ^testing.T) {
	f: Fixture
	defer fixture_destroy(t, &f)
	if !fixture_init(t, &f) {
		return
	}
	before := scan(t, &f)
	put(t, &f, "lib/alone/testdata/deep", "case.txt", "two")
	expect_changed(t, before, scan(t, &f), {true, false, false, false})
}

@(test)
test_record_round_trip_and_damage :: proc(t: ^testing.T) {
	f: Fixture
	defer fixture_destroy(t, &f)
	if !fixture_init(t, &f) {
		return
	}
	path, path_err := os.join_path({f.root, "record"}, virtual.arena_allocator(&f.arena))
	testing.expect_value(t, path_err, nil)

	pkgs := scan(t, &f)
	testing.expect_value(t, load_record(path, pkgs), nil)
	testing.expect(t, is_changed(pkgs[0]), "no record means untested")
	pkgs[0].passed = pkgs[0].fingerprint
	pkgs[1].passed = pkgs[1].fingerprint
	testing.expect_value(t, save_record(path, pkgs), nil)

	again := scan(t, &f)
	testing.expect_value(t, load_record(path, again), nil)
	testing.expect(t, !is_changed(again[0]) && !is_changed(again[1]))
	testing.expect(t, is_changed(again[2]) && is_changed(again[3]))

	testing.expect_value(t, os.write_entire_file(path, "zz\n\nnot a digest lib/alone\n"), nil)
	damaged := scan(t, &f)
	testing.expect_value(t, load_record(path, damaged), nil)
	testing.expect(t, is_changed(damaged[0]) && is_changed(damaged[1]))
}
