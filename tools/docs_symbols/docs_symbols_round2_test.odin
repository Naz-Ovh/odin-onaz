// Tests for alias following, lean entries, fast lookup and near names.
package docs_symbols

import "core:path/filepath"
import "core:strings"
import "core:testing"
import vmem "core:mem/virtual"

@(private)
make_alias_lib :: proc(t: ^testing.T) -> (root: string, lib_root: string, ok: bool) {
	fixture_root, rok := new_fixture_root(t)
	if !rok {
		return "", "", false
	}
	root = fixture_root
	target_src := "package targetpkg\n\n// Bar is the real thing.\n// Fails: never for a bar.\nBar :: struct {\n\t// ex holds the x value.\n\tex: int,\n\twhy: string,\n}\n\nBaz :: Bar\n"
	alias_src := "package pkga\n\nimport talias \"onaz:pkgb\"\n\nFoo :: talias.Baz\n\n// Qux is the short name.\nQux :: talias.Bar\n\nLocal :: Foo\n\nBlob :: []u8\n"
	loop_src := "package pkgc\n\nLoop_A :: Loop_B\nLoop_B :: Loop_A\n"
	if !write_fixture_file(t, root, "lib/pkgb/target.odin", target_src) {
		return root, "", false
	}
	if !write_fixture_file(t, root, "lib/pkga/alias.odin", alias_src) {
		return root, "", false
	}
	if !write_fixture_file(t, root, "lib/pkgc/loop.odin", loop_src) {
		return root, "", false
	}
	lib_path, jerr := filepath.join({root, "lib"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build lib path")
		return root, "", false
	}
	return root, lib_path, true
}

@(private)
make_shape_lib :: proc(t: ^testing.T) -> (root: string, lib_root: string, ok: bool) {
	fixture_root, rok := new_fixture_root(t)
	if !rok {
		return "", "", false
	}
	root = fixture_root
	src := "package pkgd\n\n// Shape is round.\nShape :: struct {\n\t// radius holds the radius.\n\tradius: f32,\n\tlabel: string,\n}\n\n// Mode picks a mode.\nMode :: enum u8 {\n\tFast, // goes fast\n\tSlow,\n}\n\n// greet says hello.\ngreet :: proc(name: string) -> string { return name }\n\n// greet_again says hello again.\ngreet_again :: proc(name: string) -> string { return name }\n\n// pick_one picks a greeting.\npick_one :: proc {\n\tgreet,\n\tgreet_again,\n}\n\nundocumented :: proc() {}\n"
	if !write_fixture_file(t, root, "lib/pkgd/shape.odin", src) {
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
test_alias_chain_and_comment_fallback :: proc(t: ^testing.T) {
	root, lib_root, ok := make_alias_lib(t)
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
	// Foo -> Baz -> Bar over two hops. Foo has no comment, so Bar wins.
	foo_pkg, foo_pkg_ok := find_package_by_path(loaded.packages, "pkga")
	testing.expect(t, foo_pkg_ok)
	foo := must_package_symbol(t, foo_pkg, "Foo")
	if foo != nil {
		testing.expect(t, foo.has_alias)
		text := render_symbol(foo_pkg, foo, alloc)
		testing.expect(t, strings.contains(text, "Bar :: struct {"))
		testing.expect(t, strings.contains(text, "Alias of onaz:pkgb.Bar"))
		testing.expect(t, strings.contains(text, "target.odin:"))
		testing.expect(t, strings.contains(text, "Does      The real thing."))
		testing.expect(t, strings.contains(text, "Fails     Never for a bar."))
		testing.expect(t, strings.contains(text, "  ex   ex holds the x value."))
		testing.expect(t, !strings.contains(text, "why   "))
	}
	// Local -> Foo -> Baz -> Bar, all in the loaded packages.
	local := must_package_symbol(t, foo_pkg, "Local")
	if local != nil {
		testing.expect(t, local.has_alias)
		testing.expect_value(t, local.alias_sym.name, "Bar")
	}
	// The alias comment wins over the target comment.
	qux := must_package_symbol(t, foo_pkg, "Qux")
	if qux != nil {
		text := render_symbol(foo_pkg, qux, alloc)
		testing.expect(t, strings.contains(text, "Does      The short name."))
		testing.expect(t, !strings.contains(text, "The real thing."))
	}
	// A plain type alias stays as it is.
	blob := must_package_symbol(t, foo_pkg, "Blob")
	if blob != nil {
		testing.expect(t, !blob.has_alias)
		text := render_symbol(foo_pkg, blob, alloc)
		testing.expect(t, strings.contains(text, "Blob :: []u8"))
		testing.expect(t, strings.contains(text, "Alias: []u8"))
		testing.expect(t, !strings.contains(text, "Alias of"))
	}
	// Missing lists accept the target comment for Foo.
	lines := missing_lines(foo_pkg, alloc)
	for line in lines {
		testing.expect(t, !strings.contains(line, " Foo"))
		testing.expect(t, !strings.contains(line, " Local"))
		testing.expect(t, !strings.contains(line, " Qux"))
	}
	// A circle of aliases ends without a target.
	loop_pkg, loop_ok := find_package_by_path(loaded.packages, "pkgc")
	testing.expect(t, loop_ok)
	loop_a := must_package_symbol(t, loop_pkg, "Loop_A")
	if loop_a != nil {
		testing.expect(t, !loop_a.has_alias)
		text := render_symbol(loop_pkg, loop_a, alloc)
		testing.expect(t, strings.contains(text, "Alias: Loop_B"))
	}
}

@(test)
test_transform_is_and_verbs :: proc(t: ^testing.T) {
	arena, ok := make_test_arena(t)
	if !ok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	res := parse_comment_labels("Res", []string{"Res is the single return type for handlers."}, alloc)
	testing.expect_value(t, res.does, "The single return type for handlers.")
	listen := parse_comment_labels("listen", []string{"listen blocks after starting the server."}, alloc)
	testing.expect_value(t, listen.does, "Blocks after starting the server.")
	param := parse_comment_labels("param", []string{"param returns the decoded value."}, alloc)
	testing.expect_value(t, param.does, "Returns the decoded value.")
	other := parse_comment_labels("other", []string{"param returns keep this text."}, alloc)
	testing.expect_value(t, other.does, "param returns keep this text.")
}

@(test)
test_lean_entry_and_no_comment :: proc(t: ^testing.T) {
	root, lib_root, ok := make_shape_lib(t)
	if !ok {
		cleanup_fixture_root(root)
		return
	}
	defer cleanup_fixture_root(root)
	defer delete(lib_root, context.allocator)
	loaded, errs := load_library(lib_root)
	defer loaded_destroy(&loaded)
	testing.expect_value(t, len(errs), 0)
	pkg, pkg_ok := find_package_by_path(loaded.packages, "pkgd")
	testing.expect(t, pkg_ok)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	shape := must_package_symbol(t, pkg, "Shape")
	if shape != nil && len(shape.fields) > 0 {
		testing.expect_value(t, shape.fields[0].comment, "radius holds the radius.")
	}
	if shape != nil {
		text := render_symbol(pkg, shape, alloc)
		testing.expect(t, strings.contains(text, "Fields:\n"))
		testing.expect(t, strings.contains(text, "  radius   radius holds the radius."))
		testing.expect(t, !strings.contains(text, "  label   "))
	}
	mode := must_package_symbol(t, pkg, "Mode")
	if mode != nil {
		text := render_symbol(pkg, mode, alloc)
		testing.expect(t, strings.contains(text, "Values:\n"))
		testing.expect(t, strings.contains(text, "  Fast   goes fast"))
		testing.expect(t, !strings.contains(text, "  Slow   "))
	}
	pick := must_package_symbol(t, pkg, "pick_one")
	if pick != nil {
		text := render_symbol(pkg, pick, alloc)
		testing.expect(t, !strings.contains(text, "Members:"))
		testing.expect(t, strings.contains(text, "greet :: proc(name: string) -> string"))
		testing.expect(t, strings.contains(text, "greet_again :: proc(name: string) -> string"))
	}
	bare := must_package_symbol(t, pkg, "undocumented")
	if bare != nil {
		text := render_symbol(pkg, bare, alloc)
		testing.expect(t, strings.contains(text, "Does      (no comment yet)"))
	}
}

@(test)
test_fast_named_and_bare_load :: proc(t: ^testing.T) {
	root, lib_root, ok := make_alias_lib(t)
	if !ok {
		cleanup_fixture_root(root)
		return
	}
	defer cleanup_fixture_root(root)
	defer delete(lib_root, context.allocator)
	// Named package: only the asked package and the alias target are loaded.
	loaded, found, near, pkg_found, known, errs := load_named_symbol(lib_root, "pkga", "Foo")
	defer loaded_destroy(&loaded)
	testing.expect(t, known)
	testing.expect(t, pkg_found)
	testing.expect_value(t, len(errs), 0)
	testing.expect_value(t, len(found), 1)
	testing.expect_value(t, len(near), 0)
	testing.expect_value(t, len(loaded.packages), 2)
	if len(found) == 1 {
		testing.expect(t, found[0].sym.has_alias)
		testing.expect_value(t, found[0].sym.alias_sym.name, "Bar")
		testing.expect_value(t, found[0].pkg.path, "pkga")
	}
	// Unknown package: not known, so the caller falls back to a full load.
	loaded2, found2, _, _, known2, _ := load_named_symbol(lib_root, "nosuchpkg", "Foo")
	testing.expect(t, !known2)
	testing.expect_value(t, len(found2), 0)
	loaded_destroy(&loaded2)
	// Bare name loads matches across packages.
	loaded3, found3, _, errs3 := load_bare_symbol(lib_root, "Bar")
	defer loaded_destroy(&loaded3)
	testing.expect_value(t, len(errs3), 0)
	testing.expect_value(t, len(found3), 1)
	if len(found3) == 1 {
		testing.expect_value(t, found3[0].pkg.path, "pkgb")
	}
}

@(test)
test_near_names_ranking :: proc(t: ^testing.T) {
	root, ok := new_fixture_root(t)
	if !ok {
		return
	}
	defer cleanup_fixture_root(root)
	src := "package pkg\n\n// Param is a route parameter.\nParam :: struct { key: string }\n\n// param returns the value.\nparam :: proc() -> string { return \"\" }\n\n// path returns the path.\npath :: proc() -> string { return \"\" }\n\n// App holds the app.\nApp :: struct { x: int }\n\n// Late runs late.\nLate :: struct { x: int }\n\n// Parliament is far away.\nParliament :: struct { x: int }\n"
	write_fixture_file(t, root, "lib/pkg/names.odin", src)
	other_src := "package other\n\n// Parma is the other one.\nParma :: struct { x: int }\n"
	write_fixture_file(t, root, "lib/other/names.odin", other_src)
	lib_path, jerr := filepath.join({root, "lib"}, context.allocator)
	testing.expect(t, jerr == nil)
	defer delete(lib_path, context.allocator)
	loaded, _, near, pkg_found, known, _ := load_named_symbol(lib_path, "pkg", "parm")
	defer loaded_destroy(&loaded)
	testing.expect(t, known)
	testing.expect(t, pkg_found)
	testing.expect(t, len(near) > 0)
	if len(near) > 0 {
		testing.expect_value(t, near[0], "param")
	}
	for name in near {
		testing.expect(t, name != "Parma")
		testing.expect(t, name != "Parliament")
	}
	// Direct ranking check: case kind breaks the tie before length.
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	direct := near_names_from([]string{"Param", "param", "path", "App", "Late"}, "parm", vmem.arena_allocator(&arena))
	testing.expect(t, len(direct) > 0)
	if len(direct) > 0 {
		testing.expect_value(t, direct[0], "param")
	}
}

@(test)
test_json_and_text_follow_alias :: proc(t: ^testing.T) {
	root, lib_root, ok := make_alias_lib(t)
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
	pkg, pkg_ok := find_package_by_path(loaded.packages, "pkga")
	testing.expect(t, pkg_ok)
	json_text := render_package_json(pkg, alloc)
	testing.expect(t, strings.contains(json_text, "\"alias_of\":\"onaz:pkgb.Bar\""))
	testing.expect(t, strings.contains(json_text, "\"does\":\"The real thing. Fails: never for a bar.\"") || strings.contains(json_text, "The real thing."))
	testing.expect(t, strings.contains(json_text, "\"kind\":\"struct\""))
	testing.expect(t, !strings.contains(json_text, "\"members\""))
	foo := must_package_symbol(t, pkg, "Foo")
	if foo != nil {
		testing.expect(t, strings.contains(render_symbol(pkg, foo, alloc), "Alias of onaz:pkgb.Bar"))
	}
	text := render_library_text("pkga", []^Package_Symbols{pkg}, alloc)
	testing.expect(t, !strings.contains(text, "Alias of"))
	testing.expect(t, strings.contains(text, "Bar :: struct {"))
	testing.expect(t, !strings.contains(text, "Members:"))
	// Group JSON carries member signatures, not bare member names.
	root2, lib2, ok2 := make_shape_lib(t)
	if !ok2 {
		cleanup_fixture_root(root2)
		return
	}
	defer cleanup_fixture_root(root2)
	defer delete(lib2, context.allocator)
	loaded2, errs2 := load_library(lib2)
	defer loaded_destroy(&loaded2)
	testing.expect_value(t, len(errs2), 0)
	shape_pkg, shape_ok := find_package_by_path(loaded2.packages, "pkgd")
	testing.expect(t, shape_ok)
	json2 := render_package_json(shape_pkg, alloc)
	testing.expect(t, strings.contains(json2, "\"member_signatures\""))
	testing.expect(t, strings.contains(json2, "greet :: proc(name: string) -> string"))
	testing.expect(t, !strings.contains(json2, "\"members\""))
	testing.expect(t, strings.contains(json2, "holds the radius."))
}
