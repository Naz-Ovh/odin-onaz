package filedialog

// file:// URI <-> path and UTF-8 -> UTF-16 conversions shared
// by the portal backend (URIs) and the Windows backend
// (UTF-16). Pure and portable, so both are unit tested on
// every OS.

import "base:runtime"
import "core:strings"
import "core:unicode/utf16"
import "core:unicode/utf8"

// file_uri_to_path decodes a file:// URI to a filesystem
// path. Only the empty host and localhost are accepted;
// percent-decoding is byte-wise UTF-8 (invalid escapes make
// the URI invalid). The returned string is owned.
@(require_results)
file_uri_to_path :: proc(uri: string, allocator := context.allocator) -> (string, bool) {
	rest, ok := strip_file_scheme(uri)
	if !ok {
		return "", false
	}
	path := rest
	if strings.has_prefix(rest, "//") {
		after := rest[2:]
		slash := strings.index_byte(after, '/')
		if slash < 0 {
			return "", false
		}
		host := after[:slash]
		if len(host) > 0 && !strings.equal_fold(host, "localhost") {
			return "", false
		}
		path = after[slash:]
	}
	return percent_decode_path(path, allocator)
}

strip_file_scheme :: proc (uri: string) -> (string, bool) {
	if len(uri) < 5 {
		return "", false
	}
	if !strings.equal_fold(uri[:5], "file:") {
		return "", false
	}
	return uri[5:], true
}

percent_decode_path :: proc(s: string, allocator: runtime.Allocator) -> (string, bool) {
	b := transmute([]u8)s
	out := make([dynamic]u8, allocator)
	defer delete(out)
	i := 0
	for i < len(b) {
		if b[i] == '%' {
			if i + 2 >= len(b) {
				return "", false
			}
			hi, ok1 := hex_value(b[i + 1])
			lo, ok2 := hex_value(b[i + 2])
			if !ok1 || !ok2 {
				return "", false
			}
			append(&out, hi * 16 + lo)
			i += 3
			continue
		}
		append(&out, b[i])
		i += 1
	}
	if !utf8.valid_string(string(out[:])) {
		return "", false
	}
	cloned, err := strings.clone(string(out[:]), allocator)
	if err != nil {
		return "", false
	}
	return cloned, true
}

hex_value :: proc "contextless" (c: u8) -> (u8, bool) {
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

// path_to_file_uri renders path as a file:// URI with every
// byte outside the unreserved set and '/' percent-encoded.
@(require_results)
path_to_file_uri :: proc(path: string, allocator := context.allocator) -> string {
	b := make([dynamic]u8, allocator)
	defer delete(b)
	for c in transmute([]u8)string("file://") {
		append(&b, c)
	}
	for c in transmute([]u8)path {
		if uri_byte_ok(c) {
			append(&b, c)
		} else {
			hex := "0123456789ABCDEF"
			append(&b, '%', hex[c >> 4], hex[c & 0x0F])
		}
	}
	cloned, _ := strings.clone(string(b[:]), allocator)
	return cloned
}

uri_byte_ok :: proc "contextless" (c: u8) -> bool {
	switch {
	case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		return true
	case c == '/', c == '-', c == '.', c == '_', c == '~':
		return true
	case:
		return false
	}
}

// utf8_to_utf16_units encodes s as UTF-16 code units (no
// terminator). Invalid sequences become U+FFFD. The result
// is owned under allocator; Windows callers append their
// own NUL.
@(require_results)
utf8_to_utf16_units :: proc(s: string, allocator := context.allocator) -> []u16 {
	out := make([dynamic]u16, allocator)
	i := 0
	for i < len(s) {
		r, size := utf8.decode_rune_in_string(s[i:])
		if size <= 0 {
			break
		}
		i += size
		if r >= 0x10000 {
			hi, lo := utf16.encode_surrogate_pair(r)
			append(&out, u16(hi), u16(lo))
			continue
		}
		append(&out, u16(r))
	}
	return out[:]
}
