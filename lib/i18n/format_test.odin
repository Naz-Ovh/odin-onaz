// {name} placeholder formatting: substitution, escapes,
// missing names, malformed braces and buffer limits.
package onaz_i18n

import "core:testing"

check_format :: proc(t: ^testing.T, template: string, params: []Placeholder, want: string) {
	buf: [128]u8
	text, ok := format_into(buf[:], template, params)
	testing.expectf(t, ok, "format %q should fit", template)
	testing.expectf(t, text == want, "format %q: got %q want %q", template, text, want)
}

@(test)
test_format_substitution :: proc(t: ^testing.T) {
	check_format(t, "{size}/s", {{"size", "1.2 MB"}}, "1.2 MB/s")
	check_format(t, "{b}{a}{b}", {{"a", "1"}, {"b", "2"}}, "212")
	check_format(t, "{h} hours {m} min", {{"m", "5"}, {"h", "2"}}, "2 hours 5 min")
	check_format(t, "plain text", nil, "plain text")
	check_format(t, "", nil, "")
	// First parameter of a duplicated name wins.
	check_format(t, "{a}", {{"a", "1"}, {"a", "2"}}, "1")
	check_format(t, "{a_1}", {{"a_1", "v"}}, "v")
}

@(test)
test_format_escapes_missing_and_malformed :: proc(t: ^testing.T) {
	check_format(t, "{{size}}", {{"size", "X"}}, "{size}")
	check_format(t, "{{{size}}}", {{"size", "X"}}, "{X}")
	check_format(t, "a}}b{{c", nil, "a}b{c")
	check_format(t, "{{", nil, "{")
	check_format(t, "}}", nil, "}")
	// Missing names stay literal and are not an error.
	check_format(t, "{size}/{missing}", {{"size", "3"}}, "3/{missing}")
	check_format(t, "{missing}", nil, "{missing}")
	// Malformed braces stay literal.
	check_format(t, "{", nil, "{")
	check_format(t, "{}", nil, "{}")
	check_format(t, "{a b}", {{"a", "X"}}, "{a b}")
	check_format(t, "{unclosed", {{"unclosed", "X"}}, "{unclosed")
	check_format(t, "x}y", nil, "x}y")
	check_format(t, "{a-b}", {{"a-b", "X"}}, "{a-b}")
}

@(test)
test_format_buffer_limits :: proc(t: ^testing.T) {
	params := []Placeholder{{"name", "world"}}
	// Exact fit succeeds.
	exact: [11]u8
	text, ok := format_into(exact[:], "hello {name}", params)
	testing.expect(t, ok, "exact fit should succeed")
	testing.expect_value(t, text, "hello world")
	// One byte short: the full buffer comes back with ok=false.
	short: [5]u8
	text, ok = format_into(short[:], "hello {name}", params)
	testing.expect(t, !ok, "short buffer must report overflow")
	testing.expect_value(t, text, "hello")
	testing.expect_value(t, len(text), 5)
	// Overflow inside a substituted value.
	tiny: [8]u8
	text, ok = format_into(tiny[:], "hello {name}", params)
	testing.expect(t, !ok, "value overflow must report")
	testing.expect_value(t, text, "hello wo")
	// Empty buffer: only the empty template fits.
	empty_text, empty_ok := format_into(nil, "x", nil)
	testing.expect(t, !empty_ok && len(empty_text) == 0, "nil buffer cannot fit x")
	blank_text, blank_ok := format_into(nil, "", nil)
	testing.expect(t, blank_ok && len(blank_text) == 0, "nil buffer fits empty template")
}

@(test)
test_format_catalog_and_chain :: proc(t: ^testing.T) {
	catalog := packed_test_catalog({"en", "de"}, 1, {"{size}/s", "{size}/s (DE)"}, nil)
	buf: [64]u8
	params := []Placeholder{{"size", "9"}}
	text, ok := format_catalog_into(buf[:], catalog, 1, 0, params)
	testing.expect(t, ok, "catalog format fits")
	testing.expect_value(t, text, "9/s (DE)")
	chain, found := resolve_chain(catalog, "de-AT")
	testing.expect(t, found, "de-AT resolves to de")
	text, ok = format_in_chain_into(buf[:], catalog, chain, 0, params)
	testing.expect(t, ok, "chain format fits")
	testing.expect_value(t, text, "9/s (DE)")
	// Missing key formats the empty chain text.
	text, ok = format_catalog_into(buf[:], catalog, 1, 7, params)
	testing.expect(t, ok && len(text) == 0, "missing key formats empty")
}
