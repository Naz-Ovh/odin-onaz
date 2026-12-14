// Regression tests for every required behaviour in the new onaz:encoding/yaml
// parser: Core Schema values, explicit tags, duplicate keys, BOM/positions,
// escape/control/tab rejections, limits, aliases, navigation, and output.
package yaml

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_audit_dup_keys_and_options :: proc(t: ^testing.T) {
	for src in ([?]string{
		"a: 1\na: 2\n",
		"{a: 1, a: 2}\n",
		"a: 1\n\"a\": 2\n",
		"'a': 1\n\"\\x61\": 2\n",
		"17: a\n0x11: b\n",
		"null: 1\n~: 2\n",
		": a\n: b\n",
	}) {
		tree, err := parse(src)
		defer tree_destroy(&tree)
		testing.expectf(t, err.code == .Dup_Key, "expected Dup_Key for %q, got %v", src, err.code)
		testing.expectf(t, err.line >= 1 && err.col >= 1, "expected positioned Dup_Key for %q", src)
	}
	tree_pos, err_pos := parse("a: 1\na: 2\n")
	defer tree_destroy(&tree_pos)
	testing.expect_value(t, err_pos.code, Error_Code.Dup_Key)
	testing.expect_value(t, err_pos.line, u32(2))
	testing.expect_value(t, err_pos.col, u32(1))

	tree_distinct, err_distinct := parse("1: a\n\"1\": b\nnull: 1\n\"null\": 2\n")
	defer tree_destroy(&tree_distinct)
	testing.expect_value(t, err_distinct.code, Error_Code.None)

	opts := OPTS_DEFAULT
	opts.allow_dup_keys = true
	tree_ok, err_ok := parse("a: 1\na: 2\n", opts)
	defer tree_destroy(&tree_ok)
	testing.expect_value(t, err_ok.code, Error_Code.None)

	// Exercise the large-map hash duplicate path (>16 entries).
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	for i in 0 ..< 40 {
		fmt.sbprintf(&b, "k%02d: %d\n", i, i)
	}
	strings.write_string(&b, "k37: dup\n")
	tree_big, err_big := parse(strings.to_string(b))
	defer tree_destroy(&tree_big)
	testing.expect_value(t, err_big.code, Error_Code.Dup_Key)
}

@(test)
test_audit_core_schema_and_numbers :: proc(t: ^testing.T) {
	src := `
n1: null
n2: ~
n3:
b1: true
b2: False
b3: TRUE
yes_word: yes
no_word: no
on_word: on
off_word: off
b_bad: tRUE
n_bad: nUlL
i1: -42
i2: 0x2A
i3: 0o52
i4: 017
i5: +12
f1: 3.14e-2
f2: 1.
f3: .5
f4: .inf
f5: -.Inf
f6: .NaN
f_bad1: .iNf
f_bad2: .nAn
quoted_num: "42"
`
	tree, err := parse(src)
	defer tree_destroy(&tree)
	testing.expect_value(t, err.code, Error_Code.None)
	root := doc_root(&tree, 0)
	testing.expect_value(t, node_kind(&tree, root), Node_Kind.Map)
	get := proc(t: ^testing.T, tr: ^Tree, r: Node_Id, k: string) -> Node_Id {
		id := find_key(tr, r, k)
		testing.expectf(t, id != NO_NODE, "missing key %s", k)
		return id
	}
	for k in ([?]string{"n1", "n2", "n3"}) {
		testing.expect(t, is_null(&tree, get(t, &tree, root, k)), k)
	}
	b1, ok1 := as_bool(&tree, get(t, &tree, root, "b1"))
	b2, ok2 := as_bool(&tree, get(t, &tree, root, "b2"))
	b3, ok3 := as_bool(&tree, get(t, &tree, root, "b3"))
	testing.expect(t, ok1 && b1 && ok2 && !b2 && ok3 && b3)
	for k in ([?]string{"yes_word", "no_word", "on_word", "off_word", "b_bad", "n_bad", "f_bad1", "f_bad2", "quoted_num"}) {
		testing.expect_value(t, scalar_kind(&tree, get(t, &tree, root, k)), Scalar_Kind.String)
	}
	i_vals := [?]i64{-42, 42, 42, 17, 12}
	for k, idx in ([?]string{"i1", "i2", "i3", "i4", "i5"}) {
		v, ok := as_int(&tree, get(t, &tree, root, k))
		testing.expectf(t, ok && v == i_vals[idx], "as_int %s = %d", k, v)
	}
	u, uok := as_uint(&tree, get(t, &tree, root, "i2"))
	testing.expect(t, uok && u == 42)
	f1, fok1 := as_float(&tree, get(t, &tree, root, "f1"))
	f2, fok2 := as_float(&tree, get(t, &tree, root, "f2"))
	f3, fok3 := as_float(&tree, get(t, &tree, root, "f3"))
	finf, fok4 := as_float(&tree, get(t, &tree, root, "f4"))
	fninf, fok5 := as_float(&tree, get(t, &tree, root, "f5"))
	fnan, fok6 := as_float(&tree, get(t, &tree, root, "f6"))
	testing.expect(t, fok1 && math.abs(f1 - 0.0314) < 1e-9)
	testing.expect(t, fok2 && math.abs(f2 - 1.0) < 1e-9)
	testing.expect(t, fok3 && math.abs(f3 - 0.5) < 1e-9)
	testing.expect(t, fok4 && math.is_inf(finf, 1))
	testing.expect(t, fok5 && math.is_inf(fninf, -1))
	testing.expect(t, fok6 && math.is_nan(fnan))

	jt, jok := to_json(&tree)
	defer delete(jt)
	testing.expect(t, jok)
	testing.expect(t, strings.contains(jt, `"i4":17`))
	testing.expect(t, strings.contains(jt, `"i5":12`))
	testing.expect(t, strings.contains(jt, `"f2":1.0`))
	testing.expect(t, strings.contains(jt, `"f3":0.5`))
}

