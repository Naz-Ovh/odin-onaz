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

@(private)
scan_token16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	lower := simd.bit_or(v, V(0x20))
	alpha := simd.lanes_lt(simd.sub(lower, V('a')), V(26))
	valid := alpha | simd.lanes_eq(v, V('-'))
	return simd.bit_not(valid)
}

@(private)
scan_token32_mask :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
	V :: simd.u8x32
	lower := simd.bit_or(v, V(0x20))
	alpha := simd.lanes_lt(simd.sub(lower, V('a')), V(26))
	valid := alpha | simd.lanes_eq(v, V('-'))
	return simd.bit_not(valid)
}

// scan_token returns the index of the first byte at or after start that
// is not an RFC 9110 token character, or len(buf) when every remaining
// byte is a token character. The SIMD fast path scans the common
// name alphabet (alpha, digit, hyphen); rare token punctuation falls
// back to the 256-entry token table.
@(private)
scan_token :: #force_inline proc "contextless" (buf: []byte, start: int) -> int {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		when ODIN_ARCH == .amd64 && intrinsics.has_target_feature("avx2") {
			for i + 32 <= n {
				v := intrinsics.unaligned_load(cast(^simd.u8x32)raw_data(buf[i:]))
				bits := transmute(u32)intrinsics.simd_extract_msbs(scan_token32_mask(v))
				if bits != 0 {
					idx := i + int(intrinsics.count_trailing_zeros(bits))
					for idx < n && token_table[buf[idx]] != 0 {
						idx += 1
					}
					return idx
				}
				i += 32
			}
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load(cast(^simd.u8x16)raw_data(buf[i:]))
			bits := transmute(u16)intrinsics.simd_extract_msbs(scan_token16_mask(v))
			if bits != 0 {
				idx := i + int(intrinsics.count_trailing_zeros(u16(bits)))
				for idx < n && token_table[buf[idx]] != 0 {
					idx += 1
				}
				return idx
			}
			i += 16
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
value_stop32_mask :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
	V :: simd.u8x32
	return simd.lanes_le(v, V(0x1F)) | simd.lanes_eq(v, V(0x7F))
}

@(private)
space_stop16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_le(v, V(0x20)) | simd.lanes_eq(v, V(0x7F))
}

@(private)
space_stop32_mask :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
	V :: simd.u8x32
	return simd.lanes_le(v, V(0x20)) | simd.lanes_eq(v, V(0x7F))
}

// scan_value_stop returns the index of the first byte that ends or
// invalidates a header value/reason: a control byte other than HTAB, or
// DEL (0x7F), or len(buf). CR/LF are terminators and other controls are
// invalid; the caller inspects the byte at the returned index.
@(private)
scan_value_stop :: #force_inline proc "contextless" (buf: []byte, start: int) -> int {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		when ODIN_ARCH == .amd64 && intrinsics.has_target_feature("avx2") {
			for i + 32 <= n {
				v := intrinsics.unaligned_load(cast(^simd.u8x32)raw_data(buf[i:]))
				bits := transmute(u32)intrinsics.simd_extract_msbs(value_stop32_mask(v))
				if bits != 0 {
					off := int(intrinsics.count_trailing_zeros(bits))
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
				i += 32
			}
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load(cast(^simd.u8x16)raw_data(buf[i:]))
			bits := transmute(u16)intrinsics.simd_extract_msbs(value_stop16_mask(v))
			if bits != 0 {
				off := int(intrinsics.count_trailing_zeros(u16(bits)))
				if buf[i + off] != 0x09 {
					return i + off
				}
				bits &= bits - 1
				for bits != 0 {
					off2 := int(intrinsics.count_trailing_zeros(u16(bits)))
					if buf[i + off2] != 0x09 {
						return i + off2
					}
					bits &= bits - 1
				}
			}
			i += 16
		}
	}
	// Scalar fallback: 8-byte unrolled printable-ASCII check.
	for i + 8 <= n {
		#unroll for k in 0 ..< 8 {
			c := buf[i + k]
			if u32(c) - 0x20 >= 0x5F {
				if (c <= 0x1F && c != 0x09) || c == 0x7F {
					return i + k
				}
			}
		}
		i += 8
	}
	for i < n {
		c := buf[i]
		if (c <= 0x1F && c != 0x09) || c == 0x7F {
			return i
		}
		i += 1
	}
	return n
}

// scan_target_stop returns the index of the first SP or control/DEL byte
// in a request target, or len(buf). A returned byte other than SP is
// invalid.
@(private)
scan_target_stop :: #force_inline proc "contextless" (buf: []byte, start: int) -> int {
	n := len(buf)
	i := start
	for i + 8 <= n {
		#unroll for k in 0 ..< 8 {
			c := buf[i + k]
			if c <= 0x20 || c == 0x7F {
				return i + k
			}
		}
		i += 8
		break
	}
	when simd.HAS_HARDWARE_SIMD {
		when ODIN_ARCH == .amd64 && intrinsics.has_target_feature("avx2") {
			for i + 32 <= n {
				v := intrinsics.unaligned_load(cast(^simd.u8x32)raw_data(buf[i:]))
				bits := transmute(u32)intrinsics.simd_extract_msbs(space_stop32_mask(v))
				if bits != 0 {
					return i + int(intrinsics.count_trailing_zeros(bits))
				}
				i += 32
			}
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load(cast(^simd.u8x16)raw_data(buf[i:]))
			bits := transmute(u16)intrinsics.simd_extract_msbs(space_stop16_mask(v))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
	}
	for i < n {
		c := buf[i]
		if c <= 0x20 || c == 0x7F {
			return i
		}
		i += 1
	}
	return n
}
