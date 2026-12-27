package ono

import "core:strings"

// url_for builds the path of a named route (see the `name` of get, post, all and on). The values fill
// the parameters of the pattern in order: `:name` parameters, a `*` in the middle (which takes a value
// here, as a path needs a segment) and a trailing `*`. A value is percent-encoded. The value of a
// trailing `*` keeps its slashes. The last optional parameters may be left out. It returns false for
// an unknown name, an empty value for a segment, or a wrong number of values. The text is in the
// request arena.
url_for :: proc(c: ^Ctx($S), name: string, values: ..string) -> (string, bool) {
	if c == nil || c._root == nil {
		return "", false
	}
	root := c._root
	found := named_find(root, name)
	if found < 0 {
		return "", false
	}
	pattern := root.named[found].pattern
	if len(c._url_prefix) > 0 {
		b := strings.builder_make(0, len(c._url_prefix) + len(pattern) + 1, c.arena)
		joined, _ := join_group_pattern(c._url_prefix, pattern, &b)
		pattern = joined
	}
	info, perr := validate_pattern(pattern)
	if perr != .None || len(values) > info.slots || len(values) < info.slots - info.optional {
		return "", false
	}
	sb := strings.builder_make(0, len(pattern) + 16, c.arena)
	if len(pattern) == 1 {
		strings.write_byte(&sb, '/')
	}
	taken := 0
	start := 1
	for has := len(pattern) > 1; has; {
		text, next, more := advance_segment(pattern, start)
		start, has = next, more
		seg, _ := parse_segment(text, more)
		if seg.kind == .Static {
			strings.write_byte(&sb, '/')
			strings.write_string(&sb, text)
			continue
		}
		if taken >= len(values) {
			break // Only optional parameters are left, and they were left out.
		}
		value := values[taken]
		taken += 1
		if len(value) == 0 && seg.kind != .Wild {
			return "", false
		}
		strings.write_byte(&sb, '/')
		write_escaped(&sb, value, keep_slash = seg.kind == .Wild)
	}
	return strings.to_string(sb), true
}

// write_escaped writes value with every byte except the unreserved ones as a percent escape.
@(private)
write_escaped :: proc(sb: ^strings.Builder, value: string, keep_slash: bool) {
	hex := "0123456789ABCDEF"
	for c in transmute([]u8)value {
		switch {
		case is_alnum(c), c == '-', c == '.', c == '_', c == '~', keep_slash && c == '/':
			strings.write_byte(sb, c)
		case:
			strings.write_byte(sb, '%')
			strings.write_byte(sb, hex[c >> 4])
			strings.write_byte(sb, hex[c & 15])
		}
	}
}
