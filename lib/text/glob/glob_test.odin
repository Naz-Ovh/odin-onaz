#+build !freestanding
#+build !js
package glob

import "core:mem"
import "core:testing"
import "core:time"

@(private)
expect_match :: proc(t: ^testing.T, pattern, path: string, want: bool, opts := DEFAULT_OPTIONS) {
	got, err := match(pattern, path, opts)
	testing.expect_value(t, err, Error.None)
	if got != want {
		testing.expectf(t, false, "match(%q, %q): got %v, want %v", pattern, path, got, want)
	}
}

@(test)
test_match_basic_syntax :: proc(t: ^testing.T) {
	expect_match(t, "foo", "foo", true)
	expect_match(t, "foo", "bar", false)
	expect_match(t, "", "", true)
	expect_match(t, "", "a", false)
	expect_match(t, "*", "", true)
	expect_match(t, "*", "abc", true)
	expect_match(t, "*", "a/b", false)
	expect_match(t, "a*b", "ab", true)
	expect_match(t, "a*b", "acccb", true)
	expect_match(t, "a*b", "accc", false)
	expect_match(t, "a*b", "a/b", false)
	expect_match(t, "src/*.odin", "src/main.odin", true)
	expect_match(t, "src/*.odin", "src/sub/main.odin", false)
	expect_match(t, "?at", "cat", true)
	expect_match(t, "?at", "at", false)
	expect_match(t, "a?c", "a/c", false)
	expect_match(t, "**", "a/b/c", true)
	expect_match(t, "**", "", true)
	expect_match(t, "a/**/b", "a/b", true)
	expect_match(t, "a/**/b", "a/x/b", true)
	expect_match(t, "a/**/b", "a/x/y/b", true)
	expect_match(t, "a/**/b", "a/x/y/c", false)
	expect_match(t, "**/foo", "foo", true)
	expect_match(t, "**/foo", "a/b/foo", true)
	expect_match(t, "**/foo", "a/b/foobar", false)
	expect_match(t, "src/**", "src/a.odin", true)
	expect_match(t, "src/**", "src/a/b.odin", true)
	expect_match(t, "src/**", "src", false)
	expect_match(t, "src/**", "src/", true)
	expect_match(t, "a**b", "a/x/b", false)
}

@(test)
test_match_classes_escapes_braces :: proc(t: ^testing.T) {
	expect_match(t, "[abc]", "b", true)
	expect_match(t, "[abc]", "d", false)
	expect_match(t, "[a-z]", "m", true)
	expect_match(t, "[a-z]", "M", false)
	expect_match(t, "[!a-z]", "M", true)
	expect_match(t, "[!a-z]", "m", false)
	expect_match(t, "[^0-9]", "x", true)
	expect_match(t, "[^0-9]", "5", false)
	expect_match(t, "file\\*.txt", "file*.txt", true)
	expect_match(t, "file\\*.txt", "fileA.txt", false)
	expect_match(t, "\\#x", "#x", true)
	expect_match(t, "a\\?b", "a?b", true)
	expect_match(t, "{foo,bar}.txt", "foo.txt", true)
	expect_match(t, "{foo,bar}.txt", "bar.txt", true)
	expect_match(t, "{foo,bar}.txt", "baz.txt", false)
	expect_match(t, "{a,b}{c,d}", "bd", true)
	expect_match(t, "{a,{b,c}}", "c", true)
	expect_match(t, "{a,{b,c}}", "d", false)
	expect_match(t, "x{a,}y", "xy", true)
	expect_match(t, "file\\{x\\}", "file{x}", true)
	bare := Options{allow_braces = false}
	expect_match(t, "{a,b}", "{a,b}", true, bare)
	expect_match(t, "{a,b}", "a", false, bare)
}

@(test)
test_match_options :: proc(t: ^testing.T) {
	ci := Options{case_insensitive = true, allow_braces = true}
	expect_match(t, "Foo*.TXT", "fOObar.txt", true, ci)
	expect_match(t, "a[b-d]e", "aCe", true, ci)
	expect_match(t, "[A-Z]", "q", true, ci)
	win := Options{normalize_separators = true, allow_braces = true}
	expect_match(t, "src/**/*.odin", "src\\pkg\\main.odin", true, win)
	expect_match(t, "?at", "c\\at", false, win)
	expect_match(t, "*", "a\\b", false, win)
}

