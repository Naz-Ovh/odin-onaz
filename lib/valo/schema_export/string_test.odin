// Exact schema text for the text steps, and the gaps they leave.
package schema_export

import "core:testing"
import v "onaz:valo"

// Wrap puts one property schema into the object schema around it.
PRE :: `{"type":"object","properties":{"s":`
POST :: `}}`
REQ :: `},"required":["s"]}`

@(test)
test_string_presence :: proc(t: ^testing.T) {
	s: string
	expect_schema(t, {v.field("s", &s, .Optional)}, PRE + `{"type":"string"}` + POST)
	expect_schema(t, {v.field("s", &s, .Nullable)}, PRE + `{"type":["string","null"]}` + POST)
	expect_schema(t, {v.field("s", &s, .Required)}, PRE + `{"type":"string","minLength":1}` + REQ)
	// The required message step also makes the key required and rejects empty text.
	expect_schema(t, {v.field("s", &s, v.required("need it"))}, PRE + `{"type":"string","minLength":1}` + REQ)
	expect_schema(
		t,
		{v.field("s", &s, .Required, .Nullable)},
		PRE + `{"type":["string","null"],"minLength":1}` + REQ,
	)
	expect_schema(t, {v.field("s", &s, .Non_Empty)}, PRE + `{"type":"string","minLength":1}` + POST)
	// Message steps change nothing.
	expect_schema(t, {v.field("s", &s, v.min(1), v.msg("short"), v.type_msg("bad"))}, PRE + `{"type":"string","minLength":1}` + POST)
}

@(test)
test_string_lengths_in_code_points :: proc(t: ^testing.T) {
	s: string
	runes := Options{rune_len = true}
	expect_schema(t, {v.field("s", &s, v.min(2))}, PRE + `{"type":"string","minLength":2}` + POST, runes)
	expect_schema(t, {v.field("s", &s, v.max(5))}, PRE + `{"type":"string","maxLength":5}` + POST, runes)
	expect_schema(t, {v.field("s", &s, v.range(2, 5))}, PRE + `{"type":"string","minLength":2,"maxLength":5}` + POST, runes)
	expect_schema(t, {v.field("s", &s, v.exact_len(4))}, PRE + `{"type":"string","minLength":4,"maxLength":4}` + POST, runes)
	expect_schema(t, {v.field("s", &s, v.exact_len(0))}, PRE + `{"type":"string","maxLength":0}` + POST, runes)
	// Tighter limits win, in any order.
	expect_schema(
		t,
		{v.field("s", &s, v.min(2), v.min(4), v.min(3), v.max(9), v.max(7), v.max(8))},
		PRE + `{"type":"string","minLength":4,"maxLength":7}` + POST,
		runes,
	)
	// A negative maximum can never hold.
	expect_schema(t, {v.field("s", &s, v.max(-1))}, PRE + `{"type":"string","minLength":1,"maxLength":0}` + POST, runes)
}

@(test)
test_string_lengths_in_bytes :: proc(t: ^testing.T) {
	s: string
	// A byte maximum is also a character maximum. A byte minimum n means at least ceil(n / 4) characters.
	expect_schema(t, {v.field("s", &s, v.min(9), v.max(64))}, PRE + `{"type":"string","minLength":3,"maxLength":64}` + POST)
	expect_schema(t, {v.field("s", &s, v.min(1))}, PRE + `{"type":"string","minLength":1}` + POST)
	expect_schema(t, {v.field("s", &s, v.exact_len(1))}, PRE + `{"type":"string","minLength":1,"maxLength":1}` + POST)
	expect_schema(t, {v.field("s", &s, v.range(4, 4))}, PRE + `{"type":"string","minLength":1,"maxLength":4}` + POST)
	expect_gaps(
		t,
		{v.field("s", &s, v.min(9), v.max(64))},
		{"s", "s"},
		{GAP_BYTES, GAP_BYTES},
	)
	expect_gaps(t, {v.field("s", &s, v.min(1), v.max(0), .Required)}, {}, {})
	expect_gaps(t, {v.field("s", &s, v.min(9))}, {"s"}, {GAP_BYTES}, Options{})
	expect_gaps(t, {v.field("s", &s, v.min(9), v.max(64))}, {}, {}, Options{rune_len = true})
}

