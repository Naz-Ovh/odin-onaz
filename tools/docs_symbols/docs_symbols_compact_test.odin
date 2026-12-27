// Tests for compact text entries, internal names, long values and struct fields.
package docs_symbols

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import vmem "core:mem/virtual"

@(private)
make_compact_lib :: proc(t: ^testing.T) -> (root: string, lib_root: string, ok: bool) {
	fixture_root, rok := new_fixture_root(t)
	if !rok {
		return "", "", false
	}
	root = fixture_root
	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "package pkg\n\n")
	strings.write_string(&b, "// param returns the decoded value of a route parameter.\n")
	strings.write_string(&b, "// Fails: 400 when the route has no such parameter or its encoding is bad.\n")
	strings.write_string(&b, "// Memory: valid until the request ends. Copy it to keep it.\n")
	strings.write_string(&b, "// Use: id := pkg.param(c, \"id\") or_return\n")
	strings.write_string(&b, "param :: proc(c: ^Ctx, name: string) -> (string, bool) { return \"\", false }\n\n")
	strings.write_string(&b, "bare :: proc() {}\n\n")
	strings.write_string(&b, "_hidden :: proc() {}\n\n")
	strings.write_string(&b, "// Internal: helper for tests.\n")
	strings.write_string(&b, "// Does marked work.\n")
	strings.write_string(&b, "marked :: proc() {}\n\n")
	strings.write_string(&b, "// Shape is round.\n")
	strings.write_string(&b, "Shape :: struct {\n")
	strings.write_string(&b, "\t// public_field holds the value.\n")
	strings.write_string(&b, "\tpublic_field: int,\n")
	strings.write_string(&b, "\t_cache: int,\n")
	strings.write_string(&b, "\t_secret: string,\n")
	strings.write_string(&b, "}\n\n")
	strings.write_string(&b, "// BIG holds values.\n")
	strings.write_string(&b, "BIG :: [22]int{\n")
	for i in 0 ..< 21 {
		fmt.sbprintf(&b, "%d,\n", i)
	}
	strings.write_string(&b, "}\n\n")
	strings.write_string(&b, "// values holds values.\n")
	strings.write_string(&b, "values := [22]int{\n")
	for i in 0 ..< 21 {
		fmt.sbprintf(&b, "%d,\n", 100 + i)
	}
	strings.write_string(&b, "}\n")
	src := strings.to_string(b)
	if !write_fixture_file(t, root, "lib/pkg/compact.odin", src) {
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
test_compact_text_entry_and_cli_form :: proc(t: ^testing.T) {
	root, lib_root, ok := make_compact_lib(t)
	if !ok {
		cleanup_fixture_root(root)
		return
	}
	defer cleanup_fixture_root(root)
	defer delete(lib_root, context.allocator)
	loaded, errs := load_library(lib_root)
	defer loaded_destroy(&loaded)
	testing.expect_value(t, len(errs), 0)
	pkg, pkg_ok := find_package_by_path(loaded.packages, "pkg")
	testing.expect(t, pkg_ok)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	param := must_package_symbol(t, pkg, "param")
	if param != nil {
		text := render_symbol_text(pkg, param, alloc)
		testing.expect(t, strings.contains(text, "### pkg.param  "))
		testing.expect(t, strings.contains(text, "compact.odin:"))
		testing.expect(t, strings.contains(text, "param :: proc(c: ^Ctx, name: string) -> (string, bool)"))
		testing.expect(t, strings.contains(text, "\nReturns the decoded value of a route parameter.\n"))
		testing.expect(t, strings.contains(text, "Fails: 400 when the route has no such parameter"))
		testing.expect(t, strings.contains(text, "Memory: Valid until the request ends."))
		testing.expect(t, strings.contains(text, "Use: id := pkg.param(c, \"id\") or_return"))
		testing.expect(t, !strings.contains(text, "─"))
		testing.expect(t, !strings.contains(text, "Does"))
		testing.expect(t, !strings.contains(text, "(no comment yet)"))
		testing.expect(t, !strings.contains(text, "Alias of"))
		cli := render_symbol(pkg, param, alloc)
		testing.expect(t, strings.contains(cli, "─"))
		testing.expect(t, strings.contains(cli, "Does      Returns the decoded value"))
	}
	bare := must_package_symbol(t, pkg, "bare")
	if bare != nil {
		text := render_symbol_text(pkg, bare, alloc)
		testing.expect(t, strings.contains(text, "### pkg.bare"))
		testing.expect(t, !strings.contains(text, "(no comment yet)"))
		testing.expect(t, !strings.contains(text, "Does"))
		cli := render_symbol(pkg, bare, alloc)
		testing.expect(t, strings.contains(cli, "(no comment yet)"))
	}
	marked := must_package_symbol(t, pkg, "marked")
	if marked != nil {
		testing.expect(t, marked.comment.internal_marker)
	}
}

@(test)
test_compact_alias_entry :: proc(t: ^testing.T) {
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
	foo_pkg, foo_pkg_ok := find_package_by_path(loaded.packages, "pkga")
	testing.expect(t, foo_pkg_ok)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	foo := must_package_symbol(t, foo_pkg, "Foo")
	if foo != nil {
		text := render_symbol_text(foo_pkg, foo, alloc)
		testing.expect(t, strings.contains(text, "### pkga.Foo"))
		testing.expect(t, strings.contains(text, "alias.odin:"))
		testing.expect(t, strings.contains(text, "Bar :: struct {"))
		testing.expect(t, !strings.contains(text, "Alias of"))
		cli := render_symbol(foo_pkg, foo, alloc)
		testing.expect(t, strings.contains(cli, "Alias of onaz:pkgb.Bar"))
	}
}

@(test)
test_internal_names_split_text_and_json :: proc(t: ^testing.T) {
	root, lib_root, ok := make_compact_lib(t)
	if !ok {
		cleanup_fixture_root(root)
		return
	}
	defer cleanup_fixture_root(root)
	defer delete(lib_root, context.allocator)
	loaded, errs := load_library(lib_root)
	defer loaded_destroy(&loaded)
	testing.expect_value(t, len(errs), 0)
	pkg, pkg_ok := find_package_by_path(loaded.packages, "pkg")
	testing.expect(t, pkg_ok)
	internal_names := [1]string{"bare"}
	ref := Reference{package_path = "pkg", internal = internal_names[:]}
	apply_errs := apply_reference(pkg, &ref)
	testing.expect_value(t, len(apply_errs), 0)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	testing.expect(t, is_internal_symbol(pkg, must_package_symbol(t, pkg, "_hidden")))
	testing.expect(t, is_internal_symbol(pkg, must_package_symbol(t, pkg, "marked")))
	testing.expect(t, is_internal_symbol(pkg, must_package_symbol(t, pkg, "bare")))
	testing.expect(t, !is_internal_symbol(pkg, must_package_symbol(t, pkg, "param")))
	pkgs := []^Package_Symbols{pkg}
	public_text := render_library_text("pkg", pkgs, alloc)
	testing.expect(t, strings.contains(public_text, "### pkg.param"))
	testing.expect(t, !strings.contains(public_text, "### pkg._hidden"))
	testing.expect(t, !strings.contains(public_text, "### pkg.marked"))
	testing.expect(t, !strings.contains(public_text, "### pkg.bare"))
	testing.expect(t, strings.has_suffix(strings.trim_space(public_text), "Internal names are in symbols-internal.txt."))
	internal_text := render_library_internal_text("pkg", pkgs, alloc)
	testing.expect(t, strings.contains(internal_text, "### pkg._hidden"))
	testing.expect(t, strings.contains(internal_text, "### pkg.marked"))
	testing.expect(t, strings.contains(internal_text, "### pkg.bare"))
	testing.expect(t, !strings.contains(internal_text, "### pkg.param"))
	json_text := render_package_groups_json(pkg, alloc)
	testing.expect(t, strings.contains(json_text, "\"name\":\"param\""))
	testing.expect(t, !strings.contains(json_text, "\"name\":\"_hidden\""))
	testing.expect(t, !strings.contains(json_text, "\"name\":\"marked\""))
	testing.expect(t, !strings.contains(json_text, "\"name\":\"bare\""))
}

@(test)
test_long_values_and_internal_struct_fields :: proc(t: ^testing.T) {
	root, lib_root, ok := make_compact_lib(t)
	if !ok {
		cleanup_fixture_root(root)
		return
	}
	defer cleanup_fixture_root(root)
	defer delete(lib_root, context.allocator)
	loaded, errs := load_library(lib_root)
	defer loaded_destroy(&loaded)
	testing.expect_value(t, len(errs), 0)
	pkg, pkg_ok := find_package_by_path(loaded.packages, "pkg")
	testing.expect(t, pkg_ok)
	arena, aok := make_test_arena(t)
	if !aok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	big := must_package_symbol(t, pkg, "BIG")
	if big != nil {
		testing.expect_value(t, big.kind, Symbol_Kind.Constant)
		text := render_symbol_text(pkg, big, alloc)
		testing.expect(t, strings.contains(text, "... // 20 more lines"))
		testing.expect(t, !strings.contains(text, "\n12,"))
		cli := render_symbol(pkg, big, alloc)
		testing.expect(t, strings.contains(cli, "... // 20 more lines"))
	}
	values := must_package_symbol(t, pkg, "values")
	if values != nil {
		testing.expect_value(t, values.kind, Symbol_Kind.Variable)
		text := render_symbol_text(pkg, values, alloc)
		testing.expect(t, strings.contains(text, "... // 20 more lines"))
	}
	json_text := render_package_json(pkg, alloc)
	testing.expect(t, strings.contains(json_text, "... // 20 more lines"))
	shape := must_package_symbol(t, pkg, "Shape")
	if shape != nil {
		text := render_symbol_text(pkg, shape, alloc)
		testing.expect(t, strings.contains(text, "// + 2 internal fields"))
		testing.expect(t, !strings.contains(text, "_cache"))
		testing.expect(t, !strings.contains(text, "_secret"))
		cli := render_symbol(pkg, shape, alloc)
		testing.expect(t, strings.contains(cli, "// + 2 internal fields"))
		testing.expect(t, !strings.contains(cli, "_cache"))
	}
	testing.expect(t, strings.contains(json_text, "// + 2 internal fields"))
	testing.expect(t, strings.contains(json_text, "\"name\":\"public_field\""))
	testing.expect(t, !strings.contains(json_text, "_cache"))
	testing.expect(t, !strings.contains(json_text, "_secret"))
}
