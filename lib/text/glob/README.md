# onaz:text/glob

Pure-Odin, WASM-safe, linear-time glob matching, multi-pattern `Glob_Set`,
and a `.gitignore` rule engine. Matching never allocates: `match`,
`pattern_match`, `set_match_any`, `set_match_indices`, and
`gitignore_is_ignored` perform no heap allocation.

The matcher uses an iterative two-pointer algorithm with saved restart
indices for `*` and `**`. No recursion runs on star tokens, so patterns
such as `a*a*a*a*a*a*a*a*a*a*b` stay strictly `O(m * n)` in the worst
case instead of backtracking exponentially.

## Syntax

- `*` matches any bytes except `/`.
- `**` as a whole path segment matches zero or more path segments.
  A trailing `/**` requires at least one segment after the prefix.
  `**/` matches zero or more leading segments, and `/**/` matches zero
  or more middle segments.
- `?` matches one non-separator byte.
- `[abc]`, `[a-z]`, `[!a-z]` and `[^a-z]` match character classes.
- `\` escapes the following byte. A trailing unescaped `\` is invalid.
- `{a,b,c}` tries alternatives. Nested braces are bounded to
  `MAX_BRACE_DEPTH` (8); exceeding the bound returns `Too_Many_Braces`.
  With `allow_braces = false`, braces are ordinary literal bytes.

`Options{case_insensitive = true}` folds ASCII letters in literals and
classes. `Options{normalize_separators = true}` treats `\` in the matched
path as `/`; pattern `\` remains an escape.

## Single pattern

```odin
import "onaz:text/glob"

matched, err := glob.match("src/**/*.odin", "src/pkg/main.odin")
if err != .None {
	// Invalid_Pattern, Unclosed_Bracket, Unclosed_Brace, Too_Many_Braces
}

p, cerr := glob.compile("**/*.odin")
defer glob.pattern_destroy(&p)
if cerr == .None && glob.pattern_match(&p, "lib/text/glob/glob_test.odin") {
	// fast classified match
}
```

`compile` classifies patterns as `Exact`, `Extension`, `Prefix`,
`Contains`, or `General`. `General` patterns extract literal prefix and
suffix pre-filters before running the linear matcher.

## Multi-pattern set

```odin
s: glob.Glob_Set
glob.set_init(&s)
defer glob.set_destroy(&s)

idx, err := glob.set_add(&s, "*.odin")
any := glob.set_match_any(&s, "src/main.odin")
out: [16]int
n := glob.set_match_indices(&s, "src/main.odin", out[:])
```

Rules are stored contiguously. Exact literals and extension suffixes are
indexed with small open-addressed hash tables, making `set_match_any`
skip unrelated rules in constant time; remaining prefix, contains, and
general rules are pre-filtered and matched in order. `set_match_indices`
writes up to `len(out)` matching rule indices in ascending order and
returns the number written. `set_init` accepts `opts` and an explicit
`allocator`.

## .gitignore rules

```odin
gi, err := glob.gitignore_parse(src)
defer glob.gitignore_destroy(&gi)
ignored := glob.gitignore_is_ignored(&gi, "build/out.txt", false)
```

Supported Git semantics:

- Blank lines and `#` comments are skipped; `\#` matches a literal `#`.
- Trailing unescaped spaces are trimmed; `\ ` keeps a space.
- Leading `!` negates a rule; the last matching rule wins.
- Trailing `/` makes a rule directory-only; it also matches ancestor
  directories of a path.
- A leading or middle `/` anchors a rule to the base directory. Rules
  without a slash match a basename at any depth.
- `**/`, `/**`, and `/**/` are supported by the same linear glob matcher.
- Rules match affected ancestor directories, so ignoring a directory
  ignores paths beneath it unless a later negated rule matches them.

Patterns are compiled with `allow_braces = false` and case-sensitive,
separator-normalized matching, matching Git's fnmatch behavior. The
zero value `Gitignore` is valid and ignores nothing.

## Errors and allocation

`Error` is an `enum u8`: `None`, `Invalid_Pattern`, `Unclosed_Bracket`,
`Unclosed_Brace`, `Too_Many_Braces`, `Out_Of_Memory`. Compilation takes
an explicit allocator (defaulting to `context.allocator`); no library
code uses `context.temp_allocator` and no non-test file imports an OS
API.
