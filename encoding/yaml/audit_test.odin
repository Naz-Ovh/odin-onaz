// Regression tests for YAML 1.2 Core Schema compliance, hostile input limits,
// round-trip preservation, marshal quoting, and edit_scalar hardening.
package yaml

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_audit_dup_keys :: proc(t: ^testing.T) {
	// Duplicate keys rejected by default in block and flow maps
	for src in ([?]string{
		"a: 1\na: 2\n",
		"{a: 1, a: 2}\n",
		"a: 1\n\"a\": 2\n",
		"'a': 1\n\"\\x61\": 2\n",
		"17: a\n0x11: b\n",
		"null: 1\n~: 2\n",
		": a\n: b\n",
	}) {
		doc, err := parse(src)
		defer document_destroy(&doc)
		testing.expectf(t, err.code == .Dup_Key, "expected Dup_Key for %q, got %v", src, err.code)
		testing.expectf(t, err.span.start_line >= 1 && err.span.start_col >= 1, "expected positioned Dup_Key for %q", src)
	}

	// Specific position on second key
	doc_pos, err_pos := parse("a: 1\na: 2\n")
	defer document_destroy(&doc_pos)
	testing.expect_value(t, err_pos.code, Error_Code.Dup_Key)
	testing.expect_value(t, err_pos.span.start_line, u32(2))
	testing.expect_value(t, err_pos.span.start_col, u32(1))

	// Distinct resolved types are not duplicates
	doc_distinct, err_distinct := parse("1: a\n\"1\": b\nnull: 1\n\"null\": 2\n")
	defer document_destroy(&doc_distinct)
	testing.expect_value(t, err_distinct.code, Error_Code.None)

	// dup_keys = true allows duplicates
	opts := OPTS_DEFAULT
	opts.dup_keys = true
	doc_ok, err_ok := parse("a: 1\na: 2\n", opts)
	defer document_destroy(&doc_ok)
	testing.expect_value(t, err_ok.code, Error_Code.None)
}

@(test)
test_audit_utf8_bom_and_alias_errors :: proc(t: ^testing.T) {
	doc1, err1 := parse("\xEF\xBB\xBFa: 1\n")
	defer document_destroy(&doc1)
	testing.expect_value(t, err1.code, Error_Code.None)
	v1, ok1 := as_int(&doc1, map_get(&doc1, doc1.root, "a"))
	testing.expect(t, ok1 && v1 == 1, "BOM stripped before first key")

	doc2, err2 := parse("\xEF\xBB\xBF---\na: 1\n")
	defer document_destroy(&doc2)
	testing.expect_value(t, err2.code, Error_Code.None)
	v2, ok2 := as_int(&doc2, map_get(&doc2, doc2.root, "a"))
	testing.expect(t, ok2 && v2 == 1, "BOM before document start marker")

	st3, err3 := parse_stream("a: 1\n...\n\xEF\xBB\xBF---\nb: 2\n")
	defer stream_destroy(&st3)
	testing.expect_value(t, err3.code, Error_Code.None)
	testing.expect_value(t, len(st3.docs), 2)

	st4, err4 := parse_stream("a: 1\n\xEF\xBB\xBF---\nb: 2\n")
	defer stream_destroy(&st4)
	testing.expect_value(t, err4.code, Error_Code.None)
	testing.expect_value(t, len(st4.docs), 2)

	// BOM must not shift line/col numbers
	doc_bad, err_bad := parse("\xEF\xBB\xBFa: *nope\n")
	defer document_destroy(&doc_bad)
	testing.expect_value(t, err_bad.code, Error_Code.Alias)
	testing.expect_value(t, err_bad.span.start_line, u32(1))
	testing.expect_value(t, err_bad.span.start_col, u32(4))

	doc_alias, err_alias := parse("a: *nope\n")
	defer document_destroy(&doc_alias)
	testing.expect_value(t, err_alias.code, Error_Code.Alias)
	testing.expect_value(t, err_alias.span.start_line, u32(1))
	testing.expect_value(t, err_alias.span.start_col, u32(4))
}

