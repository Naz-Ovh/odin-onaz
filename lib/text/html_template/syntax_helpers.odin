// Parser helpers: source locations, identifiers and small appends.
package html_template

import "base:runtime"

// error_at builds an error with a one-based line and column for pos.
@(private)
error_at :: proc(tmpl, src: string, pos: int, kind: Error_Kind, detail: string) -> Error {
	line := 1
	col := 1
	limit := pos
	if limit < 0 {
		limit = 0
	}
	if limit > len(src) {
		limit = len(src)
	}
	for i in 0 ..< limit {
		if src[i] == '\n' {
			line += 1
			col = 1
		} else {
			col += 1
		}
	}
	return Error{kind = kind, template = tmpl, line = line, column = col, detail = detail}
}

@(private)
fail :: proc(p: ^Parser, kind: Error_Kind, pos: int, detail: string) {
	if p.failed {
		return
	}
	p.failed = true
	p.err = error_at(p.tmpl_name, p.src, pos, kind, detail)
}

@(private)
is_space :: #force_inline proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'
}

@(private)
trim_ascii :: proc(s: string) -> string {
	i := 0
	for i < len(s) && is_space(s[i]) {
		i += 1
	}
	j := len(s)
	for j > i && is_space(s[j - 1]) {
		j -= 1
	}
	return s[i:j]
}

@(private)
is_ident_start :: #force_inline proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
}

@(private)
is_ident_char :: #force_inline proc(c: u8) -> bool {
	return is_ident_start(c) || (c >= '0' && c <= '9')
}

@(private)
is_identifier :: proc(s: string) -> bool {
	if len(s) == 0 || !is_ident_start(s[0]) {
		return false
	}
	b := transmute([]u8)s
	for c in b[1:] {
		if !is_ident_char(c) {
			return false
		}
	}
	return true
}

@(private)
is_valid_path :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	start := 0
	for i in 0 ..= len(s) {
		if i == len(s) || s[i] == '.' {
			if !is_identifier(s[start:i]) {
				return false
			}
			start = i + 1
		}
	}
	return true
}

@(private)
is_valid_condition :: proc(s: string) -> bool {
	rest := trim_ascii(s)
	for len(rest) > 0 && rest[0] == '!' {
		rest = trim_ascii(rest[1:])
	}
	return is_valid_path(rest)
}

@(private)
find_substr :: proc(s: string, needle: string, start: int) -> int {
	if len(needle) == 0 {
		return start
	}
	i := start
	if i < 0 {
		i = 0
	}
	last := len(s) - len(needle)
	for i <= last {
		if s[i] == needle[0] && s[i:i + len(needle)] == needle {
			return i
		}
		i += 1
	}
	return -1
}

@(private)
is_valid_name :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for c in transmute([]u8)s {
		if !is_ident_char(c) && c != '-' {
			return false
		}
	}
	return true
}

@(private)
parse_each_header :: proc(rest: string, tag_pos: int, p: ^Parser) -> (expr, item, index: string, ok: bool) {
	s := trim_ascii(rest)
	if len(s) == 0 {
		fail(p, .Syntax, tag_pos, "each expects a path and a name")
		return "", "", "", false
	}
	i := 0
	for i < len(s) && !is_space(s[i]) {
		i += 1
	}
	expr = s[:i]
	if !is_valid_path(expr) {
		fail(p, .Syntax, tag_pos, "invalid each path")
		return "", "", "", false
	}
	for i < len(s) && is_space(s[i]) {
		i += 1
	}
	j := i
	for j < len(s) && !is_space(s[j]) {
		j += 1
	}
	if s[i:j] != "as" {
		fail(p, .Syntax, tag_pos, "each expects 'as'")
		return "", "", "", false
	}
	i = j
	for i < len(s) && is_space(s[i]) {
		i += 1
	}
	j = i
	for j < len(s) && is_ident_char(s[j]) {
		j += 1
	}
	item = s[i:j]
	if !is_identifier(item) {
		fail(p, .Syntax, tag_pos, "each expects an item name")
		return "", "", "", false
	}
	i = j
	for i < len(s) && is_space(s[i]) {
		i += 1
	}
	if i < len(s) && s[i] == ',' {
		i += 1
		for i < len(s) && is_space(s[i]) {
			i += 1
		}
		j = i
		for j < len(s) && is_ident_char(s[j]) {
			j += 1
		}
		index = s[i:j]
		if !is_identifier(index) {
			fail(p, .Syntax, tag_pos, "each expects an index name")
			return "", "", "", false
		}
		i = j
	}
	for i < len(s) && is_space(s[i]) {
		i += 1
	}
	if i != len(s) {
		fail(p, .Syntax, tag_pos, "unexpected text after each header")
		return "", "", "", false
	}
	return expr, item, index, true
}

@(private)
append_node :: proc(p: ^Parser, list: ^[dynamic]Node, n: Node) -> bool {
	_, aerr := runtime.non_zero_append(list, n)
	if aerr != nil {
		fail(p, .Out_Of_Memory, p.pos, "out of memory")
		return false
	}
	return true
}

@(private)
append_branch :: proc(p: ^Parser, list: ^[dynamic]If_Branch, b: If_Branch) -> bool {
	_, aerr := runtime.non_zero_append(list, b)
	if aerr != nil {
		fail(p, .Out_Of_Memory, p.pos, "out of memory")
		return false
	}
	return true
}
