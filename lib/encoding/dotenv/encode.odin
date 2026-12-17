// Canonical .env serializer for parsed documents.
package dotenv

import "base:runtime"
import "core:strings"

@(private)
HEX_DIGITS :: "0123456789abcdef"

@(private)
value_needs_quote :: proc(value: string) -> bool {
	for i := 0; i < len(value); i += 1 {
		c := value[i]
		if c <= 0x20 || c == 0x7F || c == '$' || c == '#' || c == '"' ||
		   c == '\'' || c == '`' || c == '\\' {
			return true
		}
	}
	return false
}

@(private)
write_escaped_value :: proc(sb: ^strings.Builder, value: string) {
	hex := HEX_DIGITS
	for i := 0; i < len(value); i += 1 {
		c := value[i]
		switch c {
		case '\\': strings.write_string(sb, `\\`)
		case '"': strings.write_string(sb, `\"`)
		case '$': strings.write_string(sb, `\$`)
		case '\n': strings.write_string(sb, `\n`)
		case '\r': strings.write_string(sb, `\r`)
		case '\t': strings.write_string(sb, `\t`)
		case '\b': strings.write_string(sb, `\b`)
		case '\f': strings.write_string(sb, `\f`)
		case '\v': strings.write_string(sb, `\v`)
		case:
			if c < 0x20 || c == 0x7F {
				strings.write_string(sb, `\u00`)
				strings.write_byte(sb, hex[(c >> 4) & 0x0F])
				strings.write_byte(sb, hex[c & 0x0F])
			} else {
				strings.write_byte(sb, c)
			}
		}
	}
}

// encode emits a canonical .env document that round-trips through parse_string.
@(require_results)
encode :: proc(doc: ^Document, allocator := context.allocator) -> (out: string, err: runtime.Allocator_Error) {
	if doc == nil || len(doc.entries) == 0 {
		return "", nil
	}
	sb: strings.Builder
	strings.builder_init(&sb, allocator)
	defer strings.builder_destroy(&sb)
	for entry in doc.entries {
		strings.write_string(&sb, entry.key)
		strings.write_byte(&sb, '=')
		if value_needs_quote(entry.value) {
			strings.write_byte(&sb, '"')
			write_escaped_value(&sb, entry.value)
			strings.write_byte(&sb, '"')
		} else {
			strings.write_string(&sb, entry.value)
		}
		strings.write_byte(&sb, '\n')
	}
	out, err = strings.clone(strings.to_string(sb), allocator)
	return out, err
}
