// Tests for reading symbols from Odin source fixtures.
package docs_symbols

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import vmem "core:mem/virtual"

@(private)
make_test_arena :: proc(t: ^testing.T) -> (vmem.Arena, bool) {
	arena: vmem.Arena
	if err := vmem.arena_init_growing(&arena); err != nil {
		testing.expect(t, false, "cannot init test arena")
		return arena, false
	}
	return arena, true
}

@(private)
parse_fixture :: proc(t: ^testing.T, src, display_path: string, alloc := context.allocator) -> []Symbol {
	symbols, _, _, skipped := parse_source_symbols(src, display_path, alloc)
	testing.expect(t, !skipped, "fixture file was skipped")
	return symbols
}

@(private)
symbol_named :: proc(symbols: []Symbol, name: string) -> (^Symbol, bool) {
	for i in 0 ..< len(symbols) {
		if symbols[i].name == name {
			return &symbols[i], true
		}
	}
	return nil, false
}

@(private)
must_symbol :: proc(t: ^testing.T, symbols: []Symbol, name: string) -> ^Symbol {
	sym, found_it := symbol_named(symbols, name)
	testing.expectf(t, found_it, "missing symbol %s", name)
	return sym
}

@(private)
must_package_symbol :: proc(t: ^testing.T, pkg: ^Package_Symbols, name: string) -> ^Symbol {
	sym, found_it := find_symbol_in_package(pkg, name)
	testing.expectf(t, found_it, "missing symbol %s", name)
	return sym
}

@(test)
test_every_kind :: proc(t: ^testing.T) {
	arena, ok := make_test_arena(t)
	if !ok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	src := `package pkg

// greet says hello. Fails: never for empty text.
greet :: proc(name: string) -> string { return name }

// pick_one picks a greeting.
pick_one :: proc {
	greet,
	greet_again,
}

// Circle is a round shape.
Circle :: struct {
	// radius_text holds the radius.
	radius: f32,
	name:   string, // shown in lists
}

// Color names a colour.
Color :: enum u8 {
	Red,
	Green = 2,
	Blue,
}

// Shape holds one variant.
Shape :: union {
	Circle,
	string_blob: string,
}

// LIMIT caps the count.
LIMIT :: 42

// counter counts calls.
counter := 0

// source_proc provides the text.
source_proc :: proc() -> string { return "" }

// greet_again says hello again.
greet_again :: proc(name: string) -> string { return name }

// renamed is the old name of source_proc.
renamed :: source_proc

// bytes_blob is raw bytes.
bytes_blob :: []u8
`
	symbols := parse_fixture(t, src, "lib/pkg/kinds.odin", alloc)
	greet := must_symbol(t, symbols, "greet")
	if greet != nil {
		testing.expect_value(t, greet.kind, Symbol_Kind.Procedure)
		testing.expect(t, strings.contains(greet.signature, "greet :: proc(name: string) -> string"))
		testing.expect_value(t, greet.comment.does, "Says hello.")
		testing.expect_value(t, greet.comment.fails, "Never for empty text.")
		testing.expect_value(t, greet.file, "lib/pkg/kinds.odin")
		testing.expect(t, greet.line > 1)
	}
	pick := must_symbol(t, symbols, "pick_one")
	if pick != nil {
		testing.expect_value(t, pick.kind, Symbol_Kind.Procedure_Group)
		testing.expect_value(t, len(pick.members), 2)
		if len(pick.members) == 2 {
			testing.expect_value(t, pick.members[1], "greet_again")
		}
	}
	circle := must_symbol(t, symbols, "Circle")
	if circle != nil {
		testing.expect_value(t, circle.kind, Symbol_Kind.Struct)
		testing.expect_value(t, len(circle.fields), 2)
		if len(circle.fields) > 0 {
			testing.expect_value(t, circle.fields[0].name, "radius")
			testing.expect_value(t, circle.fields[0].type_text, "f32")
			testing.expect_value(t, circle.fields[0].comment, "radius_text holds the radius.")
		}
	}
	color := must_symbol(t, symbols, "Color")
	if color != nil {
		testing.expect_value(t, color.kind, Symbol_Kind.Enum)
		testing.expect_value(t, len(color.enum_values), 3)
		if len(color.enum_values) == 3 {
			testing.expect_value(t, color.enum_values[1].name, "Green")
			testing.expect_value(t, color.enum_values[1].text, "Green = 2")
		}
	}
	shape := must_symbol(t, symbols, "Shape")
	if shape != nil {
		testing.expect_value(t, shape.kind, Symbol_Kind.Union)
		testing.expect_value(t, len(shape.variants), 2)
	}
	limit := must_symbol(t, symbols, "LIMIT")
	if limit != nil {
		testing.expect_value(t, limit.kind, Symbol_Kind.Constant)
		testing.expect(t, strings.contains(limit.signature, "LIMIT :: 42"))
	}
	counter_sym := must_symbol(t, symbols, "counter")
	if counter_sym != nil {
		testing.expect_value(t, counter_sym.kind, Symbol_Kind.Variable)
	}
	renamed_sym := must_symbol(t, symbols, "renamed")
	if renamed_sym != nil {
		testing.expect_value(t, renamed_sym.kind, Symbol_Kind.Alias)
		testing.expect_value(t, renamed_sym.target, "source_proc")
	}
	blob := must_symbol(t, symbols, "bytes_blob")
	if blob != nil {
		testing.expect_value(t, blob.kind, Symbol_Kind.Alias)
		testing.expect_value(t, blob.target, "[]u8")
	}
}

