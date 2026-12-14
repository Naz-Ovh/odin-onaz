// Pure-Odin UTF-8 codec, YAML 1.2 Chapter 5 character predicates, and Chapter 5.7
// escape parser/writer ported from cyaml's cyaml_utf8.c.
package yaml

import "core:strings"

CP_INVALID :: rune(-1)
CP_BOM :: rune(0xFEFF)
CP_NEL :: rune(0x85)
CP_NBSP :: rune(0xA0)
CP_LS :: rune(0x2028)
CP_PS :: rune(0x2029)

@(private, rodata)
UTF8_WIDTH_TABLE := [32]i8{
	1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1,
	0, 0, 0, 0, 0, 0, 0, 0,
	2, 2, 2, 2, 3, 3, 4, 0,
}

// utf8_char_len returns expected byte width (1..4) for lead byte c, or 0 if invalid.
@(require_results)
utf8_char_len :: proc(c: u8) -> int {
	return int(UTF8_WIDTH_TABLE[c >> 3])
}

// utf8_decode decodes one UTF-8 codepoint from s, returning bytes consumed (0 on error).
@(require_results)
utf8_decode :: proc(s: string) -> (cp: rune, consumed: int) {
	if len(s) == 0 {
		return CP_INVALID, 0
	}
	a := s[0]
	if a < 0x80 {
		return rune(a), 1
	}
	width := int(UTF8_WIDTH_TABLE[a >> 3])
	if width == 0 || width > len(s) {
		return CP_INVALID, 0
	}
	code: u32
	switch width {
	case 2:
		b := s[1]
		if (b & 0xC0) != 0x80 {
			return CP_INVALID, 0
		}
		code = (u32(a & 0x1F) << 6) | u32(b & 0x3F)
		if code < 0x80 {
			return CP_INVALID, 0
		}
	case 3:
		b, c := s[1], s[2]
		if (b & 0xC0) != 0x80 || (c & 0xC0) != 0x80 {
			return CP_INVALID, 0
		}
		code = (u32(a & 0x0F) << 12) | (u32(b & 0x3F) << 6) | u32(c & 0x3F)
		if code < 0x800 || (code >= 0xD800 && code <= 0xDFFF) {
			return CP_INVALID, 0
		}
	case 4:
		b, c, d := s[1], s[2], s[3]
		if (b & 0xC0) != 0x80 || (c & 0xC0) != 0x80 || (d & 0xC0) != 0x80 {
			return CP_INVALID, 0
		}
		code = (u32(a & 0x07) << 18) | (u32(b & 0x3F) << 12) | (u32(c & 0x3F) << 6) | u32(d & 0x3F)
		if code < 0x10000 || code > 0x10FFFF {
			return CP_INVALID, 0
		}
	case:
		return CP_INVALID, 0
	}
	return rune(code), width
}

// utf8_encode writes one Unicode scalar value as UTF-8 into dst[0..4].
@(require_results)
utf8_encode :: proc(cp: rune, dst: []u8) -> int {
	c := i32(cp)
	if len(dst) < 4 || c < 0 || (c >= 0xD800 && c <= 0xDFFF) || c > 0x10FFFF {
		return 0
	}
	if c < 0x80 {
		dst[0] = u8(c)
		return 1
	}
	if c < 0x800 {
		dst[0] = u8((c >> 6) | 0xC0)
		dst[1] = u8((c & 0x3F) | 0x80)
		return 2
	}
	if c < 0x10000 {
		dst[0] = u8((c >> 12) | 0xE0)
		dst[1] = u8(((c >> 6) & 0x3F) | 0x80)
		dst[2] = u8((c & 0x3F) | 0x80)
		return 3
	}
	dst[0] = u8((c >> 18) | 0xF0)
	dst[1] = u8(((c >> 12) & 0x3F) | 0x80)
	dst[2] = u8(((c >> 6) & 0x3F) | 0x80)
	dst[3] = u8((c & 0x3F) | 0x80)
	return 4
}

// utf8_valid reports whether s consists purely of valid UTF-8 codepoints.
@(require_results)
utf8_valid :: proc(s: string) -> bool {
	pos := 0
	for pos < len(s) {
		cp, n := utf8_decode(s[pos:])
		if n <= 0 || cp == CP_INVALID {
			return false
		}
		pos += n
	}
	return true
}

