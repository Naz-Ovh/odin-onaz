package ono

import "core:mem"

// Router_Token_Kind tells what one piece of a pattern is.
@(private)
Router_Token_Kind :: enum u8 {
	Static, // Literal bytes, including the slashes around them.
	Param, // A `:name` segment.
	Wild, // A trailing `*` segment.
}

// Router_Token is one piece of a pattern. Only a Static token has text.
@(private)
Router_Token :: struct {
	kind: Router_Token_Kind,
	text: string,
}

// advance_segment returns the next slash-delimited segment and the state for
// the following segment. A trailing slash yields one final empty segment.
@(private)
advance_segment :: proc(path: string, start: int) -> (seg: string, next: int, has_next: bool) {
	i := start
	for i < len(path) && path[i] != '/' {
		i += 1
	}
	seg = path[start:i]
	if i < len(path) {
		return seg, i + 1, true
	}
	return seg, len(path), false
}

@(private)
string_starts_star :: proc(s: string) -> bool {
	return len(s) > 0 && s[0] == '*'
}

// validate_pattern checks a pattern and counts its parameters, the trailing `*` included.
@(private)
validate_pattern :: proc(pattern: string) -> (param_count: int, ok: bool) {
	if len(pattern) == 0 || pattern[0] != '/' {
		return 0, false
	}
	if len(pattern) == 1 {
		return 0, true
	}
	start := 1
	has := true
	for has {
		seg, next, nh := advance_segment(pattern, start)
		start = next
		has = nh
		if len(seg) == 0 {
			continue
		}
		if seg[0] == ':' {
			if len(seg) == 1 {
				return 0, false
			}
			param_count += 1
			if param_count > MAX_PARAMS {
				return 0, false
			}
		} else if string_starts_star(seg) {
			param_count += 1
			if param_count > MAX_PARAMS || nh {
				return 0, false
			}
		}
	}
	return param_count, true
}

// pattern_tokens splits a valid pattern into static text, `:name` and `*` pieces.
// The slash before a parameter belongs to the static text before it, so a parameter
// always starts a segment, and the static text after it starts with the next slash.
@(private)
pattern_tokens :: proc(pattern: string, allocator: mem.Allocator) -> (tokens: [dynamic]Router_Token, err: mem.Allocator_Error) {
	tokens = make([dynamic]Router_Token, 0, 4, allocator) or_return
	run := 0 // Start of the static text not yet written.
	start := 1
	has := len(pattern) > 1
	for has {
		seg, next, nh := advance_segment(pattern, start)
		is_param := len(seg) > 0 && seg[0] == ':'
		is_wild := string_starts_star(seg)
		if is_param || is_wild {
			append(&tokens, Router_Token{kind = .Static, text = pattern[run:start]}) or_return
			append(&tokens, Router_Token{kind = is_param ? .Param : .Wild}) or_return
			run = start + len(seg)
		}
		start = next
		has = nh
	}
	if run < len(pattern) {
		append(&tokens, Router_Token{kind = .Static, text = pattern[run:]}) or_return
	}
	return tokens, nil
}
