// Comprehensive YAML 1.2 Core Schema, scanner/parser, anchor/merge,
// stream, error, and emit round-trip tests for onaz:yaml.
package yaml

import "core:math"
import "core:testing"

@(test)
test_yaml_core_schema :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `
nil_tilde: ~
nil_word: null
nil_empty:
b_true: true
b_cap: TRUE
b_false: False
w_yes: yes
w_no: no
w_on: on
w_off: off
i_dec: -42
i_hex: 0x2A
i_oct: 0o52
f_std: 3.14
f_exp: 1.5e2
f_inf: .inf
f_ninf: -.Inf
f_nan: .NaN
forced_str: !!str 12345
forced_int: !!int "99"
`
	doc, err := parse(src)
	defer document_destroy(&doc)
	testing.expect_value(t, err.kind, Error_Kind.None)

	testing.expect_value(t, map_get(doc.root, "nil_tilde").kind, Node_Kind.Null)
	testing.expect_value(t, map_get(doc.root, "nil_word").kind, Node_Kind.Null)
	testing.expect_value(t, map_get(doc.root, "nil_empty").kind, Node_Kind.Null)

	b1, ok1 := as_bool(map_get(doc.root, "b_true"))
	b2, ok2 := as_bool(map_get(doc.root, "b_cap"))
	b3, ok3 := as_bool(map_get(doc.root, "b_false"))
	testing.expect(t, ok1 && b1 && ok2 && b2 && ok3 && !b3, "core bools")

	// YAML 1.2 keeps yes/no/on/off as strings.
	for k in ([4]string{"w_yes", "w_no", "w_on", "w_off"}) {
		s, ok := as_string(map_get(doc.root, k))
		testing.expect(t, ok && len(s) > 0, "1.1 words remain strings in YAML 1.2")
	}

	iv1, _ := as_int(map_get(doc.root, "i_dec"))
	iv2, _ := as_int(map_get(doc.root, "i_hex"))
	iv3, _ := as_int(map_get(doc.root, "i_oct"))
	testing.expect_value(t, iv1, i64(-42))
	testing.expect_value(t, iv2, i64(42))
	testing.expect_value(t, iv3, i64(42))

	fv1, _ := as_float(map_get(doc.root, "f_std"))
	fv2, _ := as_float(map_get(doc.root, "f_exp"))
	finf, _ := as_float(map_get(doc.root, "f_inf"))
	fninf, _ := as_float(map_get(doc.root, "f_ninf"))
	fnan, _ := as_float(map_get(doc.root, "f_nan"))
	testing.expect(t, fv1 > 3.13 && fv1 < 3.15, "float")
	testing.expect_value(t, fv2, 150.0)
	testing.expect(t, math.is_inf(finf, 1) && math.is_inf(fninf, -1) && math.is_nan(fnan), "special floats")

	fs, ok_fs := as_string(map_get(doc.root, "forced_str"))
	fi, ok_fi := as_int(map_get(doc.root, "forced_int"))
	testing.expect(t, ok_fs && fs == "12345" && ok_fi && fi == 99, "explicit tags")
}

@(test)
test_yaml_quoted_and_block_scalars :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `
sq: 'it''s a ''test'''
sq_multi: 'line one
  line two

  line four'
dq: "a\tb\n\u09AC\U0001F600"
dq_cont: "hello \
  world"
lit_clip: |
  first
  second
lit_strip: |-
  no_nl
lit_keep: |+
  keep_nl


fld_strip: >-
  one
  two

  three
lit_ind: |2
    two_spaces
`
	doc, err := parse(src)
	defer document_destroy(&doc)
	testing.expect_value(t, err.kind, Error_Kind.None)

	sq, _ := as_string(map_get(doc.root, "sq"))
	testing.expect_value(t, sq, "it's a 'test'")
	sqm, _ := as_string(map_get(doc.root, "sq_multi"))
	testing.expect_value(t, sqm, "line one line two\nline four")

	dq, _ := as_string(map_get(doc.root, "dq"))
	testing.expect_value(t, dq, "a\tb\nব😀")
	dqc, _ := as_string(map_get(doc.root, "dq_cont"))
	testing.expect_value(t, dqc, "hello world")

	lc, _ := as_string(map_get(doc.root, "lit_clip"))
	ls, _ := as_string(map_get(doc.root, "lit_strip"))
	lk, _ := as_string(map_get(doc.root, "lit_keep"))
	fl, _ := as_string(map_get(doc.root, "fld_strip"))
	li, _ := as_string(map_get(doc.root, "lit_ind"))
	testing.expect_value(t, lc, "first\nsecond\n")
	testing.expect_value(t, ls, "no_nl")
	testing.expect_value(t, lk, "keep_nl\n\n\n")
	testing.expect_value(t, fl, "one two\nthree")
	testing.expect_value(t, li, "  two_spaces\n")
}