write_utf8_rune :: proc(b: ^strings.Builder, cp: rune) {
	buf: [4]u8
	n := utf8_encode(cp, buf[:])
	if n > 0 {
		strings.write_bytes(b, buf[:n])
	}
}

@(require_results)
is_valid_ascii_nb :: proc(c: u8) -> bool {
	return (c >= 0x20 && c <= 0x7E) || c == '\t'
}

@(require_results)
is_ascii :: proc(c: u8) -> bool {
	return c < 0x80
}

@(require_results)
is_break :: proc(c: u8) -> bool {
	return c == '\n' || c == '\r'
}

@(require_results)
is_white :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t'
}

@(require_results)
is_blank :: proc(c: u8) -> bool {
	return is_white(c) || is_break(c)
}

@(require_results)
is_blankz :: proc(c: u8) -> bool {
	return is_blank(c) || c == 0
}

@(require_results)
is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(require_results)
is_hex :: proc(c: u8) -> bool {
	return is_digit(c) || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f')
}

@(require_results)
hex_value :: proc(c: u8) -> int {
	if c >= '0' && c <= '9' {
		return int(c - '0')
	}
	if c >= 'A' && c <= 'F' {
		return int(c - 'A' + 10)
	}
	if c >= 'a' && c <= 'f' {
		return int(c - 'a' + 10)
	}
	return -1
}

@(require_results)
is_alpha :: proc(c: u8) -> bool {
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
}

@(require_results)
is_word :: proc(c: u8) -> bool {
	return is_digit(c) || is_alpha(c) || c == '-'
}

@(require_results)
is_indicator :: proc(c: u8) -> bool {
	switch c {
	case '-', '?', ':', ',', '[', ']', '{', '}', '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`':
		return true
	}
	return false
}

@(require_results)
is_flow :: proc(c: u8) -> bool {
	return c == ',' || c == '[' || c == ']' || c == '{' || c == '}'
}

@(require_results)
ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(require_results)
ascii_ieq :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if ascii_lower(a[i]) != ascii_lower(b[i]) {
			return false
		}
	}
	return true
}

// is_printable checks YAML 1.2 [5.1] c-printable (Rule 001).
@(require_results)
is_printable :: proc(cp: rune) -> bool {
	c := i32(cp)
	if c == 0x09 || c == 0x0A || c == 0x0D {
		return true
	}
	if c >= 0x20 && c <= 0x7E {
		return true
	}
	if c == 0x85 {
		return true
	}
	if c >= 0xA0 && c <= 0xD7FF {
		return true
	}
	if c >= 0xE000 && c <= 0xFFFD {
		return true
	}
	if c >= 0x10000 && c <= 0x10FFFF {
		return true
	}
	return false
}

// is_json_char checks YAML 1.2 [5.1] nb-json (Rule 002).
@(require_results)
is_json_char :: proc(cp: rune) -> bool {
	c := i32(cp)
	return c == 0x09 || (c >= 0x20 && c <= 0x10FFFF)
}

// is_nb_char checks YAML 1.2 [5.4] nb-char (Rule 027).
@(require_results)
is_nb_char :: proc(cp: rune) -> bool {
	if !is_printable(cp) {
		return false
	}
	if cp == '\n' || cp == '\r' || cp == CP_BOM {
		return false
	}
	return true
}

// is_uri_char checks YAML 1.2 [5.7] ns-uri-char (Rule 039).
@(require_results)
is_uri_char :: proc(cp: rune) -> bool {
	if cp <= 0x7F && is_word(u8(cp)) {
		return true
	}
	switch cp {
	case '#', ';', '/', '?', ':', '@', '&', '=', '+', '$', ',', '_', '.', '!', '~', '*', '\'', '(', ')', '[', ']', '%':
		return true
	}
	return false
}

// is_tag_char checks YAML 1.2 [5.7] ns-tag-char (Rule 040).
@(require_results)
is_tag_char :: proc(cp: rune) -> bool {
	if !is_uri_char(cp) {
		return false
	}
	if cp == '!' || cp == ',' || cp == '[' || cp == ']' || cp == '{' || cp == '}' {
		return false
	}
	return true
}

