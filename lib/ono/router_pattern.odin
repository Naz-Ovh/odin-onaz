package ono

import "core:mem"

// Pattern_Error says why a pattern, a rule or a method name cannot be added to a router.
Pattern_Error :: enum u8 {
	None,
	Not_Absolute, // The pattern is empty or does not start with a slash.
	Empty_Name, // A `:` with no name in front of its rule or `?`.
	Too_Many_Params, // More than MAX_PARAMS values (`:name` and `*` count).
	Star_Not_Last, // A `*name`, or a `*` with text, is not the last segment.
	Rule_Open, // A rule has no closing brace (a slash cannot be inside a rule).
	Rule_Tail, // Text follows the rule where only `?` may follow.
	Bad_Rule, // The rule is not valid, or uses something that is not supported.
	Rule_Too_Complex, // The rule needs more states than the limits allow.
	Optional_Not_Last, // Something that is not an optional `:name?` follows an optional one.
	Pattern_Too_Large,
	Bad_Method, // The method name is not an HTTP token of at most MAX_METHOD_NAME bytes.
	Too_Many_Methods,
	Out_Of_Memory,
}

// pattern_error_text returns a plain explanation of e.
pattern_error_text :: proc(e: Pattern_Error) -> string {
	switch e {
	case .None:
		return "no problem"
	case .Not_Absolute:
		return "a pattern must start with a slash"
	case .Empty_Name:
		return "a parameter needs a name after the colon"
	case .Too_Many_Params:
		return "a pattern can have at most 8 values (parameters, a trailing star and the host labels together)"
	case .Star_Not_Last:
		return "a star with a name, or a star with text after it, must be the last segment"
	case .Rule_Open:
		return "a rule must be closed with a brace inside its segment (a slash cannot be inside a rule)"
	case .Rule_Tail:
		return "only a question mark may follow a rule"
	case .Bad_Rule:
		return "the rule is not valid or uses an unsupported feature"
	case .Rule_Too_Complex:
		return "the rule is too large or too complex"
	case .Optional_Not_Last:
		return "only optional parameters can follow an optional parameter"
	case .Pattern_Too_Large:
		return "the patterns are too large for the router"
	case .Bad_Method:
		return "a method name must be an HTTP token of at most 24 bytes"
	case .Too_Many_Methods:
		return "a router can have at most 24 methods besides the standard ones"
	case .Out_Of_Memory:
		return "out of memory"
	}
	return ""
}

// Router_Token_Kind tells what one piece of a pattern is.
@(private)
Router_Token_Kind :: enum u8 {
	Static, // Literal bytes, including the slashes around them.
	Param, // A `:name` segment, with a rule or without.
	Star, // A `*` segment that is not the last one: it takes one segment and stores nothing.
	Wild, // A trailing `*` segment.
}

// Router_Token is one piece of a pattern. Only a Static token has text. rule is the index
// of the rule of a Param token, or -1 for none.
@(private)
Router_Token :: struct {
	kind: Router_Token_Kind,
	text: string,
	rule: int,
}

// Segment is one parsed slash-delimited piece of a pattern.
@(private)
Segment :: struct {
	kind:     Router_Token_Kind,
	name:     string, // Name of a Param, or of a Wild (`*` alone is named "*").
	rule:     string, // Source of the rule of a Param, or empty.
	optional: bool, // A Param that ends in `?`.
}