@(test)
test_string_formats :: proc(t: ^testing.T) {
	s: string
	expect_schema(t, {v.field("s", &s, .Email)}, PRE + `{"type":"string","format":"email"}` + POST)
	expect_schema(t, {v.field("s", &s, v.email("bad"))}, PRE + `{"type":"string","format":"email"}` + POST)
	expect_schema(t, {v.field("s", &s, .Url)}, PRE + `{"type":"string","format":"uri"}` + POST)
	expect_schema(t, {v.field("s", &s, v.url())}, PRE + `{"type":"string","format":"uri"}` + POST)
	expect_schema(t, {v.field("s", &s, .Uuid)}, PRE + `{"type":"string","format":"uuid"}` + POST)
	expect_schema(t, {v.field("s", &s, v.uuid())}, PRE + `{"type":"string","format":"uuid"}` + POST)
	expect_schema(t, {v.field("s", &s, .Ipv4)}, PRE + `{"type":"string","format":"ipv4"}` + POST)
	expect_schema(t, {v.field("s", &s, .Ipv6)}, PRE + `{"type":"string","format":"ipv6"}` + POST)
	expect_schema(t, {v.field("s", &s, .Date_Iso)}, PRE + `{"type":"string","format":"date"}` + POST)
	expect_schema(t, {v.field("s", &s, .Rfc3339)}, PRE + `{"type":"string","format":"date-time"}` + POST)
}

@(test)
test_string_fixed_patterns :: proc(t: ^testing.T) {
	s: string
	expect_schema(t, {v.field("s", &s, .Slug)}, PRE + `{"type":"string","pattern":"^[a-z0-9]+(-[a-z0-9]+)*$"}` + POST)
	expect_schema(t, {v.field("s", &s, .Hex)}, PRE + `{"type":"string","pattern":"^[0-9a-fA-F]+$"}` + POST)
	expect_schema(t, {v.field("s", &s, .Digits)}, PRE + `{"type":"string","pattern":"^[0-9]+$"}` + POST)
	expect_schema(t, {v.field("s", &s, .Alpha)}, PRE + `{"type":"string","pattern":"^[a-zA-Z]+$"}` + POST)
	expect_schema(t, {v.field("s", &s, .Alnum)}, PRE + `{"type":"string","pattern":"^[a-zA-Z0-9]+$"}` + POST)
	semver :: `{"type":"string","pattern":"^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)` +
		`(-(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*)?` +
		`(\\+[0-9a-zA-Z-]+(\\.[0-9a-zA-Z-]+)*)?$"}`
	expect_schema(t, {v.field("s", &s, .Semver)}, PRE + semver + POST)
}

@(test)
test_string_text_patterns_are_escaped_twice :: proc(t: ^testing.T) {
	s: string
	expect_schema(t, {v.field("s", &s, v.prefix("ab"))}, PRE + `{"type":"string","pattern":"^ab"}` + POST)
	expect_schema(t, {v.field("s", &s, v.suffix("ab"))}, PRE + `{"type":"string","pattern":"ab$"}` + POST)
	expect_schema(t, {v.field("s", &s, v.contains("ab"))}, PRE + `{"type":"string","pattern":"ab"}` + POST)
	// Regex marks get a backslash, and the backslash is escaped again for JSON.
	expect_schema(
		t,
		{v.field("s", &s, v.contains("a.b*(c)[d]{e}|f?+^$/"))},
		PRE + `{"type":"string","pattern":"a\\.b\\*\\(c\\)\\[d\\]\\{e\\}\\|f\\?\\+\\^\\$\\/"}` + POST,
	)
	// A quote and a backslash in the text also need JSON escapes.
	expect_schema(t, {v.field("s", &s, v.prefix("a\"b\\c\n"))}, PRE + `{"type":"string","pattern":"^a\"b\\\\c\n"}` + POST)
	// A dash is not special outside a class, and `\-` would be an error in unicode mode.
	expect_schema(t, {v.field("s", &s, v.prefix("a-b"))}, PRE + `{"type":"string","pattern":"^a-b"}` + POST)
	expect_schema(t, {v.field("s", &s, v.prefix("é😀"))}, PRE + "{\"type\":\"string\",\"pattern\":\"^é😀\"}" + POST)
	// Empty text is found in every string: nothing to say.
	expect_schema(t, {v.field("s", &s, v.prefix(""), v.suffix(""), v.contains(""))}, PRE + `{"type":"string"}` + POST)
}