@(test)
test_audit_tags_and_core_schema :: proc(t: ^testing.T) {
	Tag_Check :: struct {
		s1: string,
		s2: string,
		s3: string,
		s4: string,
		n1: Maybe(string),
	}
	src := `
s1: !!str 123
s2: !!str true
s3: !<tag:yaml.org,2002:str> 5
s4: !!str null
n1: !!null ""
`
	doc, err := parse(src)
	defer document_destroy(&doc)
	testing.expect_value(t, err.code, Error_Code.None)

	n_s1 := map_get(&doc, doc.root, "s1")
	n_s2 := map_get(&doc, doc.root, "s2")
	n_s3 := map_get(&doc, doc.root, "s3")
	n_s4 := map_get(&doc, doc.root, "s4")
	n_n1 := map_get(&doc, doc.root, "n1")
	testing.expect_value(t, scalar_kind(&doc, n_s1), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&doc, n_s2), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&doc, n_s3), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&doc, n_s4), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&doc, n_n1), Scalar_Kind.Null)

	_, iok := as_int(&doc, n_s1)
	_, bok := as_bool(&doc, n_s2)
	testing.expect(t, !iok, "!!str 123 must not parse as int")
	testing.expect(t, !bok, "!!str true must not parse as bool")
	testing.expect(t, !is_null_val(&doc, n_s4), "!!str null must not be null")
	testing.expect(t, is_null_val(&doc, n_n1), "!!null \"\" must be null")

	jtxt, jok := to_json(&doc, 0)
	defer delete(jtxt)
	testing.expect(t, jok)
	testing.expect(t, strings.contains(jtxt, `"s1":"123"`))
	testing.expect(t, strings.contains(jtxt, `"s2":"true"`))
	testing.expect(t, strings.contains(jtxt, `"s3":"5"`))
	testing.expect(t, strings.contains(jtxt, `"s4":"null"`))
	testing.expect(t, strings.contains(jtxt, `"n1":null`))

	tc: Tag_Check
	defer {
		delete(tc.s1)
		delete(tc.s2)
		delete(tc.s3)
		delete(tc.s4)
	}
	uerr := unmarshal_string(src, &tc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, tc.s1, "123")
	testing.expect_value(t, tc.s2, "true")
	testing.expect_value(t, tc.s3, "5")
	testing.expect_value(t, tc.s4, "null")
	_, has_n1 := tc.n1.?
	testing.expect(t, !has_n1, "!!null \"\" unmarshals into Maybe as nil")

	Bad_Bool :: struct {
		s2: bool,
	}
	bb: Bad_Bool
	testing.expect_value(t, unmarshal_string("s2: !!str true\n", &bb).kind, Unmarshal_Error_Kind.Type_Mismatch)

	// Invalid tagged scalars fail with .Tag
	for bad in ([?]string{"a: !!int abc\n", "a: !!bool maybe\n", "a: !!float nope\n", "a: !!null notnull\n"}) {
		bd, berr := parse(bad)
		defer document_destroy(&bd)
		testing.expectf(t, berr.code == .Tag, "expected Tag error for %q, got %v", bad, berr.code)
	}

	// Empty !!map and !!seq nodes
	dm, em := parse("--- !!map\n")
	defer document_destroy(&dm)
	testing.expect_value(t, em.code, Error_Code.None)
	testing.expect(t, dm.root != nil && dm.root.kind == .Map, "!!map empty gives Map")
	jm, jmok := to_json(&dm, 0)
	defer delete(jm)
	testing.expect(t, jmok && jm == "{}")

	ds, es := parse("--- !!seq\n")
	defer document_destroy(&ds)
	testing.expect_value(t, es.code, Error_Code.None)
	testing.expect(t, ds.root != nil && ds.root.kind == .Seq, "!!seq empty gives Seq")
	js, jsok := to_json(&ds, 0)
	defer delete(js)
	testing.expect(t, jsok && js == "[]")
}