// Pattern_Info is what validate_pattern learns about a pattern.
@(private)
Pattern_Info :: struct {
	slots:    int, // Values a match takes at most, a middle `*` included.
	optional: int, // Optional parameters at the end of the pattern.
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

// rule_end returns the index of the brace that closes the one at s[open], or -1. A backslash skips
// the next byte, and braces inside a class `[...]` do not count.
@(private)
rule_end :: proc(s: string, open: int) -> int {
	depth := 0
	in_class := false
	for i := open; i < len(s); i += 1 {
		switch c := s[i]; {
		case c == '\\':
			i += 1
		case in_class:
			in_class = c != ']'
		case c == '[':
			in_class = true
		case c == '{':
			depth += 1
		case c == '}':
			depth -= 1
			if depth == 0 {
				return i
			}
		}
	}
	return -1
}

// parse_segment splits one segment into its kind, name, rule and optional mark. more tells that
// another segment follows.
@(private)
parse_segment :: proc(seg: string, more: bool) -> (s: Segment, err: Pattern_Error) {
	if len(seg) == 0 {
		return Segment{kind = .Static}, .None
	}
	switch seg[0] {
	case '*':
		if seg == "*" && more {
			return Segment{kind = .Star}, .None
		}
		if more {
			return {}, .Star_Not_Last
		}
		return Segment{kind = .Wild, name = seg[1:] if len(seg) > 1 else "*"}, .None
	case ':':
		rest := seg[1:]
		brace := -1
		for c, i in transmute([]u8)rest {
			if c == '{' {
				brace = i
				break
			}
		}
		s.kind = .Param
		if brace < 0 {
			s.optional = len(rest) > 0 && rest[len(rest) - 1] == '?'
			s.name = rest[:len(rest) - 1] if s.optional else rest
		} else {
			s.name = rest[:brace]
			close := rule_end(rest, brace)
			if close < 0 {
				return {}, .Rule_Open
			}
			s.rule = rest[brace + 1:close]
			switch tail := rest[close + 1:]; tail {
			case "":
			case "?":
				s.optional = true
			case:
				return {}, .Rule_Tail
			}
			if len(s.rule) == 0 {
				return {}, .Bad_Rule
			}
		}
		if len(s.name) == 0 {
			return {}, .Empty_Name
		}
		return s, .None
	}
	return Segment{kind = .Static}, .None
}

// validate_pattern checks the shape of a pattern and counts its values. The rules are not compiled here.
@(private)
validate_pattern :: proc(pattern: string) -> (info: Pattern_Info, err: Pattern_Error) {
	if len(pattern) == 0 || pattern[0] != '/' {
		return {}, .Not_Absolute
	}
	if len(pattern) == 1 {
		return {}, .None
	}
	start := 1
	has := true
	for has {
		text, next, more := advance_segment(pattern, start)
		start = next
		has = more
		seg := parse_segment(text, more) or_return
		if info.optional > 0 && !(seg.kind == .Param && seg.optional) {
			return {}, .Optional_Not_Last
		}
		switch seg.kind {
		case .Static:
		case .Param, .Star, .Wild:
			info.slots += 1
			if info.slots > MAX_PARAMS {
				return {}, .Too_Many_Params
			}
			if seg.optional {
				info.optional += 1
			}
		}
	}
	return info, .None
}

// rule_index returns the index of the rule with this source in rules.
@(private)
rule_index :: proc(rules: []Router_Rule_Def, src: string) -> int {
	for rule, i in rules {
		if rule.src == src {
			return i
		}
	}
	return -1
}

// pattern_tokens splits a valid pattern into static text, `:name`, `*` and trailing `*` pieces.
// The slash before a parameter belongs to the static text before it, so a parameter
// always starts a segment, and the static text after it starts with the next slash.
// An optional mark is ignored here: the caller cuts the tokens for each optional variant.
@(private)
pattern_tokens :: proc(pattern: string, rules: []Router_Rule_Def, allocator: mem.Allocator) -> (tokens: [dynamic]Router_Token, err: mem.Allocator_Error) {
	tokens = make([dynamic]Router_Token, 0, 4, allocator) or_return
	run := 0 // Start of the static text not yet written.
	start := 1
	has := len(pattern) > 1
	for has {
		text, next, more := advance_segment(pattern, start)
		seg, _ := parse_segment(text, more)
		if seg.kind != .Static {
			append(&tokens, Router_Token{kind = .Static, text = pattern[run:start], rule = -1}) or_return
			rule := -1
			if len(seg.rule) > 0 {
				rule = rule_index(rules, seg.rule)
				if rule < 0 {
					return tokens, .Invalid_Argument // router_add compiles every rule before the pattern is kept.
				}
			}
			append(&tokens, Router_Token{kind = seg.kind, rule = rule}) or_return
			run = start + len(text)
		}
		start = next
		has = more
	}
	if run < len(pattern) {
		append(&tokens, Router_Token{kind = .Static, text = pattern[run:], rule = -1}) or_return
	}
	return tokens, nil
}
