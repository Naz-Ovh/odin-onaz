package youtube

import "base:runtime"
import "core:strings"

// Query-string edits on URL text that leave every other parameter
// byte-for-byte as it was (googlevideo URLs are signed over their
// parameters). Port of crates/fdm-youtube/src/urlq.rs.

url_split :: proc "contextless" (url: string) -> (base: string, query: string, has_query: bool, fragment: string) {
	rest := url
	if hash := strings.index_byte(rest, '#'); hash >= 0 {
		fragment = rest[hash:]
		rest = rest[:hash]
	}
	if q := strings.index_byte(rest, '?'); q >= 0 {
		return rest[:q], rest[q + 1:], true, fragment
	}
	return rest, "", false, fragment
}

hex_value :: proc "contextless" (c: byte) -> (value: byte, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	case:
		return 0, false
	}
}

form_decode :: proc(raw: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	i := 0
	for i < len(raw) {
		c := raw[i]
		if c == '+' {
			strings.write_byte(&b, ' ')
			i += 1
		} else if c == '%' && i + 2 < len(raw) {
			hi, hi_ok := hex_value(raw[i + 1])
			lo, lo_ok := hex_value(raw[i + 2])
			if hi_ok && lo_ok {
				strings.write_byte(&b, hi * 16 + lo)
				i += 3
			} else {
				strings.write_byte(&b, c)
				i += 1
			}
		} else {
			strings.write_byte(&b, c)
			i += 1
		}
	}
	return strings.to_string(b)
}

form_encode :: proc(value: string, allocator: runtime.Allocator) -> string {
	hex := "0123456789ABCDEF"
	b := strings.builder_make(allocator)
	for i in 0 ..< len(value) {
		c := value[i]
		if is_alpha_byte(c) || is_digit_byte(c) || c == '*' || c == '-' || c == '.' || c == '_' {
			strings.write_byte(&b, c)
		} else if c == ' ' {
			strings.write_byte(&b, '+')
		} else {
			strings.write_byte(&b, '%')
			strings.write_byte(&b, hex[c >> 4])
			strings.write_byte(&b, hex[c & 15])
		}
	}
	return strings.to_string(b)
}

part_key :: proc "contextless" (part: string) -> string {
	if eq := strings.index_byte(part, '='); eq >= 0 {
		return part[:eq]
	}
	return part
}

part_value :: proc "contextless" (part: string) -> string {
	if eq := strings.index_byte(part, '='); eq >= 0 {
		return part[eq + 1:]
	}
	return ""
}

// urlq_get returns the decoded value of the first name parameter.
urlq_get :: proc(url: string, name: string, allocator: runtime.Allocator) -> (string, bool) {
	_, query, has_query, _ := url_split(url)
	if !has_query {
		return "", false
	}
	start := 0
	for start <= len(query) {
		end := len(query)
		if rel := strings.index_byte(query[start:], '&'); rel >= 0 {
			end = start + rel
		}
		part := query[start:end]
		if part_key(part) == name {
			return form_decode(part_value(part), allocator), true
		}
		if rel := strings.index_byte(query[start:], '&'); rel < 0 {
			break
		}
		start = end + 1
	}
	return "", false
}

// urlq_has reports whether name appears in the query.
urlq_has :: proc "contextless" (url: string, name: string) -> bool {
	_, query, has_query, _ := url_split(url)
	if !has_query {
		return false
	}
	start := 0
	for start <= len(query) {
		end := len(query)
		if rel := strings.index_byte(query[start:], '&'); rel >= 0 {
			end = start + rel
		}
		if part_key(query[start:end]) == name {
			return true
		}
		if rel := strings.index_byte(query[start:], '&'); rel < 0 {
			break
		}
		start = end + 1
	}
	return false
}

join_parts :: proc(parts: []string, base: string, fragment: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, base)
	if len(parts) > 0 {
		strings.write_byte(&b, '?')
		for part, i in parts {
			if i > 0 {
				strings.write_byte(&b, '&')
			}
			strings.write_string(&b, part)
		}
	}
	strings.write_string(&b, fragment)
	return strings.to_string(b)
}

// urlq_set sets name (replacing the first in place, or appending).
urlq_set :: proc(url: string, name: string, value: string, allocator: runtime.Allocator) -> string {
	base, query, has_query, fragment := url_split(url)
	pair_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&pair_b, name)
	strings.write_byte(&pair_b, '=')
	strings.write_string(&pair_b, form_encode(value, context.temp_allocator))
	pair := strings.to_string(pair_b)
	parts := make([dynamic]string, 0, context.temp_allocator)
	done := false
	if has_query {
		start := 0
		for start <= len(query) {
			end := len(query)
			if rel := strings.index_byte(query[start:], '&'); rel >= 0 {
				end = start + rel
			}
			part := query[start:end]
			if len(part) > 0 {
				if part_key(part) == name {
					if !done {
						append(&parts, pair)
						done = true
					}
				} else {
					append(&parts, part)
				}
			}
			if rel := strings.index_byte(query[start:], '&'); rel < 0 {
				break
			}
			start = end + 1
		}
	}
	if !done {
		append(&parts, pair)
	}
	return join_parts(parts[:], base, fragment, allocator)
}

// urlq_remove removes every parameter named in names.
urlq_remove :: proc(url: string, names: []string, allocator: runtime.Allocator) -> string {
	base, query, has_query, fragment := url_split(url)
	if !has_query {
		return clone_str(url, allocator)
	}
	parts := make([dynamic]string, 0, context.temp_allocator)
	start := 0
	for start <= len(query) {
		end := len(query)
		if rel := strings.index_byte(query[start:], '&'); rel >= 0 {
			end = start + rel
		}
		part := query[start:end]
		if len(part) > 0 {
			skip := false
			for name in names {
				if part_key(part) == name {
					skip = true
				}
			}
			if !skip {
				append(&parts, part)
			}
		}
		if rel := strings.index_byte(query[start:], '&'); rel < 0 {
			break
		}
		start = end + 1
	}
	return join_parts(parts[:], base, fragment, allocator)
}

// urlq_pairs returns decoded key=value pairs of a form-encoded string.
urlq_pairs :: proc(form: string, allocator: runtime.Allocator) -> [][2]string {
	pairs := make([dynamic][2]string, 0, allocator)
	start := 0
	for start <= len(form) {
		end := len(form)
		if rel := strings.index_byte(form[start:], '&'); rel >= 0 {
			end = start + rel
		}
		part := form[start:end]
		if len(part) > 0 {
			append(&pairs, [2]string {
				form_decode(part_key(part), allocator),
				form_decode(part_value(part), allocator),
			})
		}
		if rel := strings.index_byte(form[start:], '&'); rel < 0 {
			break
		}
		start = end + 1
	}
	return pairs[:]
}