@(test)
test_string_choices :: proc(t: ^testing.T) {
	s: string
	abc := []string{"a", "b", "c"}
	bcd := []string{"b", "c", "d"}
	expect_schema(t, {v.field("s", &s, v.one_of({"a", "b\"q"}))}, PRE + `{"type":"string","enum":["a","b\"q"]}` + POST)
	// Null must be listed, or the enum would refuse it.
	expect_schema(t, {v.field("s", &s, .Nullable, v.one_of({"a"}))}, PRE + `{"type":["string","null"],"enum":["a",null]}` + POST)
	// Two lists must both hold.
	expect_schema(t, {v.field("s", &s, v.one_of(abc), v.one_of(bcd))}, PRE + `{"type":"string","enum":["b","c"]}` + POST)
	expect_schema(t, {v.field("s", &s, v.one_of({"x"}), v.one_of({"y"}))}, PRE + `{"type":"string","enum":[]}` + POST)
	expect_schema(t, {v.field("s", &s, v.one_of({"a", "a", "b"}))}, PRE + `{"type":"string","enum":["a","b"]}` + POST)
	expect_schema(t, {v.field("s", &s, .Nullable, v.one_of({}))}, PRE + `{"type":["string","null"],"enum":[null]}` + POST)
}

@(test)
test_string_default_and_required :: proc(t: ^testing.T) {
	s: string
	expect_schema(t, {v.field("s", &s, v.default("hi"))}, PRE + `{"type":"string","default":"hi"}` + POST)
	// A default fills a missing key, so the key is not required. Empty text still fails the rule.
	expect_schema(t, {v.field("s", &s, .Required, v.default("hi"))}, PRE + `{"type":"string","minLength":1,"default":"hi"}` + POST)
	// The first default is used.
	expect_schema(t, {v.field("s", &s, v.default("a"), v.default("b"))}, PRE + `{"type":"string","default":"a"}` + POST)
}

@(test)
test_string_several_patterns_and_formats :: proc(t: ^testing.T) {
	s: string
	expect_schema(
		t,
		{v.field("s", &s, .Slug, .Hex)},
		PRE + `{"type":"string","pattern":"^[a-z0-9]+(-[a-z0-9]+)*$","allOf":[{"pattern":"^[0-9a-fA-F]+$"}]}` + POST,
	)
	expect_schema(
		t,
		{v.field("s", &s, .Email, .Url)},
		PRE + `{"type":"string","format":"email","allOf":[{"format":"uri"}]}` + POST,
	)
	expect_schema(
		t,
		{v.field("s", &s, .Slug, .Email, v.prefix("a"), .Url)},
		PRE + `{"type":"string","format":"email","pattern":"^[a-z0-9]+(-[a-z0-9]+)*$","allOf":[{"format":"uri"},{"pattern":"^a"}]}` + POST,
	)
	// The same rule twice is written once.
	expect_schema(t, {v.field("s", &s, .Hex, .Hex, .Email, v.email())}, PRE + `{"type":"string","format":"email","pattern":"^[0-9a-fA-F]+$"}` + POST)
}

