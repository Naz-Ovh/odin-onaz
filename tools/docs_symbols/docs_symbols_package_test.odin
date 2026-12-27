// Tests for lookup, missing lists, reference facts and exports.
package docs_symbols

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import vmem "core:mem/virtual"

@(private)
make_lookup_lib :: proc(t: ^testing.T) -> (root: string, lib_root: string, ok: bool) {
	fixture_root, rok := new_fixture_root(t)
	if !rok {
		return "", "", false
	}
	root = fixture_root
	a_src := "package pkga\n\n// param returns the a value.\nparam :: proc() -> string { return \"a\" }\n"
	b_src := "package pkgb\n\n// param returns the b value.\nparam :: proc() -> string { return \"b\" }\n"
	if !write_fixture_file(t, root, "lib/pkga/a.odin", a_src) {
		return root, "", false
	}
	if !write_fixture_file(t, root, "lib/pkgb/b.odin", b_src) {
		return root, "", false
	}
	lib_path, jerr := filepath.join({root, "lib"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build lib path")
		return root, "", false
	}
	return root, lib_path, true
}

@(test)
test_name_lookup_and_near :: proc(t: ^testing.T) {
	root, lib_root, ok := make_lookup_lib(t)
	if !ok {
		cleanup_fixture_root(root)
		return
	}
	defer cleanup_fixture_root(root)
	defer delete(lib_root, context.allocator)
	loaded, errs := load_library(lib_root)
	defer loaded_destroy(&loaded)
	testing.expect_value(t, len(errs), 0)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	// package.name
	found, _, near := resolve_symbol_query(loaded.packages, "pkga.param", alloc)
	testing.expect_value(t, len(found), 1)
	testing.expect_value(t, len(near), 0)
	// onaz:package.name
	found2, _, _ := resolve_symbol_query(loaded.packages, "onaz:pkga.param", alloc)
	testing.expect_value(t, len(found2), 1)
	// bare name lists all matches
	found3, _, _ := resolve_symbol_query(loaded.packages, "param", alloc)
	testing.expect_value(t, len(found3), 2)
	// unknown name gives near names
	found4, pkg_found, near4 := resolve_symbol_query(loaded.packages, "pkga.paran", alloc)
	testing.expect_value(t, len(found4), 0)
	testing.expect(t, pkg_found)
	has_param := false
	for name in near4 {
		if name == "param" {
			has_param = true
		}
	}
	testing.expect(t, has_param)
	testing.expect(t, len(near4) <= 5)
	// package query by base name and path
	pkgs := packages_for_query(loaded.packages, "pkgb", alloc)
	testing.expect_value(t, len(pkgs), 1)
}

@(test)
test_missing_list :: proc(t: ^testing.T) {
	root, ok := new_fixture_root(t)
	if !ok {
		return
	}
	defer cleanup_fixture_root(root)
	src := "package pkg\n\n// documented does things.\ndocumented :: proc() {}\n\nbare_one :: proc() {}\n"
	// lines: 1 package, 2 blank, 3 comment, 4 documented, 5 blank, 6 bare_one
	write_fixture_file(t, root, "pkg/b.odin", src)
	pkg_dir, jerr := filepath.join({root, "pkg"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build package dir")
		return
	}
	defer delete(pkg_dir, context.allocator)
	pkg, _ := load_package_dir(pkg_dir, "pkg", "lib")
	defer package_symbols_destroy(&pkg)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	lines := missing_lines(&pkg, alloc)
	testing.expect_value(t, len(lines), 1)
	if len(lines) == 1 {
		testing.expect_value(t, lines[0], "lib/pkg/b.odin:6 bare_one")
	}
	list := render_missing_list(&pkg, alloc)
	testing.expect(t, strings.contains(list, "lib/pkg/b.odin:6 bare_one"))
	all := render_symbols_list(&pkg, alloc)
	testing.expect(t, strings.contains(all, "documented: Does things."))
	testing.expect(t, strings.contains(all, "bare_one"))
}

@(private)
reference_fixture_pkg :: proc(t: ^testing.T, root: string) -> (pkg: Package_Symbols, ok: bool) {
	src := "package pkg\n\n// main_proc does the main job.\nmain_proc :: proc(c: int) -> bool { return true }\n\n// adv_proc does advanced work.\nadv_proc :: proc() {}\n\nhelper :: proc() {}\n\nother :: proc() {}\n"
	write_fixture_file(t, root, "pkg/x.odin", src)
	pkg_dir, jerr := filepath.join({root, "pkg"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build package dir")
		return {}, false
	}
	defer delete(pkg_dir, context.allocator)
	loaded_pkg, _ := load_package_dir(pkg_dir, "pkg", "lib")
	return loaded_pkg, true
}

@(test)
test_reference_yaml_groups_and_extras :: proc(t: ^testing.T) {
	root, ok := new_fixture_root(t)
	if !ok {
		return
	}
	defer cleanup_fixture_root(root)
	pkg, pok := reference_fixture_pkg(t, root)
	if !pok {
		return
	}
	defer package_symbols_destroy(&pkg)
	yaml_text := "package: onaz:pkg\ngroups:\n  - title: Main\n    names: [main_proc]\nadvanced: [adv_proc]\ninternal: [helper]\nsymbols:\n  main_proc:\n    use: \"pkg.main_proc(3) or_return\"\n    trap:\n      wrong: \"pkg.main_proc(nil)\"\n      right: \"pkg.main_proc(c)\"\n      why: \"c is checked inside.\"\n"
	write_fixture_file(t, root, "ref/reference.yaml", yaml_text)
	ref_path, jerr := filepath.join({root, "ref", "reference.yaml"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build ref path")
		return
	}
	defer delete(ref_path, context.allocator)
	alloc := package_allocator(&pkg)
	ref, ref_errs := load_reference_file(ref_path, alloc)
	testing.expect_value(t, len(ref_errs), 0)
	testing.expect_value(t, ref.package_path, "pkg")
	apply_errs := apply_reference(&pkg, &ref)
	testing.expect_value(t, len(apply_errs), 0)
	main_sym := must_package_symbol(t, &pkg, "main_proc")
	if main_sym != nil {
		testing.expect_value(t, main_sym.group, "main")
		testing.expect_value(t, main_sym.comment.use_text, "pkg.main_proc(3) or_return")
		testing.expect(t, main_sym.has_trap)
		testing.expect_value(t, main_sym.trap_why, "c is checked inside.")
	}
	adv := must_package_symbol(t, &pkg, "adv_proc")
	if adv != nil {
		testing.expect_value(t, adv.group, "advanced")
	}
	helper := must_package_symbol(t, &pkg, "helper")
	if helper != nil {
		testing.expect_value(t, helper.group, "internal")
	}
	other := must_package_symbol(t, &pkg, "other")
	if other != nil {
		testing.expect_value(t, other.group, "main")
	}
	ordered := ordered_symbols(&pkg, alloc)
	testing.expect_value(t, len(ordered), 4)
	if len(ordered) == 4 {
		testing.expect_value(t, ordered[0].name, "main_proc")
		testing.expect_value(t, ordered[3].name, "helper")
	}
	// Rendered entry carries the trap.
	text := render_symbol(&pkg, main_sym, alloc)
	testing.expect(t, strings.contains(text, "pkg.main_proc"))
	testing.expect(t, strings.contains(text, "Wrong: pkg.main_proc(nil)"))
	testing.expect(t, strings.contains(text, "Why: c is checked inside."))
	testing.expect(t, strings.contains(text, "Does"))
}

@(test)
test_reference_yaml_errors :: proc(t: ^testing.T) {
	root, ok := new_fixture_root(t)
	if !ok {
		return
	}
	defer cleanup_fixture_root(root)
	pkg, pok := reference_fixture_pkg(t, root)
	if !pok {
		return
	}
	defer package_symbols_destroy(&pkg)
	bad_yaml := "package: onaz:pkg\ngroups:\n  - title: Main\n    names: [no_such_name]\n"
	write_fixture_file(t, root, "ref/bad.yaml", bad_yaml)
	bad_path, jerr := filepath.join({root, "ref", "bad.yaml"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build bad path")
		return
	}
	defer delete(bad_path, context.allocator)
	alloc := package_allocator(&pkg)
	ref, ref_errs := load_reference_file(bad_path, alloc)
	testing.expect_value(t, len(ref_errs), 0)
	apply_errs := apply_reference(&pkg, &ref)
	testing.expect(t, len(apply_errs) > 0)
	found_needle := false
	for err in apply_errs {
		if strings.contains(err, "no_such_name") {
			found_needle = true
		}
	}
	testing.expect(t, found_needle)
	// checked list parses and normalizes.
	write_fixture_file(t, root, "checked.yaml", "packages:\n  - onaz:pkg\n  - other/lib\n")
	checked_path, cerr := filepath.join({root, "checked.yaml"}, context.allocator)
	if cerr != nil {
		testing.expect(t, false, "cannot build checked path")
		return
	}
	defer delete(checked_path, context.allocator)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	list, list_errs := load_checked_list(checked_path, vmem.arena_allocator(&arena))
	testing.expect_value(t, len(list_errs), 0)
	testing.expect_value(t, len(list), 2)
	if len(list) == 2 {
		testing.expect_value(t, list[0], "pkg")
	}
	// Malformed YAML is an error, not a silent empty list.
	write_fixture_file(t, root, "broken.yaml", "packages: [unclosed\n")
	broken_path, berr := filepath.join({root, "broken.yaml"}, context.allocator)
	if berr != nil {
		testing.expect(t, false, "cannot build broken path")
		return
	}
	defer delete(broken_path, context.allocator)
	_, broken_errs := load_checked_list(broken_path, vmem.arena_allocator(&arena))
	testing.expect(t, len(broken_errs) > 0)
}

@(test)
test_export_writes_json_and_text :: proc(t: ^testing.T) {
	root, ok := new_fixture_root(t)
	if !ok {
		return
	}
	defer cleanup_fixture_root(root)
	pkg, pok := reference_fixture_pkg(t, root)
	if !pok {
		return
	}
	defer package_symbols_destroy(&pkg)
	yaml_text := "package: onaz:pkg\ngroups:\n  - title: Main\n    names: [main_proc]\nadvanced: [adv_proc]\ninternal: [helper]\n"
	write_fixture_file(t, root, "ref/reference.yaml", yaml_text)
	ref_path, jerr := filepath.join({root, "ref", "reference.yaml"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build ref path")
		return
	}
	defer delete(ref_path, context.allocator)
	alloc := package_allocator(&pkg)
	ref, _ := load_reference_file(ref_path, alloc)
	testing.expect_value(t, len(apply_reference(&pkg, &ref)), 0)
	static_dir, serr := filepath.join({root, "static"}, context.allocator)
	if serr != nil {
		testing.expect(t, false, "cannot build static path")
		return
	}
	defer delete(static_dir, context.allocator)
	pkgs := []Package_Symbols{pkg}
	errs := export_symbols(pkgs, static_dir, alloc)
	testing.expect_value(t, len(errs), 0)
	json_path, jerr2 := filepath.join({static_dir, "data", "symbols", "pkg.json"}, context.allocator)
	testing.expect(t, jerr2 == nil)
	defer delete(json_path, context.allocator)
	testing.expect(t, !os.exists(json_path))
	groups_text := render_package_groups_json(&pkg, alloc)
	testing.expect(t, strings.contains(groups_text, "\"name\":\"main_proc\""))
	testing.expect(t, strings.contains(groups_text, "\"group\":\"advanced\""))
	testing.expect(t, !strings.contains(groups_text, "\"name\":\"helper\""))
	txt_path, jerr3 := filepath.join({static_dir, "pkg", "symbols.txt"}, context.allocator)
	testing.expect(t, jerr3 == nil)
	defer delete(txt_path, context.allocator)
	raw2, rerr2 := os.read_entire_file(txt_path, context.allocator)
	testing.expect(t, rerr2 == nil)
	if rerr2 == nil {
		defer delete(raw2, context.allocator)
		text2 := string(raw2)
		testing.expect(t, strings.contains(text2, "### pkg.main_proc"))
		testing.expect(t, strings.contains(text2, "main_proc :: proc"))
		testing.expect(t, strings.contains(text2, "symbols-internal.txt"))
		testing.expect(t, !strings.contains(text2, "helper :: proc"))
	}
	internal_path, jerr4 := filepath.join({static_dir, "pkg", "symbols-internal.txt"}, context.allocator)
	testing.expect(t, jerr4 == nil)
	defer delete(internal_path, context.allocator)
	raw3, rerr3 := os.read_entire_file(internal_path, context.allocator)
	testing.expect(t, rerr3 == nil)
	if rerr3 == nil {
		defer delete(raw3, context.allocator)
		text3 := string(raw3)
		testing.expect(t, strings.contains(text3, "### pkg.helper"))
		testing.expect(t, strings.contains(text3, "helper :: proc"))
	}
}