@(test)
test_audit_core_schema_case_and_numbers :: proc(t: ^testing.T) {
	// Core Schema strict case rules & numeric forms
	schema_src := `
b_bad: tRUE
b_ok1: True
b_ok2: TRUE
n_bad: nUlL
n_ok1: Null
n_ok2: NULL
f_bad1: .iNf
f_bad2: .nAn
f_ok1: .INF
f_ok2: -.Inf
f_ok3: .NaN
int_oct_like: 017
int_plus: +12
flt_trail: 1.
flt_lead: .5
`
	sd, serr := parse(schema_src)
	defer document_destroy(&sd)
	testing.expect_value(t, serr.code, Error_Code.None)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "b_bad")), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "b_ok1")), Scalar_Kind.Bool)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "b_ok2")), Scalar_Kind.Bool)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "n_bad")), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "n_ok1")), Scalar_Kind.Null)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "n_ok2")), Scalar_Kind.Null)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "f_bad1")), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "f_bad2")), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "f_ok1")), Scalar_Kind.Float)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "f_ok2")), Scalar_Kind.Float)
	testing.expect_value(t, scalar_kind(&sd, map_get(&sd, sd.root, "f_ok3")), Scalar_Kind.Float)

	i_017, ok_017 := as_int(&sd, map_get(&sd, sd.root, "int_oct_like"))
	i_p12, ok_p12 := as_int(&sd, map_get(&sd, sd.root, "int_plus"))
	f_1d, ok_1d := as_float(&sd, map_get(&sd, sd.root, "flt_trail"))
	f_d5, ok_d5 := as_float(&sd, map_get(&sd, sd.root, "flt_lead"))
	testing.expect(t, ok_017 && i_017 == 17)
	testing.expect(t, ok_p12 && i_p12 == 12)
	testing.expect(t, ok_1d && math.abs(f_1d - 1.0) < 1e-9)
	testing.expect(t, ok_d5 && math.abs(f_d5 - 0.5) < 1e-9)

	sj, sjok := to_json(&sd, 0)
	defer delete(sj)
	testing.expect(t, sjok)
	testing.expect(t, strings.contains(sj, `"int_oct_like":17`))
	testing.expect(t, strings.contains(sj, `"int_plus":12`))
	testing.expect(t, strings.contains(sj, `"flt_trail":1.0`))
	testing.expect(t, strings.contains(sj, `"flt_lead":0.5`))
}

@(test)
test_audit_crlf_and_rejections :: proc(t: ^testing.T) {
	// CRLF normalization inside | and > and folding
	cdoc, cerr := parse("lit: |\r\n  l1\r\n  l2\r\nfld: >\r\n  l1\r\n  l2\r\n")
	defer document_destroy(&cdoc)
	testing.expect_value(t, cerr.code, Error_Code.None)
	lit, _ := scalar_string(&cdoc, map_get(&cdoc, cdoc.root, "lit"))
	defer delete(lit)
	fld, _ := scalar_string(&cdoc, map_get(&cdoc, cdoc.root, "fld"))
	defer delete(fld)
	testing.expect_value(t, lit, "l1\nl2\n")
	testing.expect_value(t, fld, "l1 l2\n")

	// Positioned rejections: C0 control chars, NUL bytes, empty anchor/alias, empty flow, %YAML major != 1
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
	}
	for bc in bad_cases {
		d, e := parse(bc.src)
		defer document_destroy(&d)
		testing.expectf(t, e.code == bc.code, "expected %v for %q, got %v", bc.code, bc.src, e.code)
		testing.expectf(t, e.span.start_line >= 1 && e.span.start_col >= 1, "expected positioned error for %q", bc.src)
	}
}

