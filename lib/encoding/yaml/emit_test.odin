// Emitter API, style, quoting, tag, flow/block, and round-trip tests.
package yaml

import "core:strings"
import "core:testing"

@(private)
emit_test_roundtrip_events :: proc(t: ^testing.T, src: string) {
	tree, err := parse(src, OPTS_DEFAULT, context.allocator)
	defer tree_destroy(&tree)
	testing.expectf(t, err.code == .None, "parse failed: %v", err.code)
	if err.code != .None {
		return
	}
	ev1, ok1 := events(&tree, context.allocator)
	defer delete(ev1)
	testing.expect(t, ok1)
	out, ok := emit(&tree, Emit_Opts{indent = 2, style = .Preserve}, context.allocator)
	defer delete(out)
	testing.expect(t, ok)
	tree2, err2 := parse(out, OPTS_DEFAULT, context.allocator)
	defer tree_destroy(&tree2)
	testing.expectf(t, err2.code == .None, "emitted parse failed: %v for\n%s", err2.code, out)
	if err2.code != .None {
		return
	}
	ev2, ok2 := events(&tree2, context.allocator)
	defer delete(ev2)
	testing.expect(t, ok2)
	testing.expectf(t, ev1 == ev2, "events changed:\nsrc:\n%s\nout:\n%s\n--- before\n%s\n--- after\n%s", src, out, ev1, ev2)
}

@(private)
emit_test_scalar_emit :: proc(s: string, style: Scalar_Style) -> (string, bool) {
	tree: Tree
	tree.allocator = context.allocator
	tree.nodes = make([dynamic]Node, 0, 4, context.allocator)
	append(&tree.nodes, Node{})
	n := Node{kind = .Scalar, val = s, doc_index = 0}
	node_set_val_style(&n, style)
	append(&tree.nodes, n)
	tree.docs = make([dynamic]Doc_Info, 0, 1, context.allocator)
	append(&tree.docs, Doc_Info{root = Node_Id(1)})
	out, ok := emit(&tree, EMIT_DEFAULT, context.allocator)
	tree_destroy(&tree)
	return out, ok
}

@(test)
test_emit_roundtrip_styles_and_structure :: proc(t: ^testing.T) {
	src := "---\n" +
		"plain: text\n" +
		"single: 'it''s ok'\n" +
		"double: \"a\\tb\\n\"\n" +
		"literal: |-\n  x\n  y\n" +
		"folded: >\n  a\n  b\n" +
		"flow_map: {a: 1, b: [2, 3]}\n" +
		"block_seq:\n  - one\n  - two\n" +
		"tagged: !foo bar\n" +
		"anchored: &a value\n" +
		"alias: *a\n" +
		"? complex\n" +
		": key\n" +
		"empty_seq: []\n" +
		"empty_map: {}\n" +
		"---\n" +
		"- second\n" +
		"...\n"
	emit_test_roundtrip_events(t, src)
}

@(test)
test_emit_quotes_plain_strings :: proc(t: ^testing.T) {
	need_quote := [?]string{
		"-",
		"?",
		":",
		"#x",
		"---",
		"...",
		" leading",
		"trailing ",
		"@at",
		"*alias",
		"&anchor",
		"!tag",
		"a: b",
		"has # comment",
		"\x01",
	}
	for s in need_quote {
		out, ok := emit_test_scalar_emit(s, .Plain)
		testing.expectf(t, ok, "emit %q failed", s)
		defer delete(out)
		trimmed := strings.trim_right_space(out)
		testing.expectf(t, trimmed != s, "expected quoting for %q, got %q", s, out)
		parsed, perr := parse(out, OPTS_DEFAULT, context.allocator)
		defer tree_destroy(&parsed)
		testing.expectf(t, perr.code == .None, "reparse %q failed: %v", out, perr.code)
		if perr.code == .None {
			root := doc_root(&parsed, 0)
			testing.expectf(t, val_text(&parsed, root) == s, "value changed for %q: got %q", s, val_text(&parsed, root))
		}
	}
}

@(test)
test_emit_indent_tag_and_markers :: proc(t: ^testing.T) {
	src := "%TAG !e! tag:example.com,2000:app/\n" +
		"--- !e!foo\n" +
		"outer:\n" +
		"  inner: 1\n"
	tree, err := parse(src, OPTS_DEFAULT, context.allocator)
	defer tree_destroy(&tree)
	testing.expect_value(t, err.code, .None)
	opts := Emit_Opts{indent = 4}
	out, ok := emit(&tree, opts, context.allocator)
	defer delete(out)
	testing.expect(t, ok)
	expected := "---\n!<tag:example.com,2000:app/foo>\nouter:\n    inner: 1\n"
	testing.expect_value(t, out, expected)
	emit_test_roundtrip_events(t, src)
}