@(test)
test_string_trim_keeps_only_minimum_length :: proc(t: ^testing.T) {
	s: string
	runes := Options{rune_len = true}
	// Rules before Trim see the raw text.
	expect_schema(t, {v.field("s", &s, v.max(5), .Trim)}, PRE + `{"type":"string","maxLength":5}` + POST, runes)
	// A minimum after Trim holds for the longer raw text too. A maximum or a format does not.
	expect_schema(t, {v.field("s", &s, .Trim, v.min(2))}, PRE + `{"type":"string","minLength":2}` + POST, runes)
	expect_schema(t, {v.field("s", &s, .Trim, .Required)}, PRE + `{"type":"string","minLength":1}` + REQ, runes)
	expect_schema(t, {v.field("s", &s, .Trim, v.max(5))}, PRE + `{"type":"string"}` + POST, runes)
	expect_schema(t, {v.field("s", &s, .Trim, .Email)}, PRE + `{"type":"string"}` + POST, runes)
	expect_schema(t, {v.field("s", &s, .Trim, .Slug, v.one_of({"a"}), v.prefix("a"))}, PRE + `{"type":"string"}` + POST, runes)
	expect_gaps(
		t,
		{v.field("s", &s, .Trim, v.max(5), .Email, .Slug)},
		{"s", "s", "s", "s"},
		{GAP_TRIM, GAP_AFTER_TRIM_MAX, GAP_AFTER_TRIM, GAP_AFTER_TRIM},
		runes,
	)
	// Trim and a case change together: only the minimum stays.
	expect_schema(t, {v.field("s", &s, .Lower, .Trim, v.min(1), .Hex)}, PRE + `{"type":"string","minLength":1}` + POST, runes)
}

@(test)
test_string_case_change_keeps_case_free_rules :: proc(t: ^testing.T) {
	s: string
	runes := Options{rune_len = true}
	// Letters in both cases read the same for these rules, and the length does not change.
	expect_schema(
		t,
		{v.field("s", &s, .Lower, v.max(8), .Email, .Hex, .Semver)},
		PRE + `{"type":"string","format":"email","maxLength":8,"pattern":"^[0-9a-fA-F]+$"` +
		`,"allOf":[{"pattern":"^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)` +
		`(-(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*)?` +
		`(\\+[0-9a-zA-Z-]+(\\.[0-9a-zA-Z-]+)*)?$"}]}` + POST,
		runes,
	)
	// These read the letter case, so they are left out.
	expect_schema(t, {v.field("s", &s, .Upper, .Slug, v.one_of({"A"}), v.prefix("A"), v.suffix("A"), v.contains("A"))}, PRE + `{"type":"string"}` + POST, runes)
	expect_gaps(
		t,
		{v.field("s", &s, .Upper, .Slug, v.prefix("A"))},
		{"s", "s", "s"},
		{GAP_CASE, GAP_AFTER_CASE, GAP_AFTER_CASE},
		runes,
	)
	// Rules before the change see the raw text.
	expect_schema(t, {v.field("s", &s, .Slug, .Lower)}, PRE + `{"type":"string","pattern":"^[a-z0-9]+(-[a-z0-9]+)*$"}` + POST, runes)
}

check_never :: proc(s: string) -> bool {
	return len(s) > 0
}

@(test)
test_string_check_is_a_gap :: proc(t: ^testing.T) {
	s: string
	expect_schema(t, {v.field("s", &s, v.check(check_never, "no"))}, PRE + `{"type":"string"}` + POST)
	expect_gaps(t, {v.field("s", &s, v.check(check_never, "no"))}, {"s"}, {GAP_CHECK})
}

@(test)
test_string_invalid_utf8_becomes_replacement_character :: proc(t: ^testing.T) {
	s: string
	raw := [3]u8{'a', 0xff, 'b'}
	bad := string(raw[:])
	expect_schema(t, {v.field("s", &s, v.prefix(bad))}, PRE + `{"type":"string","pattern":"^a\ufffdb"}` + POST)
	expect_schema(t, {v.field("a\x01b\u00e9", &s)}, `{"type":"object","properties":{"a\u0001bé":{"type":"string"}}}`)
}
