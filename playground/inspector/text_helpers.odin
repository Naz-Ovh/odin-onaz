// UTF-8 rune-boundary helpers for fixed-buffer text
// truncation, split out of inspector.odin (near the
// line cap). Behaviour unchanged; see inspector README.
package inspector

import "core:strings"

// utf8_prefix_len returns the largest byte count <= max_bytes
// that ends on a rune boundary in s, so fixed-buffer truncation
// never splits a multi-byte rune. An invalid byte counts as one
// byte (progress is guaranteed); all inspector text is valid
// UTF-8, for which the result is always a whole-rune prefix.
utf8_prefix_len :: proc(s: string, max_bytes: int) -> int {
	if max_bytes <= 0 {
		return 0
	}
	limit := min(max_bytes, len(s))
	n := 0
	for n < limit {
		size := utf8_rune_size(s, n)
		if n + size > limit {
			break
		}
		n += size
	}
	return n
}

utf8_rune_size :: proc(s: string, off: int) -> int {
	b := s[off]
	if b < 0x80 {
		return 1
	}
	size: int = 0
	switch {
	case b >= 0xc2 && b <= 0xdf:
		size = 2
	case b >= 0xe0 && b <= 0xef:
		size = 3
	case b >= 0xf0 && b <= 0xf4:
		size = 4
	case:
		return 1
	}
	if off + size > len(s) {
		return 1
	}
	for i := 1; i < size; i += 1 {
		if s[off + i] < 0x80 || s[off + i] > 0xbf {
			return 1
		}
	}
	return size
}

buf_string :: proc(buf: []u8, len_: int) -> string {
	n := clamp(len_, 0, len(buf))
	return string(buf[:n])
}

// set_buf copies src into dst truncated at a rune boundary and
// returns the byte count stored.
set_buf :: proc(dst: []u8, src: string) -> int {
	n := utf8_prefix_len(src, len(dst))
	copy(dst[:n], transmute([]u8)src)
	return n
}

// text_over puts text into a builder over the fixed buffer buf.
text_over :: proc(b: ^strings.Builder, buf: []u8, text: string) {
	b^ = strings.builder_from_bytes(buf)
	strings.write_string(b, text[:utf8_prefix_len(text, len(buf))])
}

event_text :: proc(s: ^State) -> string {
	return buf_string(s.event_buf[:], s.event_len)
}
