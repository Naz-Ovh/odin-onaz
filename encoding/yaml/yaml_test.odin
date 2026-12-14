// Unit tests for the new onaz:encoding/yaml package entry points and options.
package yaml

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

@(test)
test_yaml_basic_and_options :: proc(t: ^testing.T) {
	// %YAML 1.2 is accepted and BOM does not shift node positions.
	tree, err := parse("%YAML 1.2\n---\n\xEF\xBB\xBFa: 1\nb: 2\n")
	defer tree_destroy(&tree)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, doc_count(&tree), 1)
	root := doc_root(&tree, 0)
	b := find_key(&tree, root, "b")
	line, col := node_pos(&tree, b)
	testing.expect_value(t, line, u32(4))
	testing.expect_value(t, col, u32(1))

	// Fine-grained YAML 1.2 Core Schema int forms.
	it, ierr := parse("v: 017\nw: +12\nx: -0\n")
	defer tree_destroy(&it)
	testing.expect_value(t, ierr.code, Error_Code.None)
	ir := doc_root(&it, 0)
	v, vok := as_int(&it, find_key(&it, ir, "v"))
	w, wok := as_int(&it, find_key(&it, ir, "w"))
	x, xok := as_int(&it, find_key(&it, ir, "x"))
	testing.expect(t, vok && v == 17 && wok && w == 12 && xok && x == 0)
	_, neg_uok := as_uint(&it, find_key(&it, ir, "x"))
	testing.expect(t, !neg_uok)
	nt, nerr := parse("v: -1\n")
	defer tree_destroy(&nt)
	_, nuok := as_uint(&nt, find_key(&nt, doc_root(&nt, 0), "v"))
	testing.expect(t, !nuok)
	testing.expect_value(t, nerr.code, Error_Code.None)

	// Single document events and JSON output.
	st, serr := parse("a: 'x y'\n")
	defer tree_destroy(&st)
	testing.expect_value(t, serr.code, Error_Code.None)
	ev, evok := events(&st)
	defer delete(ev)
	testing.expect(t, evok)
	testing.expect_value(t, ev, "+STR\n+DOC\n+MAP\n=VAL :a\n=VAL 'x y\n-MAP\n-DOC\n-STR\n")
	js, jsok := to_json(&st)
	defer delete(js)
	testing.expect(t, jsok && js == `{"a":"x y"}`)

	// Empty stream has zero documents and JSON "[]".
	et, eerr := parse("")
	defer tree_destroy(&et)
	testing.expect_value(t, eerr.code, Error_Code.None)
	testing.expect_value(t, doc_count(&et), 0)
	ej, ejok := to_json(&et)
	defer delete(ej)
	testing.expect(t, ejok && ej == "[]")

	// Duplicate keys with allow_dup_keys true keep both entries.
	o := OPTS_DEFAULT
	o.allow_dup_keys = true
	dt, derr := parse("a: 1\na: 2\n", o)
	defer tree_destroy(&dt)
	testing.expect_value(t, derr.code, Error_Code.None)
	testing.expect_value(t, child_count(&dt, doc_root(&dt, 0)), 2)
}

@(test)
test_yaml_allocation_count :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "version: 2.1.0\nthreads: 16\nentries:\n")
	for i in 0 ..< 120 {
		fmt.sbprintf(
			&b,
			"  - id: %d\n    name: mirror-node-%04d\n    host: cdn%02d.example.org\n    port: %d\n    weight: %d.5\n    enabled: %t\n    protocol: https\n",
			1000 + i, i, i % 32, 8000 + i % 1000, i % 7, (i % 3) != 0,
		)
	}
	src := strings.to_string(b)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	tree, err := parse(src, OPTS_DEFAULT, alloc)
	testing.expect_value(t, err.code, Error_Code.None)
	allocs := track.total_allocation_count
	tree_destroy(&tree)
	testing.expectf(t, allocs <= 32, "expected <=32 allocations, got %d", allocs)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_yaml_benchmark_shape_allocations :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, 600 * 140, context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "version: 2.1.0\nthreads: 16\nentries:\n")
	for i in 0 ..< 600 {
		fmt.sbprintf(
			&b,
			"  - id: %d\n    name: mirror-node-%04d\n    host: cdn%02d.example.org\n    port: %d\n    weight: %d.5\n    enabled: %t\n    protocol: https\n    note: null\n    label: 'quoted item'\n",
			1000 + i, i, i % 32, 8000 + i % 1000, i % 7, (i % 3) != 0,
		)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	tree, err := parse(strings.to_string(b), OPTS_DEFAULT, alloc)
	testing.expect_value(t, err.code, Error_Code.None)
	allocs := track.total_allocation_count
	testing.expectf(t, allocs <= 32, "expected <=32 allocations, got %d", allocs)
	tree_destroy(&tree)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
