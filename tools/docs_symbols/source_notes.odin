// Read imports and line comments from a parsed source file.
package docs_symbols

import "base:runtime"
import "core:odin/ast"
import "core:strings"

// normalize_import_path turns a quoted import path into a package path.
normalize_import_path :: proc(raw: string) -> string {
	text := strings.trim_space(raw)
	if len(text) >= 2 {
		if (text[0] == '"' && text[len(text) - 1] == '"') || (text[0] == '`' && text[len(text) - 1] == '`') {
			text = text[1:len(text) - 1]
		}
	}
	text = strings.trim_prefix(text, "onaz:")
	return strings.trim_space(text)
}

// file_imports collects the imports of one parsed file.
file_imports :: proc(file: ^ast.File, allocator: runtime.Allocator) -> []Import_Info {
	if file == nil {
		return nil
	}
	out: [dynamic]Import_Info
	out.allocator = allocator
	for imp in file.imports {
		alias := ""
		path := normalize_import_path(imp.relpath.text)
		if len(alias) == 0 {
			alias = imp.name.text
		}
		append(&out, Import_Info{alias = clone_text(alias, allocator), path = clone_text(path, allocator)})
	}
	return out[:]
}

// line_comment_after returns the comment on the line of expr or above it.
line_comment_after :: proc(src: string, expr: ^ast.Expr) -> string {
	if expr == nil {
		return ""
	}
	end := expr.end.offset
	if end < 0 || end > len(src) {
		return ""
	}
	line_end := end
	for line_end < len(src) && src[line_end] != '\n' {
		line_end += 1
	}
	rest := src[end:line_end]
	if cut := strings.index(rest, "//"); cut >= 0 {
		tail := strings.trim_space(rest[:cut])
		if len(tail) == 0 || tail == "," {
			return strings.trim_space(rest[cut + 2:])
		}
	}
	rest = strings.trim_left_space(rest)
	if strings.has_prefix(rest, "//") {
		return strings.trim_space(rest[2:])
	}
	pos := expr.pos.offset
	if pos <= 0 || pos > len(src) {
		return ""
	}
	line_start := pos
	for line_start > 0 && src[line_start - 1] != '\n' {
		line_start -= 1
	}
	if len(strings.trim_space(src[line_start:pos])) > 0 {
		return ""
	}
	if line_start == 0 {
		return ""
	}
	prev_end := line_start - 1
	prev_start := prev_end
	for prev_start > 0 && src[prev_start - 1] != '\n' {
		prev_start -= 1
	}
	prev := strings.trim_space(src[prev_start:prev_end])
	if strings.has_prefix(prev, "//") {
		return strings.trim_space(prev[2:])
	}
	return ""
}

// is_ident_char reports whether c can be part of an Odin identifier.
is_ident_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// scan_ident returns the length of the identifier at the start of text.
scan_ident :: proc(text: string) -> int {
	n := 0
	for n < len(text) && is_ident_char(text[n]) {
		n += 1
	}
	return n
}

// text_defines_name reports whether text holds a `name ::` or `name :=` definition.
text_defines_name :: proc(text: string, name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	pos := 0
	for pos < len(text) {
		found := strings.index(text[pos:], name)
		if found < 0 {
			return false
		}
		at := pos + found
		after := at + len(name)
		before_ok := at == 0 || !is_ident_char(text[at - 1])
		j := after
		for j < len(text) && (text[j] == ' ' || text[j] == '\t') {
			j += 1
		}
		if before_ok && j + 1 < len(text) && text[j] == ':' && (text[j + 1] == ':' || text[j + 1] == '=') {
			return true
		}
		pos = after
	}
	return false
}

// alias_ref_parts splits a plain or selector target into prefix and name.
alias_ref_parts :: proc(target: string) -> (prefix: string, name: string, dotted: bool, ok: bool) {
	text := strings.trim_space(target)
	first := scan_ident(text)
	if first == 0 || first >= len(text) {
		return "", text, false, first == len(text) && first > 0
	}
	if text[first] != '.' {
		return "", text, false, false
	}
	second := scan_ident(text[first + 1:])
	if second == 0 || first + 1 + second != len(text) {
		return "", "", true, false
	}
	return text[:first], text[first + 1:], true, true
}
