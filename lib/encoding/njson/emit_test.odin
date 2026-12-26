// Tests for the DOM JSON emitter, escape writer, and indent helper.
package njson

import "core:strings"
import "core:testing"

@(private)
et_doc_init :: proc(doc: ^Document, src := "") {
	doc.nodes = make([dynamic]Node, 0, 16)
	doc.unescaped = make([dynamic]u8, 0, 0)
	doc.src = src
	doc.root = Node_Id(1)
	append(&doc.nodes, Node{})
}

@(private)
et_doc_destroy :: proc(doc: ^Document) {
	delete(doc.nodes)
	delete(doc.unescaped)
}

@(private)
et_add_node :: proc(doc: ^Document, kind: Kind, flags := u8(0), length := u32(0), payload := u64(0)) -> Node_Id {
	append(&doc.nodes, Node{tag = node_make_tag(kind, flags, length), payload = payload})
	return Node_Id(len(doc.nodes) - 1)
}

@(private)
et_add_clean :: proc(doc: ^Document, s: string) -> Node_Id {
	off := strings.index(doc.src, s)
	return et_add_node(doc, .String, 0, u32(len(s)), u64(off))
}

@(private)
et_add_escaped :: proc(doc: ^Document, s: string) -> Node_Id {
	off := len(doc.unescaped)
	append(&doc.unescaped, ..transmute([]u8)s)
	return et_add_node(doc, .String, NODE_FLAG_ESCAPED, u32(len(s)), u64(off))
}

@(private)
et_close :: proc(doc: ^Document, id: Node_Id) {
	doc.nodes[int(id)].payload = u64(len(doc.nodes))
}

@(private)
et_i64_bits :: proc(v: i64) -> u64 {
	return u64(v)
}

@(private)
et_f64_bits :: proc(v: f64) -> u64 {
	return transmute(u64)v
}

@(private)
et_check_buffer :: proc(t: ^testing.T, doc: ^Document, opts: Emit_Opts, want: string) {
	buf: [dynamic]u8
	defer delete(buf)
	err := emit_to_buffer(doc, &buf, opts)
	testing.expect_value(t, err, Marshal_Error.None)
	testing.expect_value(t, string(buf[:]), want)
}

@(private)
et_push_str :: proc(out: ^[dynamic]u8, s: string) {
	append(out, ..transmute([]u8)s)
}

@(private)
et_push_control_escape :: proc(out: ^[dynamic]u8, c: u8) {
	hex := "0123456789abcdef"
	append(out, u8('\\'))
	append(out, u8('u'))
	append(out, u8('0'))
	append(out, u8('0'))
	append(out, hex[(c >> 4) & 0xF])
	append(out, hex[c & 0xF])
}

// et_ref_escape is an independent scalar reference for append_json_string.
@(private)
et_ref_escape :: proc(s: []u8, escape_html: bool) -> [dynamic]u8 {
	out: [dynamic]u8
	et_push_str(&out, "\"")
	for c in s {
		switch c {
		case '"':
			et_push_str(&out, "\\\"")
		case '\\':
			et_push_str(&out, "\\\\")
		case 0x08:
			et_push_str(&out, "\\b")
		case 0x09:
			et_push_str(&out, "\\t")
		case 0x0A:
			et_push_str(&out, "\\n")
		case 0x0C:
			et_push_str(&out, "\\f")
		case 0x0D:
			et_push_str(&out, "\\r")
		case:
			if c < 0x20 {
				et_push_control_escape(&out, c)
			} else if escape_html && c == '<' {
				et_push_str(&out, "\\u003c")
			} else if escape_html && c == '>' {
				et_push_str(&out, "\\u003e")
			} else if escape_html && c == '&' {
				et_push_str(&out, "\\u0026")
			} else {
				append(&out, c)
			}
		}
	}
	et_push_str(&out, "\"")
	return out
}

@(test)
test_emit_scalar_kinds :: proc(t: ^testing.T) {
	cases := []struct {
		kind:    Kind,
		flags:   u8,
		length:  u32,
		payload: u64,
		want:    string,
	}{
		{.Null, 0, 0, 0, "null"},
		{.Bool, 0, 0, 1, "true"},
		{.Bool, 0, 0, 0, "false"},
		{.Int, 0, 0, et_i64_bits(0), "0"},
		{.Int, 0, 0, et_i64_bits(-1), "-1"},
		{.Int, 0, 0, et_i64_bits(max(i64)), "9223372036854775807"},
		{.Int, 0, 0, et_i64_bits(min(i64)), "-9223372036854775808"},
		{.Uint, 0, 0, u64(max(u64)), "18446744073709551615"},
		{.Float, 0, 0, et_f64_bits(1.5), "1.5"},
		{.Float, 0, 0, et_f64_bits(0.0), "0.0"},
		{.Float, 0, 0, et_f64_bits(-2.25), "-2.25"},
	}
	for c in cases {
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_node(&doc, c.kind, c.flags, c.length, c.payload)
		et_check_buffer(t, &doc, EMIT_DEFAULT, c.want)
	}

	// Clean source string emits without scanning.
	{
		doc: Document
		et_doc_init(&doc, "hello")
		defer et_doc_destroy(&doc)
		et_add_clean(&doc, "hello")
		et_check_buffer(t, &doc, EMIT_DEFAULT, "\"hello\"")
	}
}

