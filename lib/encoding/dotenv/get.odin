// Document lookup helpers and typed value getters.
package dotenv

import "core:strconv"
import "core:strings"

// get returns the expanded value for key when present.
get :: proc(doc: ^Document, key: string) -> (string, bool) {
	if doc == nil {
		return "", false
	}
	idx, ok := doc.index[key]
	if !ok {
		return "", false
	}
	return doc.entries[idx].value, true
}

// get_or returns the value for key, or fallback when the key is absent.
get_or :: proc(doc: ^Document, key: string, fallback: string) -> string {
	value, ok := get(doc, key)
	if !ok {
		return fallback
	}
	return value
}

// has reports whether key exists in doc.
has :: proc(doc: ^Document, key: string) -> bool {
	_, ok := get(doc, key)
	return ok
}

// entries returns the document entries in insertion order.
entries :: proc(doc: ^Document) -> []Entry {
	if doc == nil {
		return nil
	}
	return doc.entries[:]
}

@(private)
trimmed_value :: proc(doc: ^Document, key: string) -> (string, Value_Error) {
	value, ok := get(doc, key)
	if !ok {
		return "", .Missing
	}
	trimmed := strings.trim_space(value)
	if len(trimmed) == 0 {
		return "", .Invalid
	}
	return trimmed, .None
}

// get_int parses a base-10 signed integer value from key.
get_int :: proc(doc: ^Document, key: string) -> (int, Value_Error) {
	text, verr := trimmed_value(doc, key)
	if verr != .None {
		return 0, verr
	}
	value, ok := strconv.parse_int(text, 10)
	if !ok {
		return 0, .Invalid
	}
	return value, .None
}

// get_u64 parses a base-10 unsigned 64-bit integer value from key.
get_u64 :: proc(doc: ^Document, key: string) -> (u64, Value_Error) {
	text, verr := trimmed_value(doc, key)
	if verr != .None {
		return 0, verr
	}
	value, ok := strconv.parse_u64(text, 10)
	if !ok {
		return 0, .Invalid
	}
	return value, .None
}

// get_f64 parses a floating-point value from key.
get_f64 :: proc(doc: ^Document, key: string) -> (f64, Value_Error) {
	text, verr := trimmed_value(doc, key)
	if verr != .None {
		return 0, verr
	}
	value, ok := strconv.parse_f64(text)
	if !ok {
		return 0, .Invalid
	}
	return value, .None
}

@(private)
equal_fold_ascii :: proc(value: string, lower_target: string) -> bool {
	if len(value) != len(lower_target) {
		return false
	}
	for i := 0; i < len(value); i += 1 {
		c := value[i]
		if c >= 'A' && c <= 'Z' {
			c = c - 'A' + 'a'
		}
		if c != lower_target[i] {
			return false
		}
	}
	return true
}

// get_bool parses true/false/1/0/yes/no/on/off case-insensitively.
get_bool :: proc(doc: ^Document, key: string) -> (bool, Value_Error) {
	text, verr := trimmed_value(doc, key)
	if verr != .None {
		return false, verr
	}
	if equal_fold_ascii(text, "true") || equal_fold_ascii(text, "yes") ||
	   equal_fold_ascii(text, "on") || text == "1" {
		return true, .None
	}
	if equal_fold_ascii(text, "false") || equal_fold_ascii(text, "no") ||
	   equal_fold_ascii(text, "off") || text == "0" {
		return false, .None
	}
	return false, .Invalid
}
