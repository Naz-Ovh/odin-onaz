// Unit tests and official yaml-test-suite verification for the cyaml-ported
// pure-Odin YAML 1.2 package (parser, events, JSON, builder, and emitter).
package yaml

import "core:fmt"
import "core:math"
import "core:os"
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

@(private)
strip_cr :: proc(raw: string, alloc := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, len(raw), alloc)
	for i in 0 ..< len(raw) {
		if raw[i] != '\r' {
			strings.write_byte(&b, raw[i])
		}
	}
	return strings.to_string(b)
}

@(private)
read_suite_text :: proc(path: string, alloc := context.allocator) -> (string, bool) {
	if !os.exists(path) {
		return "", false
	}
	raw, err := os.read_entire_file(path, alloc)
	if err != nil {
		return "", false
	}
	defer delete(raw, alloc)
	return strip_cr(string(raw), alloc), true
}

@(private)
has_suite_tag :: proc(tags, needle: string) -> bool {
	if len(tags) == 0 {
		return false
	}
	for tok in strings.fields(tags, context.temp_allocator) {
		if tok == needle {
			return true
		}
	}
	return false
}

@(private)
split_multi_json_end :: proc(s: string) -> (end_idx: int, ok: bool) {
	i := 0
	for i < len(s) && is_blank(s[i]) {
		i += 1
	}
	if i >= len(s) {
		return 0, false
	}
	c := s[i]
	if c == '{' || c == '[' {
		open_ch := c
		close_ch := u8('}') if c == '{' else u8(']')
		depth := 1
		i += 1
		for i < len(s) && depth > 0 {
			if s[i] == '"' {
				i += 1
				for i < len(s) && s[i] != '"' {
					if s[i] == '\\' && i + 1 < len(s) {
						i += 2
					} else {
						i += 1
					}
				}
				if i < len(s) {
					i += 1
				}
			} else if s[i] == open_ch {
				depth += 1
				i += 1
			} else if s[i] == close_ch {
				depth -= 1
				i += 1
			} else {
				i += 1
			}
		}
		if depth == 0 {
			return i, true
		}
		return 0, false
	}
	if c == '"' {
		i += 1
		for i < len(s) && s[i] != '"' {
			if s[i] == '\\' && i + 1 < len(s) {
				i += 2
			} else {
				i += 1
			}
		}
		if i < len(s) {
			return i + 1, true
		}
		return 0, false
	}
	for i < len(s) && !is_blank(s[i]) {
		i += 1
	}
	return i, true
}

@(private)
suite_nodes_equal :: proc(d1: ^Document, n1: ^Node, d2: ^Document, n2: ^Node, depth := 0) -> bool {
	if depth > 64 {
		return false
	}
	a := n1
	b := n2
	for a != nil && a.kind == .Alias && a.alias_target != nil {
		a = a.alias_target
	}
	for b != nil && b.kind == .Alias && b.alias_target != nil {
		b = b.alias_target
	}
	if a == nil && b == nil {
		return true
	}
	if a == nil || b == nil {
		return false
	}
	if (a.kind == .Null || a.kind == .None) && (b.kind == .Null || b.kind == .None) {
		return true
	}
	if a.kind == .Seq && b.kind == .Seq {
		if len(a.seq) != len(b.seq) {
			return false
		}
		for i in 0 ..< len(a.seq) {
			if !suite_nodes_equal(d1, a.seq[i], d2, b.seq[i], depth + 1) {
				return false
			}
		}
		return true
	}
	if a.kind == .Map && b.kind == .Map {
		if len(a.map_pairs) != len(b.map_pairs) {
			return false
		}
		for pa in a.map_pairs {
			matched := false
			for pb in b.map_pairs {
				if suite_nodes_equal(d1, pa.key, d2, pb.key, depth + 1) &&
					suite_nodes_equal(d1, pa.val, d2, pb.val, depth + 1) {
					matched = true
					break
				}
			}
			if !matched {
				return false
			}
		}
		return true
	}
	if (a.kind == .Scalar || a.kind == .Null) && (b.kind == .Scalar || b.kind == .Null) {
		s1, _ := scalar_string(d1, a, context.temp_allocator)
		s2, _ := scalar_string(d2, b, context.temp_allocator)
		null1 := span_slice(d1, a.tag) != "!!str" && a.style == .Plain &&
			(a.kind == .Null || a.kind == .None || len(s1) == 0 || s1 == "~" || ascii_ieq(s1, "null"))
		null2 := span_slice(d2, b.tag) != "!!str" && b.style == .Plain &&
			(b.kind == .Null || b.kind == .None || len(s2) == 0 || s2 == "~" || ascii_ieq(s2, "null"))
		if null1 && null2 {
			return true
		}
		if null1 || null2 {
			return false
		}
		if s1 == s2 {
			return true
		}
		if i1, ok1 := parse_i64_str(s1); ok1 {
			if i2, ok2 := parse_i64_str(s2); ok2 && i1 == i2 {
				return true
			}
		}
		if f1, ok1 := parse_f64_str(s1); ok1 {
			if f2, ok2 := parse_f64_str(s2); ok2 && math.abs(f1 - f2) <= 1e-9 * max(1.0, math.abs(f1)) {
				return true
			}
		}
		return false
	}
	return false
}