@(test)
test_audit_tags_and_collections :: proc(t: ^testing.T) {
	src := `
s1: !!str 123
s2: !!str true
s3: !<tag:yaml.org,2002:str> 5
s4: !!str null
n1: !!null ""
a1: &anchor value
a2: *anchor
`
	tree, err := parse(src)
	defer tree_destroy(&tree)
	testing.expect_value(t, err.code, Error_Code.None)
	root := doc_root(&tree, 0)
	check_kind := proc(t: ^testing.T, tr: ^Tree, r: Node_Id, k: string, kind: Scalar_Kind) {
		id := find_key(tr, r, k)
		testing.expectf(t, scalar_kind(tr, id) == kind, "kind mismatch for %s: %v", k, scalar_kind(tr, id))
	}
	check_kind(t, &tree, root, "s1", .String)
	check_kind(t, &tree, root, "s2", .String)
	check_kind(t, &tree, root, "s3", .String)
	check_kind(t, &tree, root, "s4", .String)
	check_kind(t, &tree, root, "n1", .Null)
	_, iok := as_int(&tree, find_key(&tree, root, "s1"))
	_, bok := as_bool(&tree, find_key(&tree, root, "s2"))
	testing.expect(t, !iok && !bok)
	testing.expect(t, !is_null(&tree, find_key(&tree, root, "s4")))
	testing.expect(t, is_null(&tree, find_key(&tree, root, "n1")))
	testing.expect_value(t, tag_text(&tree, find_key(&tree, root, "s1")), "!!str")
	testing.expect_value(t, tag_text(&tree, find_key(&tree, root, "s3")), "!<tag:yaml.org,2002:str>")
	base := find_key(&tree, root, "a1")
	al := find_key(&tree, root, "a2")
	testing.expect_value(t, anchor_text(&tree, base), "anchor")
	testing.expect_value(t, node_kind(&tree, al), Node_Kind.Alias)
	testing.expect_value(t, alias_target(&tree, al), base)
	testing.expect(t, strings.contains(val_text(&tree, base), "value"))
	testing.expect(t, !is_null(&tree, al))
	iv, iov := as_int(&tree, al)
	_ = iv
	_ = iov

	jt, jok := to_json(&tree)
	defer delete(jt)
	testing.expect(t, jok)
	testing.expect(t, strings.contains(jt, `"s1":"123"`))
	testing.expect(t, strings.contains(jt, `"n1":null`))

	for bad in ([?]string{"a: !!int abc\n", "a: !!bool maybe\n", "a: !!float nope\n", "a: !!null notnull\n", "a: !!map x\n"}) {
		bd, berr := parse(bad)
		defer tree_destroy(&bd)
		testing.expectf(t, berr.code == .Tag, "expected Tag for %q, got %v", bad, berr.code)
	}
	dm, em := parse("--- !!map\n")
	defer tree_destroy(&dm)
	testing.expect_value(t, em.code, Error_Code.None)
	testing.expect_value(t, node_kind(&dm, doc_root(&dm, 0)), Node_Kind.Map)
	jm, jmok := to_json(&dm)
	defer delete(jm)
	testing.expect(t, jmok && jm == "{}")
	ds, es := parse("--- !!seq\n")
	defer tree_destroy(&ds)
	testing.expect_value(t, es.code, Error_Code.None)
	testing.expect_value(t, node_kind(&ds, doc_root(&ds, 0)), Node_Kind.Seq)
	js, jsok := to_json(&ds)
	defer delete(js)
	testing.expect(t, jsok && js == "[]")
}

