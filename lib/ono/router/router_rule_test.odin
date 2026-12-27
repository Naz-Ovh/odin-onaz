package router

import "core:mem"
import "core:testing"

Rule_Case :: struct {
	rule: string,
	yes:  []string,
	no:   []string,
}

@(private)
RULE_CASES := [?]Rule_Case{
	{`[0-9]+`, {"0", "7", "12345", "000"}, {"", "a", "12a", "a12", "1 2", "-1"}},
	{`\d+`, {"1", "42"}, {"", "x", "4x"}},
	{`\d{2}`, {"12", "00"}, {"", "1", "123", "1a"}},
	{`\d{2,4}`, {"12", "123", "1234"}, {"1", "12345", "ab"}},
	{`\d{0,2}`, {"", "1", "12"}, {"123", "a"}},
	{`[a-z]+`, {"a", "abc", "zz"}, {"", "A", "ab1", "a-b"}},
	{`[a-z0-9_-]+`, {"a", "a-b_c9", "-", "_"}, {"", "A", "a.b", "a b"}},
	{`[^x]+`, {"a", "yz", "1"}, {"", "x", "axb"}},
	{`[^0-9]`, {"a", "-"}, {"", "1", "ab"}},
	{`\w+`, {"abc", "A_9", "_"}, {"", "a-b", "a b", "é"}},
	{`.`, {"a", "-", "\xff"}, {"", "ab"}},
	{`.+`, {"a", "any thing", "\x00\xff"}, {""}},
	{`a|b`, {"a", "b"}, {"", "ab", "c"}},
	{`(ab|a)c?`, {"a", "ab", "ac", "abc"}, {"", "b", "abcc", "bc"}},
	{`(png|jpe?g|gif)`, {"png", "jpg", "jpeg", "gif"}, {"", "pn", "jpeeg", "pngg"}},
	{`[a-z]+\.(png|jpg)`, {"a.png", "photo.jpg"}, {"png", "a.gif", "a.png.", ".png", "A.png"}},
	{`v\d+(\.\d+)*`, {"v1", "v1.2", "v10.20.30"}, {"v", "v1.", "1.2", "v1..2"}},
	{`(a*)*b`, {"b", "ab", "aaab"}, {"", "a", "aac"}},
	{`(a|aa)+b`, {"ab", "aab", "aaaab"}, {"", "b", "aa", "aabb"}},
	{`x?`, {"", "x"}, {"xx", "y"}},
	{`a{3}b{0,1}`, {"aaa", "aaab"}, {"aa", "aaaa", "aaabb"}},
	{`[\]\-\\]+`, {"]", "-", "\\", "]-\\"}, {"", "a"}},
	{`[a\-z]+`, {"a", "-", "z", "a-z"}, {"b", "a-b"}},
	{`\.\*\+\?\(\)\[\]\{\}\|\^\$`, {".*+?()[]{}|^$"}, {".", ""}},
	{`[\d\w]+`, {"a1", "_"}, {"", "-"}},
	{`a||`, {"a", ""}, {"b"}},
}

