package multipart

// Portable core:simd anchor scanners for boundary and header line searches.
// All loads are unaligned reads inside immutable caller-owned slices; targets
// without hardware SIMD take the scalar fallback.

import "base:intrinsics"
import "core:simd"

// find_anchor2 returns the first index >= start of a byte equal to a or b,
// or len(buf) when none matches.
// Bounds: 32/16-byte loop loads require i+width <= n; the overlapping 16-byte
// tail load starts at n-16 (valid only when n >= 16) and masks lanes before i.
// Alignment: unaligned_load accepts any address. Lifetime: buf is read only.
@(private, require_results)
find_anchor2 :: #force_inline proc "contextless" (buf: []u8, start: int, a, b: u8) -> int #no_bounds_check {
	n := len(buf)
	i := start
	if i < 0 {
		i = 0
	}
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			mask := simd.lanes_eq(v, simd.u8x32(a)) | simd.lanes_eq(v, simd.u8x32(b))
			bits := transmute(u32)intrinsics.simd_extract_msbs(mask)
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 32
		}
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			mask := simd.lanes_eq(v, simd.u8x16(a)) | simd.lanes_eq(v, simd.u8x16(b))
			bits := transmute(u16)intrinsics.simd_extract_msbs(mask)
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 16
		}
		if i < n && n >= 16 {
			base_i := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(base_i)))
			mask := simd.lanes_eq(v, simd.u8x16(a)) | simd.lanes_eq(v, simd.u8x16(b))
			xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(mask))
			xbits &= (u32(0xFFFF) << uint(i - base_i))
			bits := u16(xbits)
			if bits != 0 {
				return base_i + int(intrinsics.count_trailing_zeros(bits))
			}
			return n
		}
	}
	for i < n {
		c := buf[i]
		if c == a || c == b {
			return i
		}
		i += 1
	}
	return n
}

// find_byte returns the first index >= start equal to target, or len(buf).
// Bounds: see find_anchor2; the same loop and tail proofs hold.
@(private, require_results)
find_byte :: #force_inline proc "contextless" (buf: []u8, start: int, target: u8) -> int #no_bounds_check {
	return find_anchor2(buf, start, target, target)
}

// find_cr_or_lf returns the first CR or LF anchor at or after start, or len(buf).
// Bounds: see find_anchor2; the same loop and tail proofs hold.
@(private, require_results)
find_cr_or_lf :: #force_inline proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	return find_anchor2(buf, start, '\r', '\n')
}

// body_tail_status checks the bytes after a matched --boundary prefix.
@(private, require_results)
body_tail_status :: #force_inline proc "contextless" (buf: []u8, pos: int) -> Match_Status {
	if pos >= len(buf) {
		return .Partial
	}
	c := buf[pos]
	switch c {
	case ' ', '\t', '\r', '\n':
		return .Full
	case '-':
		if pos + 1 >= len(buf) {
			return .Partial
		}
		if buf[pos + 1] == '-' {
			return .Full
		}
		return .No
	case:
		return .No
	}
}

// match_body_delim_at verifies a CRLF or LF body delimiter at pos.
@(private, require_results)
match_body_delim_at :: #force_inline proc "contextless" (buf: []u8, pos: int, boundary: []u8) -> (int, Match_Status) {
	n := len(buf)
	bl := len(boundary)
	if pos < 0 || pos >= n {
		return 0, .No
	}
	if buf[pos] == '\r' {
		dlen := 4 + bl
		if pos + dlen > n {
			return 0, .No
		}
		if buf[pos + 1] != '\n' || buf[pos + 2] != '-' || buf[pos + 3] != '-' {
			return 0, .No
		}
		for i in 0 ..< bl {
			if buf[pos + 4 + i] != boundary[i] {
				return 0, .No
			}
		}
		return dlen, body_tail_status(buf, pos + dlen)
	}
	if buf[pos] == '\n' {
		if pos > 0 && buf[pos - 1] == '\r' {
			return 0, .No
		}
		dlen := 3 + bl
		if pos + dlen > n {
			return 0, .No
		}
		if buf[pos + 1] != '-' || buf[pos + 2] != '-' {
			return 0, .No
		}
		for i in 0 ..< bl {
			if buf[pos + 3 + i] != boundary[i] {
				return 0, .No
			}
		}
		return dlen, body_tail_status(buf, pos + dlen)
	}
	return 0, .No
}

// find_body_delimiter scans buf for a CRLF/LF + --boundary delimiter. One
// vector load tests 32 lanes for LF anchors (covering both CRLF and LF
// delimiters); set lanes are filtered by the following "--" before the full
// boundary pattern is verified.
// Bounds: 32/16-byte loads require i+width <= n; candidates are inside n.
// Alignment: unaligned_load accepts any address. Lifetime: buf is read only.
@(private, require_results)
find_body_delimiter :: proc "contextless" (buf: []u8, boundary: []u8) -> (int, int, Match_Status) #no_bounds_check {
	n := len(buf)
	min_dlen := 3 + len(boundary)
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		NL32 := simd.u8x32('\n')
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(simd.lanes_eq(v, NL32))
			for bits != 0 {
				off := int(intrinsics.count_trailing_zeros(bits))
				pos := i + off
				if pos + min_dlen <= n && buf[pos + 1] == '-' && buf[pos + 2] == '-' {
					start := pos - 1 if pos > 0 && buf[pos - 1] == '\r' else pos
					dlen, st := match_body_delim_at(buf, start, boundary)
					if st != .No {
						return start, dlen, st
					}
				}
				bits &= bits - 1
			}
			i += 32
		}
		NL16 := simd.u8x16('\n')
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(simd.lanes_eq(v, NL16)))
			for bits != 0 {
				off := int(intrinsics.count_trailing_zeros(u16(bits)))
				pos := i + off
				if pos + min_dlen <= n && buf[pos + 1] == '-' && buf[pos + 2] == '-' {
					start := pos - 1 if pos > 0 && buf[pos - 1] == '\r' else pos
					dlen, st := match_body_delim_at(buf, start, boundary)
					if st != .No {
						return start, dlen, st
					}
				}
				bits &= bits - 1
			}
			i += 16
		}
	}
	for i < n {
		if buf[i] == '\n' && i + min_dlen <= n && buf[i + 1] == '-' && buf[i + 2] == '-' {
			start := i - 1 if i > 0 && buf[i - 1] == '\r' else i
			dlen, st := match_body_delim_at(buf, start, boundary)
			if st != .No {
				return start, dlen, st
			}
		}
		i += 1
	}
	return 0, 0, .No
}