@(test)
test_comment_labels_and_returns :: proc(t: ^testing.T) {
	arena, ok := make_test_arena(t)
	if !ok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	src := `package pkg

// param returns the decoded value of a route parameter.
// Fails: 400 when the route has no such parameter or its encoding is bad.
// Memory: valid until the request ends. Copy it to keep it.
// Use: id := pkg.param(c, "id") or_return
param :: proc(c: ^Ctx, name: string) -> (string, bool) { return "", false }

// param returns keep this text because the first word is not the name.
other :: proc() {}
`
	symbols := parse_fixture(t, src, "lib/pkg/labels.odin", alloc)
	param := must_symbol(t, symbols, "param")
	if param != nil {
		testing.expect_value(t, param.comment.does, "Returns the decoded value of a route parameter.")
		testing.expect(t, strings.contains(param.comment.fails, "400 when the route has no such parameter"))
		testing.expect(t, strings.contains(param.comment.memory, "Valid until the request ends"))
		testing.expect_value(t, param.comment.use_text, `id := pkg.param(c, "id") or_return`)
		testing.expect(t, param.comment.has_comment)
	}
	other_sym := must_symbol(t, symbols, "other")
	if other_sym != nil {
		testing.expect_value(t, other_sym.comment.does, "param returns keep this text because the first word is not the name.")
	}
	plain := parse_comment_labels("plain", []string{"Does one thing.", "More detail."}, alloc)
	testing.expect_value(t, plain.does, "Does one thing. More detail.")
	testing.expect_value(t, plain.fails, "")
	tagged := parse_comment_labels("submit", []string{"[Job pool] submit queues a job."}, alloc)
	testing.expect_value(t, tagged.does, "Queues a job.")
	bracket := parse_comment_labels("submit", []string{"[a, b] is the range."}, alloc)
	testing.expect_value(t, bracket.does, "[a, b] is the range.")
	threaded := parse_comment_labels("job", []string{"Runs the job.", "Thread: call from the loop thread only.", "See: job_wait, job_cancel"}, alloc)
	testing.expect_value(t, threaded.thread, "Call from the loop thread only.")
	testing.expect_value(t, threaded.see, "job_wait, job_cancel")
}

@(test)
test_comment_labels_split_inside_line :: proc(t: ^testing.T) {
	arena, ok := make_test_arena(t)
	if !ok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	info := parse_comment_labels(
		"app_destroy",
		[]string{"app_destroy releases the app. Use: defer ono.app_destroy(&app). See: app_init, stop"},
		alloc,
	)
	testing.expect_value(t, info.does, "Releases the app.")
	testing.expect_value(t, info.use_text, "defer ono.app_destroy(&app).")
	testing.expect_value(t, info.see, "app_init, stop")
	multi := parse_comment_labels(
		"job",
		[]string{"Thread: call from the loop thread. Memory: caller owns the buffer. Fails: never blocks."},
		alloc,
	)
	testing.expect_value(t, multi.thread, "Call from the loop thread.")
	testing.expect_value(t, multi.memory, "Caller owns the buffer.")
	testing.expect_value(t, multi.fails, "Never blocks.")
}

@(test)
test_multiline_signature_and_where :: proc(t: ^testing.T) {
	arena, ok := make_test_arena(t)
	if !ok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	src := `package pkg

// wide spans lines.
wide :: proc(
	a: string,
	b: int,
) -> bool {
	return true
}

// pick picks one value.
pick :: proc(x: $T) -> T where T == i32 { return x }
`
	symbols := parse_fixture(t, src, "lib/pkg/wide.odin", alloc)
	wide := must_symbol(t, symbols, "wide")
	if wide != nil {
		testing.expect(t, strings.contains(wide.signature, "a: string"))
		testing.expect(t, strings.contains(wide.signature, "\n"))
		testing.expect(t, !strings.contains(wide.signature, "return true"))
	}
	pick := must_symbol(t, symbols, "pick")
	if pick != nil {
		testing.expect(t, strings.contains(pick.signature, "where T == i32"))
	}
}

