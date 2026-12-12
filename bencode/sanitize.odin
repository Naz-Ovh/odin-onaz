package bencode

// Path component sanitizing. The rules are the same on every OS so a
// torrent lays out identically everywhere (and cannot escape its
// folder).

import "core:mem"
import "core:unicode"
import "core:unicode/utf8"

// ---- path sanitizing (same rules on every OS) ----

Component_Status :: enum {
	Ok,
	None_,
	Out_Of_Memory,
}

is_forbidden_rune :: proc (r: rune) -> bool {
	if unicode.is_control(r) {
		return true
	}
	switch r {
	case '<', '>', ':', '"', '/', '\\', '|', '?', '*':
		return true
	}
	return false
}

// sanitize_component returns one safe path component, or None_ when
// nothing is left ("", ".", ".."). Forbidden runes (controls incl. NUL,
// and <>:"/\\|?*) become '_'. Trailing dots/spaces are trimmed. Windows
// reserved device names get a '_' prefix. Long names are shortened to
// 240 bytes on a rune boundary, keeping a short extension.
sanitize_component :: proc(raw: string, allocator := context.allocator) -> (string, Component_Status) {
	buf := make([dynamic]u8, allocator)
	for r in raw {
		c := r
		if is_forbidden_rune(c) {
			c = '_'
		}
		enc, w := utf8.encode_rune(c)
		if !dyn_push_bytes(&buf, enc[:w]) {
			delete(buf)
			return "", .Out_Of_Memory
		}
	}
	end := len(buf)
	for end > 0 && (buf[end - 1] == '.' || buf[end - 1] == ' ') {
		end -= 1
	}
	if end == 0 {
		delete(buf)
		return "", .None_
	}
	base_end := 0
	for base_end < end && buf[base_end] != '.' {
		base_end += 1
	}
	prefix_reserved := is_reserved_name(transmute(string)buf[:base_end])
	result, ok := shorten_component(buf[:end], prefix_reserved, allocator)
	delete(buf)
	if !ok {
		return "", .Out_Of_Memory
	}
	return result, .Ok
}

is_reserved_name :: proc(base: string) -> bool {
	reserved := []string{
		"CON", "PRN", "AUX", "NUL",
		"COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
		"LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
	}
	for name in reserved {
		if eq_ignore_case(base, name) {
			return true
		}
	}
	return false
}

shorten_component :: proc(trimmed: []u8, reserved_prefix: bool, allocator: mem.Allocator) -> (string, bool) {
	prefix_len := 0
	if reserved_prefix {
		prefix_len = 1
	}
	total := prefix_len + len(trimmed)
	if total <= MAX_COMPONENT_BYTES {
		out := make([]u8, total, allocator)
		at := 0
		if reserved_prefix {
			out[0] = '_'
			at = 1
		}
		copy(out[at:], trimmed)
		return transmute(string)out, true
	}
	ext_start := -1
	for i in 0 ..< len(trimmed) {
		if trimmed[i] == '.' {
			ext_start = i
		}
	}
	ext: []u8 = nil
	stem: []u8 = trimmed
	if ext_start > 0 && len(trimmed) - ext_start <= MAX_EXTENSION_BYTES {
		ext = trimmed[ext_start:]
		stem = trimmed[:ext_start]
	}
	keep := MAX_COMPONENT_BYTES - prefix_len - len(ext)
	if keep > len(stem) {
		keep = len(stem)
	}
	for keep > 0 && keep < len(stem) && (stem[keep] & 0xc0) == 0x80 {
		keep -= 1
	}
	stem_end := keep
	for stem_end > 0 && (stem[stem_end - 1] == '.' || stem[stem_end - 1] == ' ') {
		stem_end -= 1
	}
	out_len := prefix_len + stem_end + len(ext)
	out := make([]u8, out_len, allocator)
	at := 0
	if reserved_prefix {
		out[0] = '_'
		at = 1
	}
	copy(out[at:], stem[:stem_end])
	copy(out[at + stem_end:], ext)
	return transmute(string)out, true
}