@(test)
test_validation_errors :: proc(t: ^testing.T) {
	_, err := match("[abc", "a")
	testing.expect_value(t, err, Error.Unclosed_Bracket)
	_, err = match("{a,b", "a")
	testing.expect_value(t, err, Error.Unclosed_Brace)
	_, err = match("abc\\", "abc")
	testing.expect_value(t, err, Error.Invalid_Pattern)
	testing.expect_value(t, validate("ok"), Error.None)
	testing.expect_value(t, validate("[a-z]"), Error.None)
	_, err = match("{a,b}", "{a,b}", Options{allow_braces = false})
	testing.expect_value(t, err, Error.None)

	buf: [128]u8
	buf_len := 0
	for _ in 0..<MAX_BRACE_DEPTH + 1 {
		buf[buf_len] = '{'
		buf_len += 1
	}
	buf[buf_len] = 'a'
	buf_len += 1
	for _ in 0..<MAX_BRACE_DEPTH + 1 {
		buf[buf_len] = ','
		buf[buf_len + 1] = 'b'
		buf[buf_len + 2] = '}'
		buf_len += 3
	}
	nested := string(buf[:buf_len])
	testing.expect_value(t, validate(nested), Error.Too_Many_Braces)
	_, err = match(nested, "a")
	testing.expect_value(t, err, Error.Too_Many_Braces)
}

@(test)
test_redos_torture :: proc(t: ^testing.T) {
	a200: [200]u8
	for i in 0..<len(a200) {
		a200[i] = 'a'
	}
	path := string(a200[:])
	start := time.now()
	matched, err := match("a*a*a*a*a*a*a*a*a*a*b", path)
	elapsed := time.duration_milliseconds(time.since(start))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !matched)
	testing.expect(t, elapsed < 100)

	start = time.now()
	matched, err = match("**/**/**/**/**/**/z", path)
	elapsed = time.duration_milliseconds(time.since(start))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !matched)
	testing.expect(t, elapsed < 100)
}

@(test)
test_pattern_compile_and_match :: proc(t: ^testing.T) {
	cases := []struct {
		pattern: string,
		kind:    Pattern_Kind,
		path:    string,
		want:    bool,
	}{
		{"src/main.odin", .Exact, "src/main.odin", true},
		{"src/main.odin", .Exact, "src/other.odin", false},
		{"*.odin", .Extension, "main.odin", true},
		{"*.odin", .Extension, "src/main.odin", false},
		{"**/*.odin", .Extension, "src/main.odin", true},
		{"**/*.odin", .Extension, "main.odin", true},
		{"src/**", .Prefix, "src/pkg/a.odin", true},
		{"src/**", .Prefix, "src", false},
		{"**/foo/**", .Contains, "a/foo/b", true},
		{"**/foo/**", .Contains, "a/xfoo/b", false},
		{"src/*.odin", .General, "src/a.odin", true},
		{"src/*.odin", .General, "lib/a.odin", false},
	}
	for tc in cases {
		p, err := compile(tc.pattern)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, p.kind, tc.kind)
		testing.expect_value(t, pattern_match(&p, tc.path), tc.want)
		pattern_destroy(&p)
	}
	p, err := compile("Foo*", Options{case_insensitive = true, allow_braces = true})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, pattern_match(&p, "foobar"))
	pattern_destroy(&p)
	_, err = compile("[bad")
	testing.expect_value(t, err, Error.Unclosed_Bracket)
}

