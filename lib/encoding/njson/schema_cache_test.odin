// Tests for the optional caller-owned schema plan cache.
package njson

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private)
Sc_Item :: struct {
	id:   i64,
	name: string,
}

@(private)
Sc_Doc :: struct {
	title: string,
	items: []Sc_Item,
	child: ^Sc_Doc,
}

@(private)
Sc_Box :: struct($T: typeid) {
	value: T,
	label: string,
}

@(private)
Sc_Hex :: distinct u32

@(private)
Sc_Hook_Doc :: struct {
	color: Sc_Hex,
	name:  string,
}

@(private)
Sc_Opt_Doc :: struct {
	a: string `json:"<a>"`,
}

@(private)
sc_free_doc :: proc(doc: ^Sc_Doc, alloc: runtime.Allocator) {
	if doc == nil { return }
	if len(doc.title) > 0 { delete(doc.title, alloc) }
	for &it in doc.items {
		if len(it.name) > 0 { delete(it.name, alloc) }
	}
	delete(doc.items, alloc)
	if doc.child != nil {
		sc_free_doc(doc.child, alloc)
		free(doc.child, alloc)
	}
	doc^ = {}
}

@(private)
sc_count_marshal_plans :: proc(cache: ^Schema_Cache) -> int {
	n := 0
	for node := cache.marshal_head; node != nil; node = node.next { n += 1 }
	return n
}

@(private)
sc_count_unmarshal_plans :: proc(cache: ^Schema_Cache) -> int {
	n := 0
	for node := cache.unmarshal_head; node != nil; node = node.next { n += 1 }
	return n
}

@(private)
sc_marshal_hex :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = opts
	fmt.sbprintf(b, "\"0x%x\"", u32((^Sc_Hex)(v.data)^))
	return .None
}

@(private)
sc_marshal_hex_alt :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = opts
	fmt.sbprintf(b, "\"hex:%x\"", u32((^Sc_Hex)(v.data)^))
	return .None
}

