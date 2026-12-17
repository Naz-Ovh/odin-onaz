// Portable core:simd byte scanners for inline triggers, line breaks and HTML
// escaping. Targets without hardware SIMD fall back to tight scalar loops.
package markdown

import "base:intrinsics"
import "core:simd"

// has_bit reports whether c appears in the scalar special masks.
@(private, require_results)
is_inline_special_byte :: #force_inline proc "contextless" (c: u8) -> bool {
	switch c {
	case '\\', '`', '*', '_', '[', ']', '!', '<', '&', '~', '\n', '\r':
		return true
	}
	return false
}

// is_html_escape_byte reports whether c needs HTML escaping.
@(private, require_results)
is_html_escape_byte :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == '&' || c == '<' || c == '>' || c == '"'
}

// find_inline_special returns the first inline trigger at or after start,
// or len(buf).
// Bounds: 32/16-byte loads require i+width <= n; tail scalar reads need i < n.
// Alignment: unaligned_load accepts any address. Lifetime: buf is immutable.
@(private, require_results)
find_inline_special :: proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	if i < 0 {
		i = 0
	}
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			m := inline_mask32(v)
			bits := transmute(u32)intrinsics.simd_extract_msbs(m)
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 32
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(inline_mask16(v)))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
	}
	for i < n {
		if is_inline_special_byte(buf[i]) {
			return i
		}
		i += 1
	}
	return n
}

// find_html_escape returns the first byte needing escaping at or after start,
// or len(buf).
// Bounds: 32/16-byte loads require i+width <= n; tail scalar reads need i < n.
// Alignment: unaligned_load accepts any address. Lifetime: buf is immutable.
@(private, require_results)
find_html_escape :: proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	if i < 0 {
		i = 0
	}
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(html_mask32(v))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 32
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(html_mask16(v)))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
	}
	for i < n {
		if is_html_escape_byte(buf[i]) {
			return i
		}
		i += 1
	}
	return n
}

// find_newline returns the first CR or LF at or after start, or len(buf).
// Bounds: 32/16-byte loads require i+width <= n; tail scalar reads need i < n.
// Alignment: unaligned_load accepts any address. Lifetime: buf is immutable.
@(private, require_results)
find_newline :: proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	if i < 0 {
		i = 0
	}
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			m := simd.lanes_eq(v, simd.u8x32('\n')) | simd.lanes_eq(v, simd.u8x32('\r'))
			bits := transmute(u32)intrinsics.simd_extract_msbs(m)
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 32
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			m := simd.lanes_eq(v, simd.u8x16('\n')) | simd.lanes_eq(v, simd.u8x16('\r'))
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(m))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
	}
	for i < n {
		if buf[i] == '\n' || buf[i] == '\r' {
			return i
		}
		i += 1
	}
	return n
}

// find_autolink_anchor returns the first '@', ':' or 'w' in [start,end), or end.
// Bounds: 32/16-byte loads require i+width <= end; scalar tail needs i < end.
// Alignment: unaligned_load accepts any address. Lifetime: buf is immutable.
@(private, require_results)
find_autolink_anchor :: proc "contextless" (buf: []u8, start, end: int) -> int #no_bounds_check {
	i := start
	if i < 0 {
		i = 0
	}
	e := end
	if e > len(buf) {
		e = len(buf)
	}
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 32 <= e {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			m := simd.lanes_eq(v, simd.u8x32('@')) | simd.lanes_eq(v, simd.u8x32(':')) |
				simd.lanes_eq(v, simd.u8x32('w'))
			bits := transmute(u32)intrinsics.simd_extract_msbs(m)
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 32
		}
		for i + 16 <= e {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			m := simd.lanes_eq(v, simd.u8x16('@')) | simd.lanes_eq(v, simd.u8x16(':')) |
				simd.lanes_eq(v, simd.u8x16('w'))
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(m))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
	}
	for i < e {
		c := buf[i]
		if c == '@' || c == ':' || c == 'w' {
			return i
		}
		i += 1
	}
	return e
}

// find_byte_simd returns the first occurrence of target at or after start.
// Bounds: 32/16-byte loads require i+width <= n; tail scalar reads need i < n.
// Alignment: unaligned_load accepts any address. Lifetime: buf is immutable.
@(private, require_results)
find_byte_simd :: proc "contextless" (buf: []u8, start: int, target: u8) -> int #no_bounds_check {
	n := len(buf)
	i := start
	if i < 0 {
		i = 0
	}
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		t32 := simd.u8x32(target)
		t16 := simd.u8x16(target)
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(simd.lanes_eq(v, t32))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 32
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(simd.lanes_eq(v, t16)))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
	}
	for i < n {
		if buf[i] == target {
			return i
		}
		i += 1
	}
	return n
}

when simd.HAS_HARDWARE_SIMD {
	// inline_mask32 marks every inline trigger byte in a 32-byte vector.
	@(private, require_results)
	inline_mask32 :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
		V :: simd.u8x32
		return simd.lanes_eq(v, V('\\')) | simd.lanes_eq(v, V('`')) |
			simd.lanes_eq(v, V('*')) | simd.lanes_eq(v, V('_')) |
			simd.lanes_eq(v, V('[')) | simd.lanes_eq(v, V(']')) |
			simd.lanes_eq(v, V('!')) | simd.lanes_eq(v, V('<')) |
			simd.lanes_eq(v, V('&')) | simd.lanes_eq(v, V('~')) |
			simd.lanes_eq(v, V('\n')) | simd.lanes_eq(v, V('\r'))
	}

	// inline_mask16 marks every inline trigger byte in a 16-byte vector.
	@(private, require_results)
	inline_mask16 :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
		V :: simd.u8x16
		return simd.lanes_eq(v, V('\\')) | simd.lanes_eq(v, V('`')) |
			simd.lanes_eq(v, V('*')) | simd.lanes_eq(v, V('_')) |
			simd.lanes_eq(v, V('[')) | simd.lanes_eq(v, V(']')) |
			simd.lanes_eq(v, V('!')) | simd.lanes_eq(v, V('<')) |
			simd.lanes_eq(v, V('&')) | simd.lanes_eq(v, V('~')) |
			simd.lanes_eq(v, V('\n')) | simd.lanes_eq(v, V('\r'))
	}

	// html_mask32 marks bytes needing HTML escaping in a 32-byte vector.
	@(private, require_results)
	html_mask32 :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
		V :: simd.u8x32
		return simd.lanes_eq(v, V('&')) | simd.lanes_eq(v, V('<')) |
			simd.lanes_eq(v, V('>')) | simd.lanes_eq(v, V('"'))
	}

	// html_mask16 marks bytes needing HTML escaping in a 16-byte vector.
	@(private, require_results)
	html_mask16 :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
		V :: simd.u8x16
		return simd.lanes_eq(v, V('&')) | simd.lanes_eq(v, V('<')) |
			simd.lanes_eq(v, V('>')) | simd.lanes_eq(v, V('"'))
	}
}