@(private)
RULE_BAD := [?]string{
	"", `[]`, `[a-`, `[z-a]`, `(`, `)`, `(a`, `a)`, `*`, `+`, `?`, `a**`, `a+*`, `a{`, `a{}`, `a{,2}`, `a{2,1}`, `a{x}`,
	`a{2`, `a{256}`, `{2}`, `^a`, `a$`, `\`, `\q`, `\1`, `a\`, `[\q]`, `}`, `]`, `{`,
}

@(private)
rule_compiles :: proc(src: string) -> (Rule_Dfa, Pattern_Error) {
	return rule_compile(src, context.allocator)
}

@(test)
test_rule_matches_whole_segments :: proc(t: ^testing.T) {
	for c in RULE_CASES {
		dfa, err := rule_compiles(c.rule)
		testing.expectf(t, err == .None, "%q: %v", c.rule, err)
		if err != .None {
			continue
		}
		defer delete(dfa.trans)
		for s in c.yes {
			testing.expectf(t, rule_matches(&dfa, s), "%q should match %q", c.rule, s)
		}
		for s in c.no {
			testing.expectf(t, !rule_matches(&dfa, s), "%q should not match %q", c.rule, s)
		}
	}
}

@(test)
test_rule_refuses_bad_rules :: proc(t: ^testing.T) {
	for src in RULE_BAD {
		dfa, err := rule_compiles(src)
		testing.expectf(t, err == .Bad_Rule, "%q: got %v want Bad_Rule", src, err)
		if err == .None {
			delete(dfa.trans)
		}
	}
}

@(test)
test_rule_limits :: proc(t: ^testing.T) {
	// Counted repeats copy their part: nested counts blow past the NFA limit and are refused.
	for src in ([]string{`(((a{255}){255}){255})`, `([a-z]{200}){200}`, `((a{16}){16}){16}`}) {
		dfa, err := rule_compiles(src)
		testing.expectf(t, err == .Rule_Too_Complex, "%q: got %v want Rule_Too_Complex", src, err)
		if err == .None {
			delete(dfa.trans)
		}
	}
	// A long source and deep groups are refused too.
	long: [MAX_RULE_LEN + 1]u8
	for &c in long {
		c = 'a'
	}
	_, err := rule_compiles(string(long[:]))
	testing.expect_value(t, err, Pattern_Error.Rule_Too_Complex)
	deep: [2 * (MAX_RULE_GROUPS + 2) + 1]u8
	for i in 0 ..< MAX_RULE_GROUPS + 2 {
		deep[i] = '('
		deep[len(deep) - 1 - i] = ')'
	}
	deep[MAX_RULE_GROUPS + 2] = 'a'
	_, err = rule_compiles(string(deep[:]))
	testing.expect_value(t, err, Pattern_Error.Rule_Too_Complex)

	// The largest rules that are allowed still work.
	dfa, ok_err := rule_compiles(`[a-z0-9]{1,200}`)
	testing.expect_value(t, ok_err, Pattern_Error.None)
	defer delete(dfa.trans)
	text: [200]u8
	for &c in text {
		c = 'k'
	}
	testing.expect(t, rule_matches(&dfa, string(text[:])), "200 bytes")
	text[199] = '-'
	testing.expect(t, !rule_matches(&dfa, string(text[:])), "bad last byte")
	testing.expect(t, !rule_matches(&dfa, ""), "empty")
}

// A rule that makes a backtracking matcher take exponential time costs one table step per byte here.
@(test)
test_rule_time_is_linear :: proc(t: ^testing.T) {
	big := make([]u8, 1 << 20)
	defer delete(big)
	for &c in big {
		c = 'a'
	}
	for src in ([]string{`(a|aa)+b`, `(a*)*b`, `(a+)+b`, `(a|a)*b`, `((a?){30}a{30})`}) {
		dfa, err := rule_compiles(src)
		testing.expectf(t, err == .None, "%q: %v", src, err)
		if err != .None {
			continue
		}
		defer delete(dfa.trans)
		testing.expectf(t, !rule_matches(&dfa, string(big)), "%q must not match 1 MiB of a", src)
		big[len(big) - 1] = 'b'
		testing.expectf(t, rule_matches(&dfa, string(big)) == (src != `((a?){30}a{30})`), "%q on a...ab", src)
		big[len(big) - 1] = 'a'
	}
}

@(test)
test_rule_tables_are_in_range :: proc(t: ^testing.T) {
	for c in RULE_CASES {
		dfa, err := rule_compiles(c.rule)
		if err != .None {
			continue
		}
		defer delete(dfa.trans)
		n, ncls := len(dfa.trans), int(dfa.ncls)
		testing.expectf(t, n % ncls == 0 && int(dfa.start) < n && int(dfa.accept_from) <= n, "%q: table shape", c.rule)
		for v in dfa.trans {
			testing.expectf(t, int(v) < n && int(v) % ncls == 0, "%q: entry %d", c.rule, v)
		}
		for b in dfa.classes {
			testing.expectf(t, int(b) < ncls, "%q: class %d", c.rule, b)
		}
		// Row 0 is the dead state.
		for k in 0 ..< ncls {
			testing.expect_value(t, dfa.trans[k], u16(0))
		}
	}
}

@(test)
test_rule_compile_survives_failing_allocator :: proc(t: ^testing.T) {
	// A rule whose table cannot be allocated is refused with Out_Of_Memory and nothing is kept.
	fail := mem.Allocator{procedure = fail_alloc_proc, data = nil}
	_, err := rule_compile(`[0-9]+`, fail)
	testing.expect_value(t, err, Pattern_Error.Out_Of_Memory)
}

@(private)
fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	return nil, .Out_Of_Memory
}