@(test)
test_audit_scalars_crlf_and_bom :: proc(t: ^testing.T) {
	src := "single: 'it''s a ''test'''\ndouble: \"line1\\nline2\\t\\x41\\u03A9\\U0001F600\"\r\ncont: \"hello \\\r\n  world\"\r\nlit: |\r\n  l1\r\n  l2\r\nfld: >\r\n  l1\r\n  l2\r\nstrip: |-\n  alpha\n  beta\nkeep: |+\n  x\n\n"
	tree, err := parse(src)
	defer tree_destroy(&tree)
	testing.expect_value(t, err.code, Error_Code.None)
	root := doc_root(&tree, 0)
	v := proc(t: ^testing.T, tr: ^Tree, r: Node_Id, k: string) -> string {
		id := find_key(tr, r, k)
		testing.expectf(t, id != NO_NODE, "missing %s", k)
		return val_text(tr, id)
	}
	testing.expect_value(t, v(t, &tree, root, "single"), "it's a 'test'")
	testing.expect_value(t, v(t, &tree, root, "double"), "line1\nline2\tAΩ😀")
	testing.expect_value(t, v(t, &tree, root, "cont"), "hello world")
	testing.expect_value(t, v(t, &tree, root, "lit"), "l1\nl2\n")
	testing.expect_value(t, v(t, &tree, root, "fld"), "l1 l2\n")
	testing.expect_value(t, v(t, &tree, root, "strip"), "alpha\nbeta")
	testing.expect_value(t, v(t, &tree, root, "keep"), "x\n\n")

	// BOM at stream start and before --- must not shift line/col.
	for bsrc in ([?]string{"\xEF\xBB\xBFa: 1\n", "\xEF\xBB\xBF---\na: 1\n"}) {
		tb, eb := parse(bsrc)
		defer tree_destroy(&tb)
		testing.expect_value(t, eb.code, Error_Code.None)
		vb, vok := as_int(&tb, find_key(&tb, doc_root(&tb, 0), "a"))
		testing.expect(t, vok && vb == 1)
	}
	st3, e3 := parse("a: 1\n...\n\xEF\xBB\xBF---\nb: 2\n")
	defer tree_destroy(&st3)
	testing.expect_value(t, e3.code, Error_Code.None)
	testing.expect_value(t, doc_count(&st3), 2)
	st4, e4 := parse("a: 1\n\xEF\xBB\xBF---\nb: 2\n")
	defer tree_destroy(&st4)
	testing.expect_value(t, e4.code, Error_Code.None)
	testing.expect_value(t, doc_count(&st4), 2)

	tbpal, ebpal := parse("\xEF\xBB\xBFa: *nope\n")
	defer tree_destroy(&tbpal)
	testing.expect_value(t, ebpal.code, Error_Code.Alias)
	testing.expect_value(t, ebpal.line, u32(1))
	testing.expect_value(t, ebpal.col, u32(4))
	ta, ea := parse("a: *nope\n")
	defer tree_destroy(&ta)
	testing.expect_value(t, ea.code, Error_Code.Alias)
	testing.expect_value(t, ea.line, u32(1))
	testing.expect_value(t, ea.col, u32(4))
}