@(test)
test_emit_containers_compact_pretty :: proc(t: ^testing.T) {
	doc: Document
	et_doc_init(&doc, "nameodinnumsoknilemptyempty_obj")
	defer et_doc_destroy(&doc)

	root := et_add_node(&doc, .Object, 0, 6, 0)
	et_add_clean(&doc, "name")
	et_add_clean(&doc, "odin")
	et_add_clean(&doc, "nums")
	nums := et_add_node(&doc, .Array, 0, 3, 0)
	et_add_node(&doc, .Int, 0, 0, et_i64_bits(1))
	et_add_node(&doc, .Uint, 0, 0, 2)
	et_add_node(&doc, .Float, 0, 0, et_f64_bits(1.5))
	et_close(&doc, nums)
	et_add_clean(&doc, "ok")
	et_add_node(&doc, .Bool, 0, 0, 1)
	et_add_clean(&doc, "nil")
	et_add_node(&doc, .Null)
	et_add_clean(&doc, "empty")
	et_add_node(&doc, .Array, 0, 0, 0)
	et_add_clean(&doc, "empty_obj")
	et_add_node(&doc, .Object, 0, 0, 0)
	et_close(&doc, root)

	et_check_buffer(
		t, &doc, EMIT_DEFAULT,
		"{\"name\":\"odin\",\"nums\":[1,2,1.5],\"ok\":true,\"nil\":null,\"empty\":[],\"empty_obj\":{}}",
	)
	et_check_buffer(
		t, &doc, Emit_Opts{indent = 2},
		"{\n" +
		"  \"name\": \"odin\",\n" +
		"  \"nums\": [\n" +
		"    1,\n" +
		"    2,\n" +
		"    1.5\n" +
		"  ],\n" +
		"  \"ok\": true,\n" +
		"  \"nil\": null,\n" +
		"  \"empty\": [],\n" +
		"  \"empty_obj\": {}\n" +
		"}",
	)

	// Nested empty container and custom indent.
	doc2: Document
	et_doc_init(&doc2, "")
	defer et_doc_destroy(&doc2)
	r2 := et_add_node(&doc2, .Array, 0, 2, 0)
	et_add_node(&doc2, .Int, 0, 0, et_i64_bits(7))
	et_add_node(&doc2, .Array, 0, 0, 0)
	et_close(&doc2, r2)
	et_check_buffer(t, &doc2, EMIT_DEFAULT, "[7,[]]")
	et_check_buffer(t, &doc2, Emit_Opts{indent = 4}, "[\n    7,\n    []\n]")
}

@(test)
test_emit_string_escapes :: proc(t: ^testing.T) {
	// All control bytes 0x00..0x1F use the documented short or \u00XX form.
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		for c in 0 ..< 32 {
			append(&doc.unescaped, u8(c))
		}
		et_add_node(&doc, .String, NODE_FLAG_ESCAPED, 32, 0)
		want := "\"\\u0000\\u0001\\u0002\\u0003\\u0004\\u0005\\u0006\\u0007\\b\\t\\n\\u000b\\f\\r\\u000e\\u000f\\u0010\\u0011\\u0012\\u0013\\u0014\\u0015\\u0016\\u0017\\u0018\\u0019\\u001a\\u001b\\u001c\\u001d\\u001e\\u001f\""
		et_check_buffer(t, &doc, EMIT_DEFAULT, want)
	}

	// Quote, backslash, and HTML-sensitive characters.
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_escaped(&doc, "\"")
		et_check_buffer(t, &doc, EMIT_DEFAULT, "\"\\\"\"")
	}
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_escaped(&doc, "\\")
		et_check_buffer(t, &doc, EMIT_DEFAULT, "\"\\\\\"")
	}
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_escaped(&doc, "<>&")
		et_check_buffer(t, &doc, EMIT_DEFAULT, "\"<>&\"")
		et_check_buffer(
			t, &doc, Emit_Opts{escape_html = true},
			"\"\\u003c\\u003e\\u0026\"",
		)
	}

	// Clean source strings still escape HTML characters when requested.
	{
		doc: Document
		et_doc_init(&doc, "a<b>c&d")
		defer et_doc_destroy(&doc)
		et_add_clean(&doc, "a<b>c&d")
		et_check_buffer(t, &doc, EMIT_DEFAULT, "\"a<b>c&d\"")
		et_check_buffer(
			t, &doc, Emit_Opts{escape_html = true},
			"\"a\\u003cb\\u003ec\\u0026d\"",
		)
	}

	// UTF-8 bytes pass through unchanged, including across SIMD chunks.
	{
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		content := "0123456789abcdeé😀"
		et_add_escaped(&doc, content)
		et_check_buffer(t, &doc, EMIT_DEFAULT, "\"0123456789abcdeé😀\"")
	}
}