@(private, require_results)
parse_hex_escape :: proc(s: string, digits: int) -> (cp: rune, consumed: int) {
	if len(s) < 1 + digits {
		return CP_INVALID, 0
	}
	val: u32
	for i in 1 ..= digits {
		hv := hex_value(s[i])
		if hv < 0 {
			return CP_INVALID, 0
		}
		val = (val << 4) | u32(hv)
	}
	if (val >= 0xD800 && val <= 0xDFFF) || val > 0x10FFFF {
		return CP_INVALID, 0
	}
	return rune(val), 1 + digits
}

// parse_escape decodes one YAML 1.2 [5.7] escape sequence starting after '\'.
@(require_results)
parse_escape :: proc(s: string) -> (cp: rune, consumed: int) {
	if len(s) == 0 {
		return CP_INVALID, 0
	}
	switch s[0] {
	case '0':
		return rune(0x00), 1
	case 'a':
		return rune(0x07), 1
	case 'b':
		return rune(0x08), 1
	case 't', '\t':
		return rune(0x09), 1
	case 'n':
		return rune(0x0A), 1
	case 'v':
		return rune(0x0B), 1
	case 'f':
		return rune(0x0C), 1
	case 'r':
		return rune(0x0D), 1
	case 'e':
		return rune(0x1B), 1
	case ' ':
		return rune(0x20), 1
	case '"':
		return rune(0x22), 1
	case '/':
		return rune(0x2F), 1
	case '\\':
		return rune(0x5C), 1
	case 'N':
		return rune(0x85), 1
	case '_':
		return rune(0xA0), 1
	case 'L':
		return rune(0x2028), 1
	case 'P':
		return rune(0x2029), 1
	case 'x':
		return parse_hex_escape(s, 2)
	case 'u':
		return parse_hex_escape(s, 4)
	case 'U':
		return parse_hex_escape(s, 8)
	}
	return CP_INVALID, 0
}

// write_escape writes a YAML escape sequence for cp to b if escaping is needed.
write_escape :: proc(b: ^strings.Builder, cp: rune) -> bool {
	c := i32(cp)
	simple := ""
	switch c {
	case 0x00:
		simple = `\0`
	case 0x07:
		simple = `\a`
	case 0x08:
		simple = `\b`
	case 0x09:
		simple = `\t`
	case 0x0A:
		simple = `\n`
	case 0x0B:
		simple = `\v`
	case 0x0C:
		simple = `\f`
	case 0x0D:
		simple = `\r`
	case 0x1B:
		simple = `\e`
	case 0x22:
		simple = `\"`
	case 0x5C:
		simple = `\\`
	case 0x85:
		simple = `\N`
	case 0xA0:
		simple = `\_`
	case 0x2028:
		simple = `\L`
	case 0x2029:
		simple = `\P`
	}
	if len(simple) > 0 {
		strings.write_string(b, simple)
		return true
	}
	if !is_printable(cp) || c < 0x20 {
		hex := "0123456789ABCDEF"
		if c <= 0xFF {
			buf := [4]u8{'\\', 'x', hex[(c >> 4) & 0xF], hex[c & 0xF]}
			strings.write_bytes(b, buf[:])
			return true
		}
		write_unicode_escape(b, cp)
		return true
	}
	return false
}

@(private)
write_unicode_escape :: proc(b: ^strings.Builder, cp: rune) {
	hex := "0123456789ABCDEF"
	c := u32(cp)
	if c <= 0xFFFF {
		buf := [6]u8{'\\', 'u', hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF], hex[(c >> 4) & 0xF], hex[c & 0xF]}
		strings.write_bytes(b, buf[:])
		return
	}
	buf := [10]u8{
		'\\', 'U',
		hex[(c >> 28) & 0xF], hex[(c >> 24) & 0xF],
		hex[(c >> 20) & 0xF], hex[(c >> 16) & 0xF],
		hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF],
		hex[(c >> 4) & 0xF], hex[c & 0xF],
	}
	strings.write_bytes(b, buf[:])
}