@(test)
test_audit_hostile_inputs_and_limits :: proc(t: ^testing.T) {
	// 9-level billion laughs must fail fast with .Limit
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
	ldoc, lerr := parse(laughs)
	elapsed := time.since(t0)
	defer document_destroy(&ldoc)
	testing.expect_value(t, lerr.code, Error_Code.Limit)
	testing.expectf(t, elapsed < 10 * time.Millisecond, "billion laughs parse took %v", elapsed)

	// Small doc with max_alias_nodes override
	small_laughs := "a: &a [1, 2, 3]\nb: [*a, *a]\n"
	lim_opts := OPTS_DEFAULT
	lim_opts.max_alias_nodes = 5
	sd_bad, serr_bad := parse(small_laughs, lim_opts)
	defer document_destroy(&sd_bad)
	testing.expect_value(t, serr_bad.code, Error_Code.Limit)

	unlim_opts := OPTS_DEFAULT
	unlim_opts.max_alias_nodes = 0
	sd_ok, serr_ok := parse(small_laughs, unlim_opts)
	defer document_destroy(&sd_ok)
	testing.expect_value(t, serr_ok.code, Error_Code.None)

	// Programmatic billion laughs checked in resolve_aliases and to_json
	pdoc := doc_new()
	defer document_destroy(&pdoc)
	pdoc.max_alias_nodes = 100
	root_m, _ := new_map(&pdoc)
	set_root(&pdoc, root_m)
	prev_key, _ := new_string(&pdoc, "x")
	_ = set_anchor(&pdoc, prev_key, "k0")
	lvl0, _ := new_seq(&pdoc)
	_ = set_anchor(&pdoc, lvl0, "s0")
	for _ in 0 ..< 4 {
		item, _ := new_int(&pdoc, 1)
		_ = seq_push(&pdoc, lvl0, item)
	}
	prev := lvl0
	_ = map_set(&pdoc, root_m, "l0", lvl0)
	for lvl in 1 ..= 6 {
		cur, _ := new_seq(&pdoc)
		_ = set_anchor(&pdoc, cur, fmt.tprintf("s%d", lvl))
		for _ in 0 ..< 4 {
			al, _ := new_alias(&pdoc, prev)
			_ = seq_push(&pdoc, cur, al)
		}
		_ = map_set(&pdoc, root_m, fmt.tprintf("l%d", lvl), cur)
		prev = cur
	}
	free_all(context.temp_allocator)

	jfail, jok := to_json(&pdoc, 0)
	defer delete(jfail)
	testing.expect(t, !jok && len(jfail) == 0, "to_json rejects alias explosion with no partial result")
	testing.expect(t, !resolve_aliases(&pdoc), "resolve_aliases rejects alias explosion")

	// Deep flow nesting fails with .Limit fast
	b_open: strings.Builder
	strings.builder_init_len_cap(&b_open, 0, 2048)
	defer strings.builder_destroy(&b_open)
	for _ in 0 ..< 2000 {
		strings.write_byte(&b_open, '[')
	}
	ddoc, derr := parse(strings.to_string(b_open))
	defer document_destroy(&ddoc)
	testing.expect_value(t, derr.code, Error_Code.Limit)

	// max_size fails with .Limit
	sopts := OPTS_DEFAULT
	sopts.max_size = 4
	sdoc, serr := parse("a: 12345", sopts)
	defer document_destroy(&sdoc)
	testing.expect_value(t, serr.code, Error_Code.Limit)

	// Input longer than max(u32) is rejected with .Limit regardless of max_size
	over_u32 := check_input_size(u64(max(u32)) + 1, 0)
	testing.expect_value(t, over_u32.code, Error_Code.Limit)
	over_u32_with_max := check_input_size(u64(max(u32)) + 1, 64)
	testing.expect_value(t, over_u32_with_max.code, Error_Code.Limit)
}

