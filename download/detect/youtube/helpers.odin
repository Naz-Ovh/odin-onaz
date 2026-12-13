package youtube

import "base:runtime"
import "core:strings"

// Small shared helpers. All allocating helpers take an explicit allocator.

clone_str :: proc(s: string, allocator: runtime.Allocator) -> string {
	cloned, _ := strings.clone(s, allocator)
	return cloned
}

parse_u64_str :: proc "contextless" (s: string) -> (value: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u64(c - '0')
		if value > (max(u64) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

parse_u32_str :: proc "contextless" (s: string) -> (value: u32, ok: bool) {
	v, good := parse_u64_str(s)
	if !good || v > u64(max(u32)) {
		return 0, false
	}
	return u32(v), true
}

is_digit_byte :: proc "contextless" (c: byte) -> bool {
	return c >= '0' && c <= '9'
}

is_alpha_byte :: proc "contextless" (c: byte) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

is_word_byte :: proc "contextless" (c: byte) -> bool {
	return is_alpha_byte(c) || is_digit_byte(c) || c == '_'
}

is_js_word_byte :: proc "contextless" (c: byte) -> bool {
	return is_word_byte(c) || c == '$'
}

lower_byte :: proc "contextless" (c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

upper_byte :: proc "contextless" (c: byte) -> byte {
	if c >= 'a' && c <= 'z' {
		return c - ('a' - 'A')
	}
	return c
}

ascii_lower :: proc(s: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		strings.write_byte(&b, lower_byte(s[i]))
	}
	return strings.to_string(b)
}

ascii_upper :: proc(s: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		strings.write_byte(&b, upper_byte(s[i]))
	}
	return strings.to_string(b)
}

write_u64_builder :: proc(b: ^strings.Builder, value: u64) {
	digits: [20]byte
	n := 0
	v := value
	for {
		digits[n] = byte('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(&b^, digits[i])
	}
}

u64_to_string :: proc(value: u64, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	write_u64_builder(&b, value)
	return strings.to_string(b)
}

// format_error renders "base: detail" like the Rust Display impls, or just
// the base text when detail is empty.
format_error :: proc(err: Youtube_Error, detail: string, allocator: runtime.Allocator) -> string {
	base := error_string(err)
	if len(detail) == 0 {
		return clone_str(base, allocator)
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, base)
	strings.write_string(&b, ": ")
	strings.write_string(&b, detail)
	return strings.to_string(b)
}

string_value :: proc "contextless" (present: bool, value: string) -> string {
	if present {
		return value
	}
	return ""
}