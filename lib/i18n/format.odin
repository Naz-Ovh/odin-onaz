// {name} placeholder formatting into a caller-supplied buffer.
//
// Zero allocations: the result is a slice of the caller's buffer
// and the scan reads the template and parameters in place.
// "{{" and "}}" are escapes for a literal brace (so "{{size}}"
// prints "{size}" verbatim); a lone or malformed brace is kept
// literal. A placeholder whose name has no parameter is left
// literal ("{name}") and is not an error. When the buffer fills
// up mid-expansion the text written so far (the whole buffer) is
// returned with ok = false; callers that need the full text
// retry with a larger buffer. Placeholder names are
// [A-Za-z0-9_]+; anything else inside braces stays literal.
package onaz_i18n

// Placeholder is one named substitution value for format_into.
Placeholder :: struct {
	name:  string,
	value: string,
}

// Format_Writer carries the output cursor of one format_into run.
Format_Writer :: struct {
	dst:      []u8,
	pos:      int,
	overflow: bool,
}

// format_write_byte appends one byte, or sticks the overflow
// flag once the buffer is full.
format_write_byte :: proc(writer: ^Format_Writer, c: u8) {
	if writer.pos >= len(writer.dst) {
		writer.overflow = true
		return
	}
	writer.dst[writer.pos] = c
	writer.pos += 1
}

// format_write_string appends every byte of s until overflow.
format_write_string :: proc(writer: ^Format_Writer, s: string) {
	for i in 0 ..< len(s) {
		format_write_byte(writer, s[i])
		if writer.overflow {
			return
		}
	}
}

// lookup_placeholder returns the first parameter named name.
lookup_placeholder :: proc(params: []Placeholder, name: string) -> (string, bool) {
	for param in params {
		if param.name == name {
			return param.value, true
		}
	}
	return "", false
}

// placeholder_name_byte reports whether c may appear in a
// placeholder name: letters, digits and underscore.
placeholder_name_byte :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// format_into expands template into dst and returns the written
// prefix of dst plus whether the whole expansion fitted. See the
// file comment for escapes, missing names and overflow.
@(require_results)
format_into :: proc(dst: []u8, template: string, params: []Placeholder) -> (string, bool) {
	writer := Format_Writer{dst = dst}
	i := 0
	for i < len(template) && !writer.overflow {
		c := template[i]
		if c == '{' && i + 1 < len(template) && template[i + 1] == '{' {
			format_write_byte(&writer, '{')
			i += 2
			continue
		}
		if c == '}' && i + 1 < len(template) && template[i + 1] == '}' {
			format_write_byte(&writer, '}')
			i += 2
			continue
		}
		if c == '{' {
			j := i + 1
			for j < len(template) && placeholder_name_byte(template[j]) {
				j += 1
			}
			if j > i + 1 && j < len(template) && template[j] == '}' {
				if value, found := lookup_placeholder(params, template[i + 1:j]); found {
					format_write_string(&writer, value)
				} else {
					format_write_string(&writer, template[i:j + 1])
				}
				i = j + 1
				continue
			}
			format_write_byte(&writer, '{')
			i += 1
			continue
		}
		format_write_byte(&writer, c)
		i += 1
	}
	if writer.overflow {
		return string(writer.dst), false
	}
	return string(writer.dst[:writer.pos]), true
}

// format_catalog_into formats the chain text of (lang, key) into
// dst, with the same semantics as format_into.
@(require_results)
format_catalog_into :: proc(dst: []u8, catalog: Catalog, lang: int, key: int, params: []Placeholder) -> (string, bool) {
	return format_in_chain_into(dst, catalog, chain_for_lang(catalog, lang), key, params)
}

// format_in_chain_into formats the chain text of key into dst
// for callers that resolved their chain once at selection time.
@(require_results)
format_in_chain_into :: proc(dst: []u8, catalog: Catalog, chain: Lang_Chain, key: int, params: []Placeholder) -> (string, bool) {
	return format_into(dst, get_in_chain(catalog, chain, key), params)
}