@(test)
test_audit_roundtrip_editor_and_overflow_pos :: proc(t: ^testing.T) {
	// a: |+\n  x\n\n -> emit -> parse keeps "x\n\n"
	src_keep := "a: |+\n  x\n\n"
	d1, e1 := parse(src_keep)
	defer document_destroy(&d1)
	testing.expect_value(t, e1.code, Error_Code.None)
	emitted1, ok1 := emit(&d1)
	defer delete(emitted1)
	testing.expect(t, ok1)
	d2, e2 := parse(emitted1)
	defer document_destroy(&d2)
	testing.expect_value(t, e2.code, Error_Code.None)
	v2, _ := scalar_string(&d2, map_get(&d2, d2.root, "a"))
	defer delete(v2)
	testing.expect_value(t, v2, "x\n\n")

	src_keep_mid := "a: |+\n  x\n\nb: 1\n"
	dm1, em1 := parse(src_keep_mid)
	defer document_destroy(&dm1)
	testing.expect_value(t, em1.code, Error_Code.None)
	emit_mid, eok_mid := emit(&dm1)
	defer delete(emit_mid)
	testing.expect(t, eok_mid)
	dm2, em2 := parse(emit_mid)
	defer document_destroy(&dm2)
	testing.expect_value(t, em2.code, Error_Code.None)
	vm2, _ := scalar_string(&dm2, map_get(&dm2, dm2.root, "a"))
	defer delete(vm2)
	testing.expect_value(t, vm2, "x\n\n")

	// True / NULL re-emit as bool / null, not strings
	dt, et := parse("b: True\nn: NULL\n")
	defer document_destroy(&dt)
	testing.expect_value(t, et.code, Error_Code.None)
	et_s, et_ok := emit(&dt)
	defer delete(et_s)
	testing.expect(t, et_ok)
	dt2, et2 := parse(et_s)
	defer document_destroy(&dt2)
	testing.expect_value(t, et2.code, Error_Code.None)
	testing.expect_value(t, scalar_kind(&dt2, map_get(&dt2, dt2.root, "b")), Scalar_Kind.Bool)
	testing.expect_value(t, scalar_kind(&dt2, map_get(&dt2, dt2.root, "n")), Scalar_Kind.Null)

	// Table test: marshal -> parse/unmarshal round-trip preserves exact string values
	String_Wrap :: struct {
		val: string,
	}
	round_trip_cases := [?]string{
		"yes",
		"1.0",
		": ",
		"#x",
		" leading",
		"trailing ",
		"null",
		"~",
		"0x1F",
		"@x",
		"*a",
		"-",
		"?",
		":",
		"a\nb\n",
		"a\nb",
		"a\nb\n\n",
		"True",
		"NULL",
		".inf",
		"-.inf",
		".nan",
		"017",
		"+12",
		"1.",
		".5",
	}
	for tc in round_trip_cases {
		enc, merr := marshal_string(String_Wrap{val = tc})
		defer delete(enc)
		testing.expectf(t, merr == .None, "marshal %q failed: %v", tc, merr)

		pdoc, perr := parse(enc)
		defer document_destroy(&pdoc)
		testing.expectf(t, perr.code == .None, "reparse %q (%q) failed: %v", tc, enc, perr.code)
		val_node := map_get(&pdoc, pdoc.root, "val")
		testing.expectf(t, scalar_kind(&pdoc, val_node) == .String, "kind for %q (%q) was %v", tc, enc, scalar_kind(&pdoc, val_node))

		out: String_Wrap
		defer delete(out.val)
		uerr := unmarshal_string(enc, &out)
		testing.expectf(t, uerr.kind == .None && out.val == tc, "roundtrip %q -> %q (%q) failed: %v", tc, out.val, enc, uerr.kind)
	}
}

@(test)
test_audit_editor_and_overflow_pos :: proc(t: ^testing.T) {
	// edit_scalar hardening
	inj1, ierr1 := edit_scalar("a: 1\n", "a", "x\ny: 2")
	defer delete(inj1)
	testing.expect(t, ierr1.code != .None, "edit_scalar rejects key injection")

	inj2, ierr2 := edit_scalar("{a: 1, b: 2}\n", "a", "1, c: 3")
	defer delete(inj2)
	testing.expect(t, ierr2.code != .None, "edit_scalar rejects flow key injection")

	dup_ed, dup_err := edit_scalar("a: 1\na: 2\n", "a", "3")
	defer delete(dup_ed)
	testing.expect_value(t, dup_err.code, Error_Code.Dup_Key)

	seq_ed, seq_err := edit_scalar("l:\n  - a\n  - b\n", "l.1", "z")
	defer delete(seq_ed)
	testing.expect_value(t, seq_err.code, Error_Code.None)
	testing.expect_value(t, seq_ed, "l:\n  - a\n  - z\n")

	// Unmarshal_Error line and column for integer overflow beyond i64/u64
	Big_Int :: struct {
		x: i64,
		y: u64,
	}
	bi: Big_Int
	ov1 := unmarshal_string("\nx: 99999999999999999999999\n", &bi)
	testing.expect_value(t, ov1.kind, Unmarshal_Error_Kind.Integer_Overflow)
	testing.expect_value(t, ov1.line, 2)
	testing.expect_value(t, ov1.column, 4)

	ov2 := unmarshal_string("y: -5\n", &bi)
	testing.expect_value(t, ov2.kind, Unmarshal_Error_Kind.Integer_Overflow)
	testing.expect_value(t, ov2.line, 1)
	testing.expect_value(t, ov2.column, 4)
}