@(test)
test_emit_float_nonfinite :: proc(t: ^testing.T) {
	bad_bits := []u64{
		u64(0x7ff0_0000_0000_0000),
		u64(0xfff0_0000_0000_0000),
		u64(0x7ff8_0000_0000_0000),
	}
	for bits in bad_bits {
		doc: Document
		et_doc_init(&doc, "")
		defer et_doc_destroy(&doc)
		et_add_node(&doc, .Float, 0, 0, bits)
		buf: [dynamic]u8
		defer delete(buf)
		et_push_str(&buf, "x")
		err := emit_to_buffer(&doc, &buf, EMIT_DEFAULT)
		testing.expect_value(t, err, Marshal_Error.Invalid_Float)
		testing.expect_value(t, string(buf[:]), "x")
		s, e2 := emit(&doc)
		testing.expect_value(t, e2, Marshal_Error.Invalid_Float)
		testing.expect_value(t, s, "")
	}
}

@(test)
test_emit_owned_apis :: proc(t: ^testing.T) {
	doc: Document
	et_doc_init(&doc, "")
	defer et_doc_destroy(&doc)
	et_add_node(&doc, .Int, 0, 0, et_i64_bits(42))

	s, err := emit(&doc)
	testing.expect_value(t, err, Marshal_Error.None)
	testing.expect_value(t, s, "42")
	delete(s)

	b, berr := emit_bytes(&doc)
	testing.expect_value(t, berr, Marshal_Error.None)
	testing.expect_value(t, string(b[:]), "42")
	delete(b)
}

@(test)
test_emit_deep_nesting_iterative :: proc(t: ^testing.T) {
	doc: Document
	et_doc_init(&doc, "")
	defer et_doc_destroy(&doc)
	depth := 200
	ids := make([]Node_Id, depth)
	defer delete(ids)
	for d in 0 ..< depth {
		ids[d] = et_add_node(&doc, .Array, 0, 1, 0)
	}
	et_add_node(&doc, .Int, 0, 0, et_i64_bits(0))
	end := u64(len(doc.nodes))
	for id in ids {
		doc.nodes[int(id)].payload = end
	}

	want: [dynamic]u8
	defer delete(want)
	for _ in 0 ..< depth {
		append(&want, u8('['))
	}
	append(&want, u8('0'))
	for _ in 0 ..< depth {
		append(&want, u8(']'))
	}
	et_check_buffer(t, &doc, EMIT_DEFAULT, string(want[:]))
}

@(private, require_results)
et_append_json_string :: proc(dst: ^[dynamic]u8, s: string, escape_html: bool) -> bool {
	w: Buf_Writer
	writer_init(&w, dst)
	if !writer_append_json_string(&w, transmute([]u8)s, escape_html) { return false }
	return writer_flush(&w)
}
@(private, require_results)
et_append_indent :: proc(dst: ^[dynamic]u8, depth, indent: int) -> bool {
	w: Buf_Writer
	writer_init(&w, dst)
	if !writer_indent(&w, depth, indent) { return false }
	return writer_flush(&w)
}
@(test)
test_append_json_string_lengths :: proc(t: ^testing.T) {
	buf: [96]u8
	for n in 0 ..= 80 {
		for i in 0 ..< n {
			buf[i] = u8('a' + (i % 26))
		}
		if n > 0 {
			buf[0] = '"'
		}
		if n > 1 {
			buf[1] = '\\'
		}
		if n > 15 {
			buf[15] = 0x01
		}
		if n > 16 {
			buf[16] = 0xC3
		}
		if n > 17 {
			buf[17] = 0xA9
		}
		if n > 2 && n / 2 < n {
			buf[n / 2] = '\n'
		}
		if n > 3 {
			buf[n - 1] = '<'
		}
		s := buf[:n]
		for html in ([2]bool{false, true}) {
			dst: [dynamic]u8
			defer delete(dst)
			ok := et_append_json_string(&dst, string(s), html)
			testing.expect(t, ok)
			want := et_ref_escape(s, html)
			defer delete(want)
			testing.expect_value(t, string(dst[:]), string(want[:]))
		}
	}

	// Existing destination content is preserved.
	dst: [dynamic]u8
	defer delete(dst)
	et_push_str(&dst, "pre")
	testing.expect(t, et_append_json_string(&dst, "x\"y", false))
	testing.expect_value(t, string(dst[:]), "pre\"x\\\"y\"")
}

@(test)
test_append_indent :: proc(t: ^testing.T) {
	dst: [dynamic]u8
	defer delete(dst)
	et_push_str(&dst, "x")
	testing.expect(t, et_append_indent(&dst, 2, 3))
	testing.expect_value(t, string(dst[:]), "x\n      ")
	testing.expect(t, et_append_indent(&dst, 0, 4))
	testing.expect(t, et_append_indent(&dst, 2, 0))
	testing.expect_value(t, string(dst[:]), "x\n      \n\n")
}