@(private)
check_suite_json :: proc(st: ^Stream, exp_json: string) -> bool {
	if _, gok := stream_to_json(st, 2, context.temp_allocator); !gok {
		return false
	}
	exp_docs := make([dynamic]Document, 0, 4, context.temp_allocator)
	defer for &ed in exp_docs {
		document_destroy(&ed)
	}
	rest := exp_json
	for {
		j := 0
		for j < len(rest) && is_blank(rest[j]) {
			j += 1
		}
		rest = rest[j:]
		if len(rest) == 0 {
			break
		}
		end_idx, ok := split_multi_json_end(rest)
		if !ok {
			return false
		}
		piece := rest[:end_idx]
		rest = rest[end_idx:]
		pdoc, perr := parse(piece, OPTS_DEFAULT, context.temp_allocator)
		if perr.code != .None {
			document_destroy(&pdoc)
			return false
		}
		append(&exp_docs, pdoc)
	}
	if len(exp_docs) != len(st.docs) {
		return false
	}
	for i in 0 ..< len(st.docs) {
		if !suite_nodes_equal(&st.docs[i], st.docs[i].root, &exp_docs[i], exp_docs[i].root) {
			return false
		}
	}
	return true
}

@(private)
check_suite_case :: proc(
	t: ^testing.T,
	test_dir, id, src_dir: string,
	case_num: int,
) -> (ran: bool, tree_ok, emit_ok, json_ok, has_e, has_j: bool) {
	if len(src_dir) > 0 {
		src_path := fmt.tprintf("%s/%s.yaml", src_dir, id)
		if src_txt, sok := read_suite_text(src_path, context.temp_allocator); sok {
			st, serr := parse_stream(src_txt)
			defer stream_destroy(&st)
			if serr.code == .None && len(st.docs) > 0 && st.docs[0].root != nil {
				node := st.docs[0].root
				if node.kind == .Seq && case_num > 0 && case_num - 1 < len(node.seq) {
					node = node.seq[case_num - 1]
				}
				if node != nil && node.kind == .Map {
					if tn := map_get(&st.docs[0], node, "tags"); tn != nil && tn.kind == .Scalar {
						if tags, tok := scalar_string(&st.docs[0], tn, context.temp_allocator); tok {
							if has_suite_tag(tags, "1.3-mod") {
								return false, true, true, true, false, false
							}
						}
					}
				}
			}
		}
	}

	yaml_txt, yok := read_suite_text(fmt.tprintf("%s/in.yaml", test_dir), context.temp_allocator)
	if !yok {
		return false, true, true, true, false, false
	}
	expect_fail := os.exists(fmt.tprintf("%s/error", test_dir))
	exp_tree, has_tree := read_suite_text(fmt.tprintf("%s/test.event", test_dir), context.temp_allocator)
	exp_emit, has_emit := read_suite_text(fmt.tprintf("%s/emit.yaml", test_dir), context.temp_allocator)
	exp_json, has_json := read_suite_text(fmt.tprintf("%s/in.json", test_dir), context.temp_allocator)

	st, err := parse_stream(yaml_txt)
	defer stream_destroy(&st)
	if err.code != .None {
		return true, expect_fail, true, true, false, false
	}
	if expect_fail {
		return true, false, true, true, false, false
	}
	tok := true
	if has_tree {
		got, gok := stream_events(&st, false, context.temp_allocator)
		tok = gok && got == exp_tree
	}
	eok := true
	if has_emit && tok {
		got_e, geok := stream_emit(&st, context.temp_allocator)
		eok = geok && got_e == exp_emit
	}
	jok := true
	if has_json && tok {
		jok = check_suite_json(&st, exp_json)
		if jok {
			jout, jout_ok := stream_to_json(&st, 2, context.temp_allocator)
			if !jout_ok {
				jok = false
			} else {
				jst, jerr := parse_stream(jout, OPTS_DEFAULT, context.temp_allocator)
				defer stream_destroy(&jst)
				if jerr.code != .None {
					jok = false
				} else if len(st.docs) == 1 {
					jok = check_suite_json(&jst, exp_json)
				} else {
					jok = len(jst.docs) == 1 && jst.docs[0].root != nil &&
						jst.docs[0].root.kind == .Seq && len(jst.docs[0].root.seq) == len(st.docs)
				}
			}
		}
	}
	return true, tok, eok, jok, has_emit, has_json
}