@(test)
test_audit_rejections :: proc(t: ^testing.T) {
	bad_cases := [?]struct {
		src:  string,
		code: Error_Code,
	}{
		{"a: foo\x07bar\n", .Syntax},
		{"a: 'foo\x01bar'\n", .Syntax},
		{"a: \"foo\x0bbar\"\n", .Syntax},
		{"a: |\n  foo\x1fbar\n", .Syntax},
		{"a: foo\x7fbar\n", .Syntax},
		{"a: 1\x00\n", .Syntax},
		{"a: \"x\x00y\"\n", .Syntax},
		{"a: 'x\x00y'\n", .Syntax},
		{"a: |\n  x\x00\n", .Syntax},
		{"a: & b\n", .Anchor},
		{"a: &\n", .Anchor},
		{"a: * b\n", .Alias},
		{"a: *unknown\n", .Alias},
		{"{, }\n", .Syntax},
		{"{a: 1, , b: 2}\n", .Syntax},
		{"[, ]\n", .Syntax},
		{"%YAML 2.0\n---\na: 1\n", .Syntax},
		{"%YAML 0.9\n---\na: 1\n", .Syntax},
		{"a: \"\\xZZ\"\n", .Escape},
		{"a: \"\\x4\"\n", .Escape},
		{"a: \"\\u123\"\n", .Escape},
		{"a: \"\\U0000001\"\n", .Escape},
		{"a: \"\\q\"\n", .Escape},
		{"a: \"\\uD800\"\n", .Escape},
		{"a: \"\\uDFFF\"\n", .Escape},
		{"a: \"\\U0000D800\"\n", .Escape},
		{"a: \"\\U00110000\"\n", .Escape},
		{"a:\n\tb\n", .Indent},
		{"- a\n\t- b\n", .Indent},
	}
	for bc in bad_cases {
		tree, err := parse(bc.src)
		defer tree_destroy(&tree)
		testing.expectf(t, err.code == bc.code, "expected %v for %q, got %v", bc.code, bc.src, err.code)
		testing.expectf(t, err.line >= 1 && err.col >= 1, "expected positioned error for %q", bc.src)
	}
}

