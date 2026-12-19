package parse

import "base:intrinsics"
import "core:simd"

// Token table for RFC 9110 tchar (used by the scalar fallback and to
// validate the rare bytes outside the SIMD token fast path).
@(private, rodata)
token_table := [256]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 1, 0, 1, 1, 1, 1, 1, 0, 0, 1, 1, 0, 1, 1, 0,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0,
	0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 1, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
}

// scan_newline_stop returns the index of the first CR or LF at or after
// start, or len(buf). Bounds: main loops require i <= n-16; the tail load
// starts at n-16 (valid for n >= 16) and lanes before start are masked off.
// Caller buffer is immutable during the scan; loads are unaligned.
@(private)
scan_newline_stop :: #force_inline proc "contextless" (buf: []byte, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		base_ptr := uintptr(raw_data(buf))
		V :: simd.u8x16
		for i <= n - 16 {
			v := intrinsics.unaligned_load((^V)(base_ptr + uintptr(i)))
			mask := simd.lanes_eq(v, V('\r')) | simd.lanes_eq(v, V('\n'))
			bits := transmute(u16)intrinsics.simd_extract_msbs(mask)
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
		if i < n && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^V)(base_ptr + uintptr(base)))
			mask := simd.lanes_eq(v, V('\r')) | simd.lanes_eq(v, V('\n'))
			xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(mask))
			xbits &= u32(0xFFFF) << uint(i - base)
			bits := u16(xbits)
			if bits != 0 {
				return base + int(intrinsics.count_trailing_zeros(bits))
			}
			return n
		}
	}
	for i < n {
		c := buf[i]
		if c == '\r' || c == '\n' {
			return i
		}
		i += 1
	}
	return n
}

@(private)
scan_token16_valid :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.i8x16
	sv := transmute(V)v
	lower := simd.bit_or(sv, V(0x20))
	alpha := simd.lanes_gt(lower, V('a' - 1)) & simd.lanes_lt(lower, V('z' + 1))
	valid := alpha | simd.lanes_eq(sv, V('-'))
	return valid
}

// scan_token returns the index of the first byte at or after start that
// is not an RFC 9110 token character, or len(buf) when every remaining
// byte is a token character. The SIMD fast path scans the common
// name alphabet (alpha, hyphen); rare token punctuation falls back to
// the 256-entry token table.
// Bounds: main loops require i+16 <= n; the tail load uses base = n-16
// which is in bounds for n >= 16, and lanes before start are masked off.
// Caller buffer is immutable during the scan; loads are unaligned.
@(private)
scan_token :: #force_inline proc "contextless" (buf: []byte, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		base_ptr := uintptr(raw_data(buf))
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(i)))
			bits := ~transmute(u16)intrinsics.simd_extract_msbs(scan_token16_valid(v))
			if bits != 0 {
				idx := i + int(intrinsics.count_trailing_zeros(bits))
				if buf[idx] != ':' && token_table[buf[idx]] != 0 {
					for idx < n && token_table[buf[idx]] != 0 {
						idx += 1
					}
				}
				return idx
			}
			i += 16
		}
		if i < n && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(base)))
			xbits := u32(~transmute(u16)intrinsics.simd_extract_msbs(scan_token16_valid(v)))
			xbits &= (u32(0xFFFF) << uint(i - base))
			bits := u16(xbits)
			if bits != 0 {
				idx := base + int(intrinsics.count_trailing_zeros(bits))
				if buf[idx] != ':' && token_table[buf[idx]] != 0 {
					for idx < n && token_table[buf[idx]] != 0 {
						idx += 1
					}
				}
				return idx
			}
			return n
		}
	}
	for i < n {
		if token_table[buf[i]] == 0 {
			return i
		}
		i += 1
	}
	return n
}

@(private)
value_stop16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_le(v, V(0x1F)) | simd.lanes_eq(v, V(0x7F))
}

@(private)
space_stop16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_le(v, V(0x20)) | simd.lanes_eq(v, V(0x7F))
}

// scan_value_stop returns the index of the first byte that ends or
// invalidates a header value/reason: a control byte other than HTAB, or
// DEL (0x7F), or len(buf). CR/LF are terminators and other controls are
// invalid; the caller inspects the byte at the returned index.
// Bounds: main loops require i+16 <= n; the tail load starts at n-16
// (valid for n >= 16) and lanes before i are masked off. Immutable input.
@(private)
scan_value_stop :: #force_inline proc "contextless" (buf: []byte, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		base_ptr := uintptr(raw_data(buf))
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(i)))
			bits := transmute(u16)intrinsics.simd_extract_msbs(value_stop16_mask(v))
			if bits != 0 {
				off := int(intrinsics.count_trailing_zeros(u16(bits)))
				if buf[i + off] != 0x09 {
					return i + off
				}
				bits &= bits - 1
				for bits != 0 {
					off2 := int(intrinsics.count_trailing_zeros(bits))
					if buf[i + off2] != 0x09 {
						return i + off2
					}
					bits &= bits - 1
				}
			}
			i += 16
		}
		if n - i > 8 && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(base)))
			xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(value_stop16_mask(v)))
			xbits &= (u32(0xFFFF) << uint(i - base))
			bits := u16(xbits)
			for bits != 0 {
				off := int(intrinsics.count_trailing_zeros(bits))
				if buf[base + off] != 0x09 {
					return base + off
				}
				bits &= bits - 1
			}
			return n
		}
	}
	for i < n {
		c := buf[i]
		if u32(c) - 0x20 < 0x5F {
			i += 1
			continue
		}
		if c != 0x09 && c < 0x80 {
			return i
		}
		i += 1
	}
	return n
}

// scan_target_stop returns the index of the first SP or control/DEL byte
// in a request target, or len(buf). A returned byte other than SP is
// invalid.
// Bounds: main loops require i+16 <= n; the tail load starts at n-16
// (valid for n >= 16) and lanes before i are masked off. Immutable input.
@(private)
scan_target_stop :: #force_inline proc "contextless" (buf: []byte, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		base_ptr := uintptr(raw_data(buf))
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(i)))
			bits := transmute(u16)intrinsics.simd_extract_msbs(space_stop16_mask(v))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
		if i < n && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(base)))
			xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(space_stop16_mask(v)))
			xbits &= (u32(0xFFFF) << uint(i - base))
			bits := u16(xbits)
			if bits != 0 {
				return base + int(intrinsics.count_trailing_zeros(bits))
			}
			return n
		}
	}
	for i < n {
		c := buf[i]
		if u32(c) - 0x21 < 0x5E {
			i += 1
			continue
		}
		if c < 0x80 {
			return i
		}
		i += 1
	}
	return n
}

