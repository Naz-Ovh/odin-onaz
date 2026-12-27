// Regular expressions for the text rules, already escaped for JSON.
// They use only syntax that works with ECMAScript, RE2, PCRE and Python.
package schema_export

// Pat_Kind selects a fixed pattern or a pattern built from step text.
Pat_Kind :: enum u8 {
	Slug,
	Semver,
	Hex,
	Digits,
	Alpha,
	Alnum,
	Prefix,
	Suffix,
	Contains,
}

// Pattern is one pattern rule; `text` is used by Prefix, Suffix and Contains.
Pattern :: struct {
	kind: Pat_Kind,
	text: string,
}

// Lowercase letters and digits, joined by single hyphens, as `is_slug` reads them.
@(private = "file")
PATTERN_SLUG :: `"^[a-z0-9]+(-[a-z0-9]+)*$"`

// Semantic Versioning 2.0.0, with no leading zeros in numbers, as `is_semver` reads it.
@(private = "file")
PATTERN_SEMVER :: `"^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)` +
	`(-(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*)?` +
	`(\\+[0-9a-zA-Z-]+(\\.[0-9a-zA-Z-]+)*)?$"`

@(private = "file")
PATTERN_HEX :: `"^[0-9a-fA-F]+$"`

@(private = "file")
PATTERN_DIGITS :: `"^[0-9]+$"`

@(private = "file")
PATTERN_ALPHA :: `"^[a-zA-Z]+$"`

@(private = "file")
PATTERN_ALNUM :: `"^[a-zA-Z0-9]+$"`

// put_pattern appends the quoted JSON string of one pattern.
put_pattern :: proc(s: ^State, p: Pattern) {
	switch p.kind {
	case .Slug:
		put(s, PATTERN_SLUG)
	case .Semver:
		put(s, PATTERN_SEMVER)
	case .Hex:
		put(s, PATTERN_HEX)
	case .Digits:
		put(s, PATTERN_DIGITS)
	case .Alpha:
		put(s, PATTERN_ALPHA)
	case .Alnum:
		put(s, PATTERN_ALNUM)
	case .Prefix:
		put(s, `"^`)
		put_regex_text(s, p.text)
		put_byte(s, '"')
	case .Suffix:
		put_byte(s, '"')
		put_regex_text(s, p.text)
		put(s, `$"`)
	case .Contains:
		put_byte(s, '"')
		put_regex_text(s, p.text)
		put_byte(s, '"')
	}
}

// is_regex_special reports whether a byte has a meaning in a regular expression.
// `-` is not listed: it is only special inside `[]`, and `\-` is an error in unicode mode.
is_regex_special :: proc "contextless" (c: u8) -> bool {
	switch c {
	case '\\', '^', '$', '.', '|', '?', '*', '+', '(', ')', '[', ']', '{', '}', '/':
		return true
	}
	return false
}

// put_regex_text appends text as a literal regular expression, escaped again for JSON.
put_regex_text :: proc(s: ^State, text: string) {
	start := 0
	for i in 0 ..< len(text) {
		if !is_regex_special(text[i]) {
			continue
		}
		put_json_chars(s, text[start:i])
		put_json_chars(s, `\`)
		put_json_chars(s, text[i:i + 1])
		start = i + 1
	}
	put_json_chars(s, text[start:])
}
