// Focused tests for format-preserving edit_scalar validation, comments, CRLF,
// multi-line spans, dotted keys, array-of-table entries, and error handling.
package toml

import "core:strings"
import "core:testing"

@(test)
test_edit_dotted_key :: proc(t: ^testing.T) {
	src := "# header\na.b = 1\n[server]\ntls.enabled = false\n"
	out1, st1 := edit_scalar(src, "a.b", "42")
	testing.expect(t, st1 == .Ok)
	defer delete(out1)
	testing.expect(t, out1 == "# header\na.b = 42\n[server]\ntls.enabled = false\n")

	out2, st2 := edit_scalar(out1, "server.tls.enabled", "true")
	testing.expect(t, st2 == .Ok)
	defer delete(out2)
	testing.expect(t, out2 == "# header\na.b = 42\n[server]\ntls.enabled = true\n")
}

@(test)
test_edit_aot_entry :: proc(t: ^testing.T) {
	src := "title = \"list\"\n[[items]]\nname = \"alpha\"\ncount = 1\n"
	out, st := edit_scalar(src, "items.name", "\"beta\"")
	testing.expect(t, st == .Ok)
	defer delete(out)
	testing.expect(t, out == "title = \"list\"\n[[items]]\nname = \"beta\"\ncount = 1\n")

	doc, pst := parse(out)
	defer document_destroy(&doc)
	testing.expect(t, pst == .Ok)
	items := table_get(document_root(&doc), "items")
	first := array_at(items, 0)
	name, nok := as_string(table_get(first, "name"))
	testing.expect(t, nok && name == "beta")
}

@(test)
test_edit_trailing_comment :: proc(t: ^testing.T) {
	src := "[net]\nport = 8080   # http listen port\nhost = \"127.0.0.1\"\n"
	out, st := edit_scalar(src, "net.port", "9090")
	testing.expect(t, st == .Ok)
	defer delete(out)
	testing.expect(t, out == "[net]\nport = 9090   # http listen port\nhost = \"127.0.0.1\"\n")
}

@(test)
test_edit_preserves_crlf :: proc(t: ^testing.T) {
	src := "[app]\r\nname = \"old\" # inline comment\r\nworkers = 4\r\n"
	out1, st1 := edit_scalar(src, "app.name", "\"new\"")
	testing.expect(t, st1 == .Ok)
	defer delete(out1)
	testing.expect(t, out1 == "[app]\r\nname = \"new\" # inline comment\r\nworkers = 4\r\n")

	out2, st2 := edit_scalar(out1, "app.workers", "8")
	testing.expect(t, st2 == .Ok)
	defer delete(out2)
	testing.expect(t, out2 == "[app]\r\nname = \"new\" # inline comment\r\nworkers = 8\r\n")
}

@(test)
test_edit_multiline_array :: proc(t: ^testing.T) {
	src := "hosts = [\n  # allow ] inside comment\n  \"a.example\",\n  \"b.example\",\n]\nafter = true\n"
	out, st := edit_scalar(src, "hosts", "[\"c.example\", \"d.example\"]")
	testing.expect(t, st == .Ok)
	defer delete(out)
	testing.expect(t, strings.contains(out, "after = true\n"))

	doc, pst := parse(out)
	defer document_destroy(&doc)
	testing.expect(t, pst == .Ok)
	arr := table_get(document_root(&doc), "hosts")
	testing.expect(t, array_len(arr) == 2)
	s0, ok0 := as_string(array_at(arr, 0))
	s1, ok1 := as_string(array_at(arr, 1))
	testing.expect(t, ok0 && s0 == "c.example")
	testing.expect(t, ok1 && s1 == "d.example")
}

@(test)
test_edit_missing_key_err_state :: proc(t: ^testing.T) {
	src := "[server]\nhost = \"localhost\"\n"
	out, st := edit_scalar(src, "server.port", "8080")
	testing.expect(t, st == .Err_State)
	testing.expect(t, len(out) == 0)
}

@(test)
test_edit_bad_replacement_err_arg :: proc(t: ^testing.T) {
	src := "k = 1\n"
	out1, st1 := edit_scalar(src, "k", "")
	testing.expect(t, st1 == .Err_Arg && len(out1) == 0)

	out2, st2 := edit_scalar(src, "k", "\"unterminated")
	testing.expect(t, st2 == .Err_Arg && len(out2) == 0)

	out3, st3 := edit_scalar(src, "k", "2\ninjected = 3")
	testing.expect(t, st3 == .Err_Arg && len(out3) == 0)
}

@(test)
test_edit_rejects_invalid_and_duplicate_source :: proc(t: ^testing.T) {
	bad_syntax := "k = [1, 2\n"
	out1, st1 := edit_scalar(bad_syntax, "k", "1")
	testing.expect(t, st1 == .Err_Syntax && len(out1) == 0)

	dup_key := "k = 1\nk = 2\n"
	out2, st2 := edit_scalar(dup_key, "k", "3")
	testing.expect(t, st2 == .Err_Semantic && len(out2) == 0)

	dup_sec := "[a]\nx = 1\n[a]\ny = 2\n"
	out3, st3 := edit_scalar(dup_sec, "a.x", "5")
	testing.expect(t, st3 == .Err_Semantic && len(out3) == 0)
}