@(test)
test_audit_limits_aliases_and_allocations :: proc(t: ^testing.T) {
	laughs := `a: &a ["lol","lol","lol","lol","lol","lol","lol","lol","lol"]
b: &b [*a,*a,*a,*a,*a,*a,*a,*a,*a]
c: &c [*b,*b,*b,*b,*b,*b,*b,*b,*b]
d: &d [*c,*c,*c,*c,*c,*c,*c,*c,*c]
e: &e [*d,*d,*d,*d,*d,*d,*d,*d,*d]
f: &f [*e,*e,*e,*e,*e,*e,*e,*e,*e]
g: &g [*f,*f,*f,*f,*f,*f,*f,*f,*f]
h: &h [*g,*g,*g,*g,*g,*g,*g,*g,*g]
i: &i [*h,*h,*h,*h,*h,*h,*h,*h,*h]
`
	t0 := time.now()
	lt, lerr := parse(laughs)
	elapsed := time.since(t0)
	defer tree_destroy(&lt)
	testing.expect_value(t, lerr.code, Error_Code.Limit)
	testing.expectf(t, elapsed < 50 * time.Millisecond, "billion laughs took %v", elapsed)

	small := "a: &a [1, 2, 3]\nb: [*a, *a]\n"
	lim_opts := OPTS_DEFAULT
	lim_opts.max_alias_nodes = 5
	st_bad, serr_bad := parse(small, lim_opts)
	defer tree_destroy(&st_bad)
	testing.expect_value(t, serr_bad.code, Error_Code.Limit)
	unlim := OPTS_DEFAULT
	unlim.max_alias_nodes = 0
	st_ok, serr_ok := parse(small, unlim)
	defer tree_destroy(&st_ok)
	testing.expect_value(t, serr_ok.code, Error_Code.None)

	// Alias budget is only checked when the document has an alias.
	noalias_opts := OPTS_DEFAULT
	noalias_opts.max_alias_nodes = 1
	na_tree, na_err := parse("a: [1, 2, 3, 4]\n", noalias_opts)
	defer tree_destroy(&na_tree)
	testing.expect_value(t, na_err.code, Error_Code.None)

	depth_opts := OPTS_DEFAULT
	depth_opts.max_depth = 2
	dtree, derr := parse("a:\n  b:\n    c: 1\n", depth_opts)
	defer tree_destroy(&dtree)
	testing.expect_value(t, derr.code, Error_Code.Limit)

	src_open: strings.Builder
	strings.builder_init_len_cap(&src_open, 0, 100000)
	defer strings.builder_destroy(&src_open)
	for _ in 0 ..< 100000 {
		strings.write_byte(&src_open, '[')
	}
	t1 := time.now()
	open_tree, oerr := parse(strings.to_string(src_open))
	open_elapsed := time.since(t1)
	defer tree_destroy(&open_tree)
	testing.expect_value(t, oerr.code, Error_Code.Limit)
	max_d := u32(OPTS_DEFAULT.max_depth)
	testing.expectf(t, oerr.line == 1 && oerr.offset >= max_d - 1 && oerr.offset <= max_d + 4, "100k [ stopped at offset %d col %d", oerr.offset, oerr.col)
	testing.expectf(t, open_elapsed < 50 * time.Millisecond, "100k unclosed [ took %v", open_elapsed)

	strings.builder_reset(&src_open)
	for _ in 0 ..< 100000 {
		strings.write_string(&src_open, "{a: ")
	}
	t2 := time.now()
	brace_tree, berr := parse(strings.to_string(src_open))
	brace_elapsed := time.since(t2)
	defer tree_destroy(&brace_tree)
	testing.expect_value(t, berr.code, Error_Code.Limit)
	testing.expectf(t, berr.line == 1 && berr.offset >= (max_d - 1) * 4 && berr.offset <= max_d * 4 + 4, "100k {a: stopped at offset %d col %d", berr.offset, berr.col)
	testing.expectf(t, brace_elapsed < 50 * time.Millisecond, "100k {a: took %v", brace_elapsed)

	sopts := OPTS_DEFAULT
	sopts.max_size = 4
	sdoc, serr := parse("a: 12345", sopts)
	defer tree_destroy(&sdoc)
	testing.expect_value(t, serr.code, Error_Code.Limit)
	testing.expect_value(t, check_size_limit(u64(max(u32)) + 1, 0).code, Error_Code.Limit)
	testing.expect_value(t, check_size_limit(u64(max(u32)) + 1, 64).code, Error_Code.Limit)

	// No leaks or bad frees under the tracking allocator, including filtered
	// scalars, tag directives, aliases and complex keys.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	complex_src := "%TAG !e! tag:example.com,2000:app/\n---\nbase: &b\n  a: |\n    line1\n    line2\n? [complex, key]\n: value\nref: *b\ntagged: !e!thing \"x\\ny\"\n"
	track_tree, terr := parse(complex_src, OPTS_DEFAULT, alloc)
	testing.expect_value(t, terr.code, Error_Code.None)
	tree_destroy(&track_tree)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_audit_navigation_events_and_json :: proc(t: ^testing.T) {
	src := "---\na: [1, {k: v}]\nb: text\n...\n---\nsecond: doc\n"
	tree, err := parse(src)
	defer tree_destroy(&tree)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, doc_count(&tree), 2)
	root := doc_root(&tree, 0)
	testing.expect_value(t, node_kind(&tree, root), Node_Kind.Map)
	a := find_key(&tree, root, "a")
	b := find_key(&tree, root, "b")
	testing.expect_value(t, key_text(&tree, a), "a")
	testing.expect_value(t, node_kind(&tree, a), Node_Kind.Seq)
	testing.expect_value(t, child_count(&tree, a), 2)
	first := first_child(&tree, a)
	second := next_sibling(&tree, first)
	testing.expect(t, first != NO_NODE && second != NO_NODE)
	testing.expect_value(t, val_text(&tree, first), "1")
	testing.expect_value(t, node_kind(&tree, second), Node_Kind.Map)
	line, col := node_pos(&tree, b)
	testing.expect(t, line >= 3 && col >= 1)
	testing.expect_value(t, find_key(&tree, root, "missing"), NO_NODE)

	ev, evok := events(&tree)
	defer delete(ev)
	testing.expect(t, evok)
	testing.expect_value(t, ev, "+STR\n+DOC ---\n+MAP\n=VAL :a\n+SEQ []\n=VAL :1\n+MAP {}\n=VAL :k\n=VAL :v\n-MAP\n-SEQ\n=VAL :b\n=VAL :text\n-MAP\n-DOC ...\n+DOC ---\n+MAP\n=VAL :second\n=VAL :doc\n-MAP\n-DOC\n-STR\n")
	jt, jok := to_json(&tree)
	defer delete(jt)
	testing.expect(t, jok)
	testing.expect_value(t, jt, `[{"a":[1,{"k":"v"}],"b":"text"},{"second":"doc"}]`)
}