@(test)
test_yaml_collections_and_compact_nesting :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `
# Top-level map with same-indent sequence and compact map-in-seq
items:
- alpha
- name: beta
  ports: [80, 443,]
  meta: {env: prod, debug: false,}
? explicit_key
: explicit_val
after: done
`
	doc, err := parse(src)
	defer document_destroy(&doc)
	testing.expect_value(t, err.kind, Error_Kind.None)

	items, ok := as_seq(map_get(doc.root, "items"))
	testing.expect(t, ok && len(items) == 2, "2 sequence items")
	s0, _ := as_string(items[0])
	testing.expect_value(t, s0, "alpha")

	name1, _ := as_string(map_get(items[1], "name"))
	testing.expect_value(t, name1, "beta")
	ports, ok_p := as_seq(map_get(items[1], "ports"))
	testing.expect(t, ok_p && len(ports) == 2, "flow seq with trailing comma")
	p1, _ := as_int(ports[1])
	testing.expect_value(t, p1, i64(443))

	meta := map_get(items[1], "meta")
	env_s, _ := as_string(map_get(meta, "env"))
	dbg_b, _ := as_bool(map_get(meta, "debug"))
	testing.expect(t, env_s == "prod" && !dbg_b, "flow map")

	ex, _ := as_string(map_get(doc.root, "explicit_key"))
	af, _ := as_string(map_get(doc.root, "after"))
	testing.expect(t, ex == "explicit_val" && af == "done", "explicit key & key after same-indent seq")
}

@(test)
test_yaml_anchors_merges_and_multidoc :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `---
base1: &b1
  host: localhost
  port: 8080
base2: &b2
  port: 9090
  tls: true
svc:
  <<: [*b1, *b2]
  port: 443
...
---
second_doc: 77
`
	s, err := parse_stream(src)
	defer stream_destroy(&s)
	testing.expect_value(t, err.kind, Error_Kind.None)
	testing.expect_value(t, len(s.docs), 2)

	svc := map_get(s.docs[0].root, "svc")
	h, _ := as_string(map_get(svc, "host"))
	port, _ := as_int(map_get(svc, "port"))
	tls, _ := as_bool(map_get(svc, "tls"))
	testing.expect(t, h == "localhost" && port == 443 && tls, "merge order & explicit override")

	d2, _ := as_int(map_get(s.docs[1].root, "second_doc"))
	testing.expect_value(t, d2, i64(77))
}

@(test)
test_yaml_errors_and_roundtrip_emit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Tab in leading indent
	d1, e1 := parse("a:\n\tb: 1")
	document_destroy(&d1)
	testing.expect_value(t, e1.kind, Error_Kind.Unexpected_Tab)
	testing.expect_value(t, e1.mark.line, 2)

	// Unclosed quote
	d2, e2 := parse("a: \"hello")
	document_destroy(&d2)
	testing.expect_value(t, e2.kind, Error_Kind.Unclosed_Quote)

	// Unknown alias
	d3, e3 := parse("a: *missing")
	document_destroy(&d3)
	testing.expect_value(t, e3.kind, Error_Kind.Unknown_Alias)

	// Emit + re-parse round-trip
	src := `
name: "Fast: App"
enabled: true
items:
  - one
  - two
nested:
  port: 8443
`
	orig, e4 := parse(src)
	defer document_destroy(&orig)
	testing.expect_value(t, e4.kind, Error_Kind.None)

	emitted, eerr := emit(orig)
	defer delete(emitted)
	testing.expect_value(t, eerr.kind, Error_Kind.None)

	reparsed, e5 := parse(emitted)
	defer document_destroy(&reparsed)
	testing.expect_value(t, e5.kind, Error_Kind.None)

	rn, _ := as_string(map_get(reparsed.root, "name"))
	re, _ := as_bool(map_get(reparsed.root, "enabled"))
	rp, _ := as_int(map_get(map_get(reparsed.root, "nested"), "port"))
	ri, _ := as_seq(map_get(reparsed.root, "items"))
	testing.expect(t, rn == "Fast: App" && re && rp == 8443 && len(ri) == 2, "round-trip equality")
}
