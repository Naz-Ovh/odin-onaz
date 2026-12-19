// Portable fast string scanning and small-copy helpers shared by marshal and unmarshal.
package njson
import "base:intrinsics"
import "core:simd"

// scan_clean_ascii scans a JSON string starting at src[quote_pos] == '"' and
// succeeds only for a clean ASCII body (bytes 0x20..0x7f excluding quote and
// backslash) ending at a closing quote. Anything escaped, non-ASCII, control,
// unterminated, or malformed returns ok=false so the caller runs the full
// validating scanner and escape decoder.
// Bounds: callers pass 0<=quote_pos<len(src); SIMD loads need i<=n-32/16, SWAR needs i<=n-8, tail guarded by i<len(src). Alignment: unaligned. Lifetime: src is immutable for the call.
@(private, require_results) scan_clean_ascii :: #force_inline proc(src: []u8, quote_pos: int) -> (start, end, next: int, ok: bool) #no_bounds_check {
	n := len(src)
	i := quote_pos + 1
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(src))
		for i <= n - 32 {
			v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(i)))
			bits := transmute(u32)intrinsics.simd_extract_msbs(string_stop32_mask(v))
			if bits == 0 { i += 32; continue }
			off := int(intrinsics.count_trailing_zeros(bits))
			if src[i + off] == '"' { return quote_pos + 1, i + off, i + off + 1, true }
			return 0, 0, quote_pos, false
		}
		if i <= n - 16 {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := transmute(u16)intrinsics.simd_extract_msbs(string_stop16_mask(v))
			if bits != 0 {
				off := int(intrinsics.count_trailing_zeros(bits))
				if src[i + off] == '"' { return quote_pos + 1, i + off, i + off + 1, true }
				return 0, 0, quote_pos, false
			}
			i += 16
		}
	}
	ONES :: u64(0x0101_0101_0101_0101)
	HIGH :: u64(0x8080_8080_8080_8080)
	CTRL :: u64(0x2020_2020_2020_2020)
	QUOTE :: u64(0x2222_2222_2222_2222)
	SLASH :: u64(0x5c5c_5c5c_5c5c_5c5c)
	for i <= n - 8 {
		v := u64(intrinsics.unaligned_load((^u64le)(uintptr(raw_data(src)) + uintptr(i))))
		xq := v ~ QUOTE
		xs := v ~ SLASH
		flags := (v & HIGH) | ((v - CTRL) & ~v & HIGH) |
			((xq - ONES) & ~xq & HIGH) | ((xs - ONES) & ~xs & HIGH)
		if flags != 0 {
			off := int(intrinsics.count_trailing_zeros(flags)) >> 3
			c := src[i + off]
			if c == '"' { return quote_pos + 1, i + off, i + off + 1, true }
			return 0, 0, quote_pos, false
		}
		i += 8
	}
	for i < n {
		c := src[i]
		if c == '"' { return quote_pos + 1, i, i + 1, true }
		if c < 0x20 || c == '\\' || c >= 0x80 { return 0, 0, quote_pos, false }
		i += 1
	}
	return 0, 0, quote_pos, false
}

// Bounds: caller buffers are valid for n bytes; each branch writes/reads only within [0,n); n>32 uses mem_copy. Alignment: unaligned. Lifetime: both buffers live and non-overlapping for the call.
@(private) fast_copy_small :: #force_inline proc(dst, src: rawptr, n: int) #no_bounds_check {
	if n <= 0 { return }
	d := uintptr(dst)
	s := uintptr(src)
	if n <= 32 {
		if n >= 16 {
			when simd.HAS_HARDWARE_SIMD {
				v0 := intrinsics.unaligned_load((^simd.u8x16)(s))
				intrinsics.unaligned_store((^simd.u8x16)(d), v0)
				if n > 16 {
					vt := intrinsics.unaligned_load((^simd.u8x16)(s + uintptr(n - 16)))
					intrinsics.unaligned_store((^simd.u8x16)(d + uintptr(n - 16)), vt)
				}
				return
			}
			intrinsics.unaligned_store((^u64le)(d), intrinsics.unaligned_load((^u64le)(s)))
			intrinsics.unaligned_store((^u64le)(d + 8), intrinsics.unaligned_load((^u64le)(s + 8)))
			intrinsics.unaligned_store((^u64le)(d + uintptr(n - 16)), intrinsics.unaligned_load((^u64le)(s + uintptr(n - 16))))
			intrinsics.unaligned_store((^u64le)(d + uintptr(n - 8)), intrinsics.unaligned_load((^u64le)(s + uintptr(n - 8))))
		} else if n >= 8 {
			intrinsics.unaligned_store((^u64le)(d), intrinsics.unaligned_load((^u64le)(s)))
			intrinsics.unaligned_store((^u64le)(d + uintptr(n - 8)), intrinsics.unaligned_load((^u64le)(s + uintptr(n - 8))))
		} else if n >= 4 {
			intrinsics.unaligned_store((^u32le)(d), intrinsics.unaligned_load((^u32le)(s)))
			intrinsics.unaligned_store((^u32le)(d + uintptr(n - 4)), intrinsics.unaligned_load((^u32le)(s + uintptr(n - 4))))
		} else if n >= 2 {
			intrinsics.unaligned_store((^u16le)(d), intrinsics.unaligned_load((^u16le)(s)))
			intrinsics.unaligned_store((^u16le)(d + uintptr(n - 2)), intrinsics.unaligned_load((^u16le)(s + uintptr(n - 2))))
		} else { (^u8)(dst)^ = (^u8)(src)^ }
		return
	}
	intrinsics.mem_copy(dst, src, n)
}

// Bounds: n==32 uses one 32-byte load; 16<=n<32 uses two overlapping 16-byte loads at offsets 0 and n-16; SWAR needs i<=n-8, tail guarded by i<n. Alignment: unaligned. Lifetime: s is immutable for the call.
@(private, require_results) mar_is_plain_short :: #force_inline proc(s: []u8) -> bool #no_bounds_check {
	n := len(s)
	if n > 32 { return false }
	when simd.HAS_HARDWARE_SIMD {
		if n >= 16 {
			base_s := uintptr(raw_data(s))
			if n == 32 {
				v := intrinsics.unaligned_load((^simd.u8x32)(base_s))
				return transmute(u32)intrinsics.simd_extract_msbs(json_escape32_mask(v, false)) == 0
			}
			v0 := intrinsics.unaligned_load((^simd.u8x16)(base_s))
			if transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v0, false)) != 0 { return false }
			v1 := intrinsics.unaligned_load((^simd.u8x16)(base_s + uintptr(n - 16)))
			return transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v1, false)) == 0
		}
	}
	ONES :: u64(0x0101_0101_0101_0101)
	HIGH :: u64(0x8080_8080_8080_8080)
	CTRL :: u64(0x2020_2020_2020_2020)
	QUOTE :: u64(0x2222_2222_2222_2222)
	SLASH :: u64(0x5c5c_5c5c_5c5c_5c5c)
	i := 0
	base_s := uintptr(raw_data(s))
	for i <= n - 8 {
		v := u64(intrinsics.unaligned_load((^u64le)(base_s + uintptr(i))))
		xq := v ~ QUOTE
		xs := v ~ SLASH
		flags := ((v - CTRL) & ~v & HIGH) |
			((xq - ONES) & ~xq & HIGH) | ((xs - ONES) & ~xs & HIGH)
		if flags != 0 { return false }
		i += 8
	}
	for i < n {
		c := s[i]
		if c < 0x20 || c == '"' || c == '\\' { return false }
		i += 1
	}
	return true
}