@(test)
test_official_yaml_test_suite :: proc(t: ^testing.T) {
	suite_dir := "/tmp/yaml-test-suite-data"
	src_dir := "/tmp/cyaml-ref/refs/yaml-test-suite/src"
	if !os.exists(suite_dir) {
		return
	}
	defer free_all(context.temp_allocator)

	entries, err := os.read_directory_by_path(suite_dir, -1, context.temp_allocator)
	testing.expect(t, err == nil, "read yaml-test-suite dir")

	total, tree_pass, tree_fail: int
	emit_total, emit_pass, emit_fail: int
	json_total, json_pass, json_fail: int
	for ent in entries {
		if len(ent.name) == 0 || ent.name[0] == '.' || ent.type != .Directory {
			continue
		}
		zero_dir := fmt.tprintf("%s/00", ent.fullpath)
		if os.exists(zero_dir) {
			sub_ents, serr := os.read_directory_by_path(ent.fullpath, -1, context.temp_allocator)
			if serr != nil {
				continue
			}
			for sub in sub_ents {
				if len(sub.name) == 0 || sub.name[0] < '0' || sub.name[0] > '9' {
					continue
				}
				case_num := int(sub.name[0] - '0') * 10 + int(sub.name[1] - '0') + 1 if len(sub.name) == 2 else 1
				ran, tok, eok, jok, he, hj := check_suite_case(t, sub.fullpath, ent.name, src_dir, case_num)
				if ran {
					total += 1
					if tok { tree_pass += 1 } else { tree_fail += 1 }
					if he { emit_total += 1; if eok { emit_pass += 1 } else { emit_fail += 1 } }
					if hj { json_total += 1; if jok { json_pass += 1 } else { json_fail += 1 } }
				}
			}
		} else {
			ran, tok, eok, jok, he, hj := check_suite_case(t, ent.fullpath, ent.name, src_dir, 1)
			if ran {
				total += 1
				if tok { tree_pass += 1 } else { tree_fail += 1 }
				if he { emit_total += 1; if eok { emit_pass += 1 } else { emit_fail += 1 } }
				if hj { json_total += 1; if jok { json_pass += 1 } else { json_fail += 1 } }
			}
		}
	}
	testing.expectf(t, total > 300, "expected >300 suite tests, ran %d", total)
	testing.expectf(t, tree_fail == 0 && emit_fail == 0 && json_fail == 0,
		"yaml-test-suite: total=%d tree=%d/%d emit=%d/%d json=%d/%d",
		total, tree_pass, total, emit_pass, emit_total, json_pass, json_total)
}
