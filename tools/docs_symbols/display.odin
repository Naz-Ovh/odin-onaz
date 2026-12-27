// Display helpers: internal checks, long values and struct field cuts.
package docs_symbols

import "base:runtime"
import "core:fmt"
import "core:strings"

// is_internal_symbol reports whether sym is internal by list, name or comment.
is_internal_symbol :: proc(pkg: ^Package_Symbols, sym: ^Symbol) -> bool {
	if sym == nil {
		return false
	}
	if len(sym.name) > 0 && sym.name[0] == '_' {
		return true
	}
	group_id := sym.group
	if len(group_id) == 0 {
		group_id = "main"
	}
	if group_id == "internal" {
		return true
	}
	if pkg != nil {
		for name in pkg.internal {
			if name == sym.name {
				return true
			}
		}
	}
	note := effective_comment(sym)
	if note.internal_marker {
		return true
	}
	if strings.has_prefix(note.does, "Internal:") {
		return true
	}
	return false
}

@(private)
is_internal_field_name :: proc(name: string) -> bool {
	return len(name) > 0 && name[0] == '_'
}

// count_internal_fields returns how many struct fields start with an underscore.
count_internal_fields :: proc(fields: []Field_Info) -> int {
	count := 0
	for field in fields {
		if is_internal_field_name(field.name) {
			count += 1
		}
	}
	return count
}

// truncate_long_signature cuts a long constant or variable value after three lines.
truncate_long_signature :: proc(sig: string, alloc: runtime.Allocator) -> string {
	if len(sig) == 0 {
		return sig
	}
	line_count := 1
	for i in 0 ..< len(sig) {
		if sig[i] == '\n' {
			line_count += 1
		}
	}
	if line_count <= 14 && len(sig) <= 600 {
		return sig
	}
	if line_count <= 3 {
		return sig
	}
	pos := 0
	for _ in 0 ..< 3 {
		cut := strings.index_byte(sig[pos:], '\n')
		if cut < 0 {
			return sig
		}
		pos += cut + 1
	}
	kept := sig[:pos - 1]
	remaining := line_count - 3
	b: strings.Builder
	strings.builder_init(&b, alloc)
	strings.write_string(&b, kept)
	fmt.sbprintf(&b, "\n... // %d more lines", remaining)
	return strings.to_string(b)
}

@(private)
is_internal_field_line :: proc(trimmed: string) -> bool {
	if len(trimmed) < 2 || trimmed[0] != '_' {
		return false
	}
	i := 1
	for i < len(trimmed) && is_ident_char(trimmed[i]) {
		i += 1
	}
	for i < len(trimmed) && (trimmed[i] == ' ' || trimmed[i] == '\t') {
		i += 1
	}
	return i < len(trimmed) && trimmed[i] == ':'
}

@(private)
join_display_lines :: proc(lines: []string, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	for line, idx in lines {
		if idx > 0 {
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, line)
	}
	return strings.to_string(b)
}

@(private)
display_single_line_struct :: proc(sig: string, fields: []Field_Info, count: int, alloc: runtime.Allocator) -> string {
	result := sig
	for field in fields {
		if !is_internal_field_name(field.name) {
			continue
		}
		start := strings.index(result, field.name)
		if start < 0 {
			continue
		}
		colon := start + len(field.name)
		for colon < len(result) && (result[colon] == ' ' || result[colon] == '\t') {
			colon += 1
		}
		if colon >= len(result) || result[colon] != ':' {
			continue
		}
		end := colon + 1
		for end < len(result) && result[end] != ',' && result[end] != '}' {
			end += 1
		}
		if end < len(result) && result[end] == ',' {
			end += 1
		}
		b: strings.Builder
		strings.builder_init(&b, alloc)
		strings.write_string(&b, result[:start])
		strings.write_string(&b, result[end:])
		result = strings.to_string(b)
	}
	cut := strings.last_index_byte(result, '}')
	if cut < 0 {
		b: strings.Builder
		strings.builder_init(&b, alloc)
		strings.write_string(&b, result)
		fmt.sbprintf(&b, "\n\t// + %d internal fields", count)
		return strings.to_string(b)
	}
	prefix := strings.trim_space(result[:cut])
	b: strings.Builder
	strings.builder_init(&b, alloc)
	strings.write_string(&b, prefix)
	fmt.sbprintf(&b, "\n\t// + %d internal fields\n}", count)
	return strings.to_string(b)
}

// display_signature returns sig with internal struct fields cut and marked.
display_signature :: proc(sig: string, fields: []Field_Info, alloc: runtime.Allocator) -> string {
	count := count_internal_fields(fields)
	if count == 0 || len(sig) == 0 {
		return sig
	}
	if !strings.contains(sig, "\n") {
		return display_single_line_struct(sig, fields, count, alloc)
	}
	lines, _ := strings.split_lines(sig, alloc)
	defer delete(lines, alloc)
	kept: [dynamic]string
	kept.allocator = alloc
	defer delete(kept)
	for line in lines {
		if is_internal_field_line(strings.trim_left_space(line)) {
			continue
		}
		append(&kept, line)
	}
	for len(kept) > 0 && len(strings.trim_space(kept[len(kept) - 1])) == 0 {
		pop(&kept)
	}
	if len(kept) == 0 {
		return sig
	}
	marker := fmt.aprintf("\t// + %d internal fields", count, allocator = alloc)
	out_lines: [dynamic]string
	out_lines.allocator = alloc
	defer delete(out_lines)
	closing := -1
	for line, idx in kept {
		if strings.trim_space(line) == "}" {
			closing = idx
		}
	}
	if closing >= 0 {
		for line, idx in kept {
			if idx == closing {
				append(&out_lines, marker)
			}
			append(&out_lines, line)
		}
		return join_display_lines(out_lines[:], alloc)
	}
	last := kept[len(kept) - 1]
	if cut := strings.last_index_byte(last, '}'); cut >= 0 {
		prefix := strings.trim_space(last[:cut])
		if len(prefix) > 0 {
			kept[len(kept) - 1] = prefix
		} else {
			pop(&kept)
		}
	}
	for line in kept {
		append(&out_lines, line)
	}
	append(&out_lines, marker)
	append(&out_lines, "}")
	return join_display_lines(out_lines[:], alloc)
}