@(test)
test_comment_above_attributes_and_block_comment :: proc(t: ^testing.T) {
	arena, ok := make_test_arena(t)
	if !ok {
		return
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	src := `package pkg

// checked runs the checks.
// Fails: never.
@(require_results)
checked :: proc() -> bool { return true }

/* blocked does blocked work. /* inner note */ more text. */
blocked :: proc() {}
`
	symbols := parse_fixture(t, src, "lib/pkg/attrs.odin", alloc)
	checked_sym := must_symbol(t, symbols, "checked")
	if checked_sym != nil {
		testing.expect_value(t, checked_sym.comment.does, "Runs the checks.")
		testing.expect_value(t, checked_sym.comment.fails, "Never.")
	}
	blocked_sym := must_symbol(t, symbols, "blocked")
	if blocked_sym != nil {
		testing.expect(t, strings.contains(blocked_sym.comment.does, "Does blocked work."))
	}
}

@(private)
new_fixture_root :: proc(t: ^testing.T) -> (string, bool) {
	if !os.exists("build/.tmp") {
		if err := os.make_directory_all("build/.tmp"); err != nil {
			testing.expect(t, false, "cannot create build/.tmp")
			return "", false
		}
	}
	root, derr := os.make_directory_temp("build/.tmp", "docs-symbols-test-*", context.allocator)
	if derr != nil {
		testing.expectf(t, false, "cannot create fixture dir: %v", derr)
		return "", false
	}
	return root, true
}

@(private)
cleanup_fixture_root :: proc(root: string) {
	if len(root) == 0 {
		return
	}
	_ = os.remove_all(root)
	delete(root, context.allocator)
}

@(private)
write_fixture_file :: proc(t: ^testing.T, root, rel, content: string) -> bool {
	path, jerr := filepath.join({root, rel}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build fixture path")
		return false
	}
	defer delete(path, context.allocator)
	parent := os.dir(path)
	if len(parent) > 0 && parent != "." && !os.exists(parent) {
		if os.make_directory_all(parent) != nil {
			testing.expect(t, false, "cannot create fixture parent")
			return false
		}
	}
	if os.write_entire_file(path, content) != nil {
		testing.expect(t, false, "cannot write fixture file")
		return false
	}
	return true
}

@(test)
test_platform_files_and_private :: proc(t: ^testing.T) {
	root, ok := new_fixture_root(t)
	if !ok {
		return
	}
	defer cleanup_fixture_root(root)
	write_fixture_file(t, root, "pkg/plat_linux.odin", "package pkg\n\n// plat runs on linux.\nplat :: proc() {}\n")
	write_fixture_file(t, root, "pkg/plat_windows.odin", "package pkg\n\n// plat runs on windows.\nplat :: proc() {}\n")
	write_fixture_file(t, root, "pkg/tagged.odin", "#+build darwin\npackage pkg\n\n// mac runs on darwin.\nmac :: proc() {}\n")
	write_fixture_file(t, root, "pkg/hidden.odin", "package pkg\n\n@(private)\nhidden :: proc() {}\n\n@(test)\ntest_only :: proc() {}\n")
	write_fixture_file(t, root, "pkg/secret.odin", "#+private\npackage pkg\n\n// secret stays private.\nsecret :: proc() {}\n")
	write_fixture_file(t, root, "pkg/main.odin", "package pkg\n\n// main_op runs it.\nmain_op :: proc() {}\n")
	pkg_dir, jerr := filepath.join({root, "pkg"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "cannot build package dir")
		return
	}
	defer delete(pkg_dir, context.allocator)
	pkg, pkg_errs := load_package_dir(pkg_dir, "pkg", "lib")
	defer package_symbols_destroy(&pkg)
	testing.expect_value(t, len(pkg_errs), 0)
	plat := must_package_symbol(t, &pkg, "plat")
	if plat != nil {
		testing.expect_value(t, len(plat.platforms), 2)
		if len(plat.platforms) == 2 {
			testing.expect_value(t, plat.platforms[0], "linux")
			testing.expect_value(t, plat.platforms[1], "windows")
		}
	}
	mac := must_package_symbol(t, &pkg, "mac")
	if mac != nil {
		testing.expect_value(t, len(mac.platforms), 1)
		if len(mac.platforms) == 1 {
			testing.expect_value(t, mac.platforms[0], "darwin")
		}
	}
	_, hidden_found := find_symbol_in_package(&pkg, "hidden")
	testing.expect(t, !hidden_found, "@(private) name was kept")
	_, test_found := find_symbol_in_package(&pkg, "test_only")
	testing.expect(t, !test_found, "@(test) name was kept")
	_, secret_found := find_symbol_in_package(&pkg, "secret")
	testing.expect(t, !secret_found, "#+private file name was kept")
	_ = must_package_symbol(t, &pkg, "main_op")
}