@(private)
sc_unmarshal_hex :: proc(c: ^Cursor, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error {
	s, cerr := cursor_read_string_alloc(c, alloc)
	if cerr.code != .None {
		return Unmarshal_Error{kind = .Parse_Error, line = int(cerr.line), column = int(cerr.col), message = cerr.msg}
	}
	if !strings.has_prefix(s, "0x") {
		return Unmarshal_Error{kind = .Type_Mismatch, message = "expected 0x hex string"}
	}
	v, ok := strconv.parse_u64_of_base(s[2:], 16)
	if !ok || v > u64(max(u32)) {
		return Unmarshal_Error{kind = .Integer_Overflow, message = "hex out of range"}
	}
	(^Sc_Hex)(dst.data)^ = Sc_Hex(v)
	return {}
}

@(test)
test_schema_cache_repeat_and_recursive :: proc(t: ^testing.T) {
	src := `{"title":"root","items":[{"id":1,"name":"a"},{"id":2,"name":"b"}],"child":{"title":"kid","items":[],"child":null}}`
	base_doc: Sc_Doc
	defer sc_free_doc(&base_doc, context.allocator)
	err := unmarshal_string(src, &base_doc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	base_json, merr := marshal_string(base_doc)
	testing.expect_value(t, merr, Marshal_Error.None)
	defer delete(base_json)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	cache: Schema_Cache
	schema_cache_init(&cache, mem.tracking_allocator(&track))

	uopts := UNMARSHAL_DEFAULT
	uopts.cache = &cache
	for _ in 0 ..< 2 {
		doc: Sc_Doc
		uerr := unmarshal_string(src, &doc, uopts)
		testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
		out, oerr := marshal_string(doc)
		testing.expect_value(t, oerr, Marshal_Error.None)
		testing.expect_value(t, string(out), string(base_json))
		delete(out)
		sc_free_doc(&doc, context.allocator)
	}

	mopts := MARSHAL_DEFAULT
	mopts.cache = &cache
	for _ in 0 ..< 2 {
		out, oerr := marshal_string(base_doc, mopts)
		testing.expect_value(t, oerr, Marshal_Error.None)
		testing.expect_value(t, string(out), string(base_json))
		delete(out)
	}
	testing.expect(t, sc_count_marshal_plans(&cache) >= 2)
	testing.expect(t, sc_count_unmarshal_plans(&cache) >= 2)
	schema_cache_destroy(&cache)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_schema_cache_generic_structs :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	cache: Schema_Cache
	schema_cache_init(&cache, mem.tracking_allocator(&track))
	uopts := UNMARSHAL_DEFAULT
	uopts.cache = &cache
	mopts := MARSHAL_DEFAULT
	mopts.cache = &cache

	int_doc: Sc_Box(int)
	ierr := unmarshal_string(`{"value":42,"label":"n"}`, &int_doc, uopts)
	testing.expect_value(t, ierr.kind, Unmarshal_Error_Kind.None)
	ienc, imerr := marshal_string(int_doc, mopts)
	testing.expect_value(t, imerr, Marshal_Error.None)
	testing.expect_value(t, string(ienc), `{"value":42,"label":"n"}`)
	delete(ienc)
	delete(int_doc.label)

	str_doc: Sc_Box(string)
	serr := unmarshal_string(`{"value":"v","label":"s"}`, &str_doc, uopts)
	testing.expect_value(t, serr.kind, Unmarshal_Error_Kind.None)
	senc, smerr := marshal_string(str_doc, mopts)
	testing.expect_value(t, smerr, Marshal_Error.None)
	testing.expect_value(t, string(senc), `{"value":"v","label":"s"}`)
	delete(senc)
	delete(str_doc.value)
	delete(str_doc.label)
	testing.expect_value(t, sc_count_marshal_plans(&cache), 2)
	testing.expect_value(t, sc_count_unmarshal_plans(&cache), 2)
	schema_cache_destroy(&cache)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_schema_cache_option_sets_do_not_share_plans :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	cache: Schema_Cache
	schema_cache_init(&cache, mem.tracking_allocator(&track))

	opt_doc := Sc_Opt_Doc{a = "x"}
	plain := MARSHAL_DEFAULT
	plain.cache = &cache
	html := MARSHAL_DEFAULT
	html.escape_html = true
	html.cache = &cache
	no_names := MARSHAL_DEFAULT
	no_names.use_enum_names = false
	no_names.cache = &cache
	p1, pe1 := marshal_string(opt_doc, plain)
	testing.expect_value(t, pe1, Marshal_Error.None)
	testing.expect_value(t, string(p1), `{"<a>":"x"}`)
	delete(p1)
	h1, he1 := marshal_string(opt_doc, html)
	testing.expect_value(t, he1, Marshal_Error.None)
	testing.expect_value(t, string(h1), `{"\u003ca\u003e":"x"}`)
	delete(h1)
	n1, ne1 := marshal_string(opt_doc, no_names)
	testing.expect_value(t, ne1, Marshal_Error.None)
	testing.expect_value(t, string(n1), `{"<a>":"x"}`)
	delete(n1)
	testing.expect_value(t, sc_count_marshal_plans(&cache), 3)
	p2, pe2 := marshal_string(opt_doc, plain)
	testing.expect_value(t, pe2, Marshal_Error.None)
	testing.expect_value(t, string(p2), `{"<a>":"x"}`)
	delete(p2)
	testing.expect_value(t, sc_count_marshal_plans(&cache), 3)

	hooks_a := [?]Custom_Marshal_Entry{{id = typeid_of(Sc_Hex), fn = sc_marshal_hex}}
	hooks_b := [?]Custom_Marshal_Entry{{id = typeid_of(Sc_Hex), fn = sc_marshal_hex_alt}}
	ma := MARSHAL_DEFAULT
	ma.cache = &cache
	ma.custom_marshalers = hooks_a[:]
	mb := MARSHAL_DEFAULT
	mb.cache = &cache
	mb.custom_marshalers = hooks_b[:]
	hook_doc := Sc_Hook_Doc{color = Sc_Hex(0x2a), name = "x"}
	a1, ae1 := marshal_string(hook_doc, ma)
	testing.expect_value(t, ae1, Marshal_Error.None)
	testing.expect_value(t, string(a1), `{"color":"0x2a","name":"x"}`)
	delete(a1)
	b1, be1 := marshal_string(hook_doc, mb)
	testing.expect_value(t, be1, Marshal_Error.None)
	testing.expect_value(t, string(b1), `{"color":"hex:2a","name":"x"}`)
	delete(b1)
	testing.expect_value(t, sc_count_marshal_plans(&cache), 5)

	uhooks := [?]Custom_Unmarshal_Entry{{id = typeid_of(Sc_Hex), fn = sc_unmarshal_hex}}
	uo := UNMARSHAL_DEFAULT
	uo.cache = &cache
	uo.custom_unmarshalers = uhooks[:]
	hd: Sc_Hook_Doc
	uerr := unmarshal_string(`{"color":"0x2a","name":"u"}`, &hd, uo)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, u32(hd.color), u32(0x2a))
	testing.expect_value(t, hd.name, "u")
	delete(hd.name)
	testing.expect_value(t, sc_count_unmarshal_plans(&cache), 1)

	uo2 := UNMARSHAL_DEFAULT
	uo2.cache = &cache
	hd2: Sc_Hook_Doc
	uerr2 := unmarshal_string(`{"color":42,"name":"v"}`, &hd2, uo2)
	testing.expect_value(t, uerr2.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, u32(hd2.color), u32(42))
	delete(hd2.name)
	testing.expect_value(t, sc_count_unmarshal_plans(&cache), 2)

	uo3 := UNMARSHAL_DEFAULT
	uo3.cache = &cache
	uo3.disallow_unknown_fields = true
	hd3: Sc_Hook_Doc
	testing.expect_value(t, unmarshal_string(`{"color":1,"name":"w"}`, &hd3, uo3).kind, Unmarshal_Error_Kind.None)
	delete(hd3.name)
	testing.expect_value(t, sc_count_unmarshal_plans(&cache), 3)
	schema_cache_destroy(&cache)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
Sc_Fail_Alloc :: struct {
	track:   mem.Tracking_Allocator,
	calls:   int,
	fail_at: int,
	failed:  bool,
}

@(private)
sc_fail_alloc_proc :: proc(
	ad: rawptr,
	mode: runtime.Allocator_Mode,
	size, align: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Sc_Fail_Alloc)(ad)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if st.calls == st.fail_at {
			st.calls += 1
			st.failed = true
			return nil, .Out_Of_Memory
		}
		st.calls += 1
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	backing := mem.tracking_allocator(&st.track)
	return backing.procedure(backing.data, mode, size, align, old_memory, old_size, loc)
}

@(test)
test_schema_cache_allocation_failure_each_step :: proc(t: ^testing.T) {
	src := `{"title":"root","items":[{"id":1,"name":"a"},{"id":2,"name":"b"}],"child":{"title":"kid","items":[],"child":null}}`
	base_doc: Sc_Doc
	defer sc_free_doc(&base_doc, context.allocator)
	testing.expect_value(t, unmarshal_string(src, &base_doc).kind, Unmarshal_Error_Kind.None)
	base_json, merr := marshal_string(base_doc)
	testing.expect_value(t, merr, Marshal_Error.None)
	defer delete(base_json)

	failures := 0
	finished := false
	for fail_at in 0 ..< 16 {
		st: Sc_Fail_Alloc
		mem.tracking_allocator_init(&st.track, context.allocator)
		st.fail_at = fail_at
		cache: Schema_Cache
		schema_cache_init(&cache, runtime.Allocator{data = &st, procedure = sc_fail_alloc_proc})
		uopts := UNMARSHAL_DEFAULT
		uopts.cache = &cache
		mopts := MARSHAL_DEFAULT
		mopts.cache = &cache

		doc: Sc_Doc
		uerr := unmarshal_string(src, &doc, uopts)
		testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
		out, oerr := marshal_string(doc, mopts)
		testing.expect_value(t, oerr, Marshal_Error.None)
		testing.expect_value(t, string(out), string(base_json))
		delete(out)
		out2, oerr2 := marshal_string(doc, mopts)
		testing.expect_value(t, oerr2, Marshal_Error.None)
		testing.expect_value(t, string(out2), string(base_json))
		delete(out2)
		doc2: Sc_Doc
		testing.expect_value(t, unmarshal_string(src, &doc2, uopts).kind, Unmarshal_Error_Kind.None)
		sc_free_doc(&doc, context.allocator)
		sc_free_doc(&doc2, context.allocator)

		if st.failed { failures += 1 }
		schema_cache_destroy(&cache)
		testing.expect_value(t, len(st.track.allocation_map), 0)
		testing.expect_value(t, len(st.track.bad_free_array), 0)
		testing.expect_value(t, st.track.current_memory_allocated, i64(0))
		mem.tracking_allocator_destroy(&st.track)
		if !st.failed {
			finished = true
			break
		}
	}
	testing.expect(t, failures >= 4, "expected every cache allocation to be tried")
	testing.expect(t, finished, "expected a non-failing pass")
}

@(test)
test_schema_cache_destroy_empty :: proc(t: ^testing.T) {
	cache: Schema_Cache
	schema_cache_destroy(&cache)
	schema_cache_init(&cache)
	schema_cache_destroy(&cache)
	testing.expect(t, cache.allocator.procedure == nil && cache.marshal_head == nil && cache.unmarshal_head == nil)
}