@(test)
test_glob_set :: proc(t: ^testing.T) {
	s: Glob_Set
	set_init(&s)
	defer set_destroy(&s)
	patterns := []string{"src/main.odin", "*.odin", "**/*.md", "src/**", "**/vendor/**", "lib/*.c"}
	for pat in patterns {
		idx, err := set_add(&s, pat)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, idx >= 0)
	}
	testing.expect(t, set_match_any(&s, "src/main.odin"))
	testing.expect(t, set_match_any(&s, "other.odin"))
	testing.expect(t, set_match_any(&s, "docs/readme.md"))
	testing.expect(t, set_match_any(&s, "src/deep/file.odin"))
	testing.expect(t, set_match_any(&s, "a/vendor/pkg/file.txt"))
	testing.expect(t, set_match_any(&s, "lib/util.c"))
	testing.expect(t, !set_match_any(&s, "other.txt"))
	testing.expect(t, !set_match_any(&s, "lib/sub/util.c"))

	out: [8]int
	n := set_match_indices(&s, "src/main.odin", out[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, out[0], 0)
	testing.expect_value(t, out[1], 3)

	ci: Glob_Set
	set_init(&ci, Options{case_insensitive = true, allow_braces = true})
	defer set_destroy(&ci)
	_, err := set_add(&ci, "SRC/**/*.ODIN")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, set_match_any(&ci, "src/pkg/main.odin"))
}

@(test)
test_gitignore_semantics :: proc(t: ^testing.T) {
	src := "\n# comment\n*.log\n!important.log\nbuild/\n/root.txt\ndoc/frotz\ntrailing\\ \n\\#hash\na/**/b\nlogs/**\n**/vendor/**\n"
	gi, err := gitignore_parse(src)
	testing.expect_value(t, err, Error.None)
	defer gitignore_destroy(&gi)
	testing.expect(t, gitignore_is_ignored(&gi, "debug.log"))
	testing.expect(t, gitignore_is_ignored(&gi, "dir/debug.log"))
	testing.expect(t, !gitignore_is_ignored(&gi, "important.log"))
	testing.expect(t, !gitignore_is_ignored(&gi, "dir/important.log"))
	testing.expect(t, gitignore_is_ignored(&gi, "build", true))
	testing.expect(t, !gitignore_is_ignored(&gi, "build", false))
	testing.expect(t, gitignore_is_ignored(&gi, "build/out.txt"))
	testing.expect(t, gitignore_is_ignored(&gi, "sub/build", true))
	testing.expect(t, gitignore_is_ignored(&gi, "root.txt"))
	testing.expect(t, !gitignore_is_ignored(&gi, "sub/root.txt"))
	testing.expect(t, gitignore_is_ignored(&gi, "doc/frotz"))
	testing.expect(t, !gitignore_is_ignored(&gi, "a/doc/frotz"))
	testing.expect(t, gitignore_is_ignored(&gi, "trailing "))
	testing.expect(t, gitignore_is_ignored(&gi, "#hash"))
	testing.expect(t, gitignore_is_ignored(&gi, "a/b"))
	testing.expect(t, gitignore_is_ignored(&gi, "a/x/b"))
	testing.expect(t, gitignore_is_ignored(&gi, "logs/x/y"))
	testing.expect(t, !gitignore_is_ignored(&gi, "logs"))
	testing.expect(t, gitignore_is_ignored(&gi, "pkg/vendor/x.txt"))
	testing.expect(t, !gitignore_is_ignored(&gi, "pkg/x.txt"))
}

@(test)
test_zero_alloc_matching :: proc(t: ^testing.T) {
	p, err := compile("src/**/*.odin")
	testing.expect_value(t, err, Error.None)
	defer pattern_destroy(&p)

	s: Glob_Set
	set_init(&s)
	defer set_destroy(&s)
	_, err = set_add(&s, "*.odin")
	testing.expect_value(t, err, Error.None)
	_, err = set_add(&s, "src/**")
	testing.expect_value(t, err, Error.None)

	gi, gerr := gitignore_parse("*.log\n!keep.log\nbuild/\n")
	testing.expect_value(t, gerr, Error.None)
	defer gitignore_destroy(&gi)

	base_alloc := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	before := track.total_allocation_count

	m1, e1 := match("src/**/*.odin", "src/pkg/main.odin")
	m2, e2 := match("a*a*a*a*a*a*a*a*a*a*b", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
	pm := pattern_match(&p, "src/pkg/main.odin")
	sm := set_match_any(&s, "src/pkg/main.odin")
	gi1 := gitignore_is_ignored(&gi, "dir/debug.log")
	gi2 := gitignore_is_ignored(&gi, "keep.log")
	after := track.total_allocation_count

	context.allocator = base_alloc
	testing.expect_value(t, after, before)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, m1 && !m2 && pm && sm && gi1 && !gi2)
}
