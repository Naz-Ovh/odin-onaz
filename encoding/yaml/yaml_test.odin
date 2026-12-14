// Unit tests and official yaml-test-suite verification for the cyaml-ported
// pure-Odin YAML 1.2 package (parser, events, JSON, builder, and emitter).
package yaml

import "core:math"
import "core:strings"
import "core:testing"

@(test)
test_core_schema_and_types :: proc(t: ^testing.T) {
	src := `
n1: null
n2: ~
n3:
b1: true
b2: False
yes_word: yes
no_word: no
on_word: on
i1: -42
i2: 0x2A
i3: 0o52
f1: 3.14e-2
f_inf: .inf
f_ninf: -.inf
f_nan: .nan
quoted_num: "42"
`
	doc, err := parse(src)
	defer document_destroy(&doc)
	testing.expect_value(t, err.code, Error_Code.None)
	r := doc.root
	testing.expect(t, r != nil && r.kind == .Map, "root should be map")

	testing.expect(t, is_null_val(&doc, map_get(&doc, r, "n1")), "n1 null")
	testing.expect(t, is_null_val(&doc, map_get(&doc, r, "n2")), "n2 tilde")
	testing.expect(t, is_null_val(&doc, map_get(&doc, r, "n3")), "n3 empty")

	b1, ok1 := as_bool(&doc, map_get(&doc, r, "b1"))
	testing.expect(t, ok1 && b1, "b1 true")
	b2, ok2 := as_bool(&doc, map_get(&doc, r, "b2"))
	testing.expect(t, ok2 && !b2, "b2 false")

	yw := map_get(&doc, r, "yes_word")
	testing.expect_value(t, scalar_kind(&doc, yw), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&doc, map_get(&doc, r, "no_word")), Scalar_Kind.String)
	testing.expect_value(t, scalar_kind(&doc, map_get(&doc, r, "on_word")), Scalar_Kind.String)

	i1, iok1 := as_int(&doc, map_get(&doc, r, "i1"))
	i2, iok2 := as_int(&doc, map_get(&doc, r, "i2"))
	i3, iok3 := as_int(&doc, map_get(&doc, r, "i3"))
	testing.expect(t, iok1 && i1 == -42 && iok2 && i2 == 42 && iok3 && i3 == 42, "dec/hex/oct ints")

	f1, fok1 := as_float(&doc, map_get(&doc, r, "f1"))
	testing.expect(t, fok1 && math.abs(f1 - 0.0314) < 1e-9, "float")
	finf, fok2 := as_float(&doc, map_get(&doc, r, "f_inf"))
	fninf, fok3 := as_float(&doc, map_get(&doc, r, "f_ninf"))
	fnan, fok4 := as_float(&doc, map_get(&doc, r, "f_nan"))
	testing.expect(t, fok2 && math.is_inf(finf, 1), "+inf")
	testing.expect(t, fok3 && math.is_inf(fninf, -1), "-inf")
	testing.expect(t, fok4 && math.is_nan(fnan), "nan")

	testing.expect_value(t, scalar_kind(&doc, map_get(&doc, r, "quoted_num")), Scalar_Kind.String)
}

@(test)
test_scalars_and_escapes :: proc(t: ^testing.T) {
	src := `
single: 'it''s a ''test'''
double: "line1\nline2\t\x41\u03A9\U0001F600"
cont: "hello \
  world"
lit_strip: |-
  alpha
  beta

fold_clip: >
  one
  two

  three
`
	doc, err := parse(src)
	defer document_destroy(&doc)
	testing.expect_value(t, err.code, Error_Code.None)

	s1, _ := scalar_string(&doc, map_get(&doc, doc.root, "single"))
	defer delete(s1)
	testing.expect_value(t, s1, "it's a 'test'")

	s2, _ := scalar_string(&doc, map_get(&doc, doc.root, "double"))
	defer delete(s2)
	testing.expect_value(t, s2, "line1\nline2\tAΩ😀")

	s3, _ := scalar_string(&doc, map_get(&doc, doc.root, "cont"))
	defer delete(s3)
	testing.expect_value(t, s3, "hello world")

	s4, _ := scalar_string(&doc, map_get(&doc, doc.root, "lit_strip"))
	defer delete(s4)
	testing.expect_value(t, s4, "alpha\nbeta")

	s5, _ := scalar_string(&doc, map_get(&doc, doc.root, "fold_clip"))
	defer delete(s5)
	testing.expect_value(t, s5, "one two\nthree\n")
}

@(test)
test_collections_anchors_and_streams :: proc(t: ^testing.T) {
	src := `---
# top comment
base: &base
  host: localhost
  port: 8080
ref: *base
items: [1, {k: v}, "x"]
...
---
second: doc
`
	opts := OPTS_DEFAULT
	opts.preserve_comments = true
	stream, err := parse_stream(src, opts)
	defer stream_destroy(&stream)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, len(stream.docs), 2)
	testing.expect(t, len(stream.docs[0].comments) == 1, "preserved comment")

	ok := resolve_aliases(&stream.docs[0])
	testing.expect(t, ok, "resolve aliases")
	ref := map_get(&stream.docs[0], stream.docs[0].root, "ref")
	testing.expect(t, ref != nil && ref.kind == .Map, "alias replaced with map copy")
	port, pok := as_int(&stream.docs[0], map_get(&stream.docs[0], ref, "port"))
	testing.expect(t, pok && port == 8080, "alias port matches")

	dopts := OPTS_DEFAULT
	dopts.max_depth = 2
	d_bad, derr := parse("a:\n  b:\n    c: 1\n", dopts)
	defer document_destroy(&d_bad)
	testing.expect(t, derr.code != .None, "max_depth enforced")
}

@(test)
test_builder_events_json_emit :: proc(t: ^testing.T) {
	doc := doc_new()
	defer document_destroy(&doc)

	root, mok := new_map(&doc)
	testing.expect(t, mok, "new_map")
	set_root(&doc, root)

	v_name, _ := new_string(&doc, "Fast Download Manager")
	v_port, _ := new_int(&doc, 9000)
	seq, _ := new_seq(&doc)
	s1, _ := new_string(&doc, "linux")
	s2, _ := new_string(&doc, "windows")
	testing.expect(t, seq_push(&doc, seq, s1) && seq_push(&doc, seq, s2), "seq_push")
	testing.expect(t, map_set(&doc, root, "port", v_port), "map_set port")
	testing.expect(t, map_set(&doc, root, "name", v_name), "map_set name")
	testing.expect(t, map_set(&doc, root, "targets", seq), "map_set targets")

	map_sort_recursive(&doc, doc.root)
	p0, _ := map_at(doc.root, 0)
	testing.expect_value(t, span_slice(&doc, p0.key.span), "name")

	emitted, eok := emit(&doc)
	defer delete(emitted)
	testing.expect(t, eok, "emit")

	reparsed, perr := parse(emitted)
	defer document_destroy(&reparsed)
	testing.expect_value(t, perr.code, Error_Code.None)

	j1, jok1 := to_json(&doc, 0)
	defer delete(j1)
	j2, jok2 := to_json(&reparsed, 0)
	defer delete(j2)
	testing.expectf(t, jok1 && jok2 && j1 == j2, "JSON round-trip matches: j1=%s j2=%s emitted=%s", j1, j2, emitted)

	v_ok, _ := new_bool(&doc, true)
	bval, bok := as_bool(&doc, v_ok)
	testing.expect(t, bok && bval, "new_bool")

	ev, evok := events(&doc)
	defer delete(ev)
	testing.expect(t, evok && strings.contains(ev, "=VAL :Fast Download Manager"), "events output")
}
