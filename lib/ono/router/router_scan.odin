package router

import "base:intrinsics"
import "core:simd"

// The tree walk and the hash lookup read bytes through these helpers. Every load
// stays inside the slice it is given: the short cases overlap two loads, so no
// byte outside [p, p+n) is ever read, unless a comment names the padding that it relies on.

@(private)
load_u64 :: #force_inline proc "contextless" (p: [^]u8) -> u64 {
	return intrinsics.unaligned_load((^u64)(p))
}

@(private)
load_u32 :: #force_inline proc "contextless" (p: [^]u8) -> u32 {
	return intrinsics.unaligned_load((^u32)(p))
}

@(private)
load_u16 :: #force_inline proc "contextless" (p: [^]u8) -> u16 {
	return intrinsics.unaligned_load((^u16)(p))
}

// bytes_equal reports whether the n bytes at a and b are the same. Both must have n readable bytes.
@(private)
bytes_equal :: #force_inline proc "contextless" (a, b: [^]u8, n: int) -> bool {
	switch {
	case n >= 16:
		for i := 0; i < n - 8; i += 8 {
			if load_u64(a[i:]) != load_u64(b[i:]) {
				return false
			}
		}
		return load_u64(a[n - 8:]) == load_u64(b[n - 8:])
	case n >= 8:
		return load_u64(a) == load_u64(b) && load_u64(a[n - 8:]) == load_u64(b[n - 8:])
	case n >= 4:
		return load_u32(a) == load_u32(b) && load_u32(a[n - 4:]) == load_u32(b[n - 4:])
	case n >= 2:
		return load_u16(a) == load_u16(b) && load_u16(a[n - 2:]) == load_u16(b[n - 2:])
	case n == 1:
		return a[0] == b[0]
	}
	return true
}

// text_matches tells whether the tl bytes at text equal the bytes of a path that starts at p
// and has avail bytes left. A text of up to 8 bytes is compared with one masked word when the
// path has 8 bytes left; that word read stays inside the path, and the one from text stays
// inside the TEXT_PAD zero bytes behind the text table.
@(private)
text_matches :: #force_inline proc "contextless" (p, text: [^]u8, avail, tl: int) -> bool {
	if tl == 0 {
		return true
	}
	when ODIN_ENDIAN == .Little {
		if tl <= 8 && avail >= 8 {
			// The first tl bytes are the low bytes of the word: shifting the other 8 - tl bytes
			// out of the top leaves zero when they are equal. The count 64 - 8 * tl is in 0..56.
			return (load_u64(p) ~ load_u64(text)) << u64((8 - tl) * 8) == 0
		}
	}
	return avail >= tl && bytes_equal(p, text, tl)
}

// slash_mask has bit j set when byte j of the 16 bytes at p is a '/'.
@(private)
slash_mask :: #force_inline proc "contextless" (p: [^]u8) -> u32 {
	V :: simd.u8x16
	return u32(transmute(u16)intrinsics.simd_extract_msbs(simd.lanes_eq(intrinsics.unaligned_load((^V)(p)), V('/'))))
}

// find_slash returns the index of the first '/' in p[start:n], or n. It reads sixteen bytes at a time.
// A tail of fewer than sixteen bytes is read as the last sixteen bytes of p, when n >= 16, with the
// bytes before start masked off; shorter paths use a byte loop. No read leaves p[0:n].
@(private)
find_slash :: #force_inline proc "contextless" (p: [^]u8, n, start: int) -> int {
	i := start
	when simd.HAS_HARDWARE_SIMD {
		for i + 16 <= n {
			if m := slash_mask(p[i:]); m != 0 {
				return i + int(intrinsics.count_trailing_zeros(m))
			}
			i += 16
		}
		if i >= n {
			return n
		}
		if n >= 16 {
			// Here 0 < i - (n - 16) < 16: the bytes of the tail start at that bit of the mask.
			m := slash_mask(p[n - 16:]) & (~u32(0) << u32(i - (n - 16)))
			if m != 0 {
				return n - 16 + int(intrinsics.count_trailing_zeros(m))
			}
			return n
		}
	}
	for i < n {
		if p[i] == '/' {
			return i
		}
		i += 1
	}
	return n
}

@(private)
ROUTER_HASH_K0 :: 0x9E37_79B9_7F4A_7C15
@(private)
ROUTER_HASH_K1 :: 0xD6E8_FEB8_6659_FD93
@(private)
ROUTER_HASH_K2 :: 0xA076_1D64_78BD_642F

// hash_fold multiplies two words into 128 bits and folds the halves together.
@(private)
hash_fold :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	p := u128(a) * u128(b)
	return u64(p) ~ u64(p >> 64)
}

// route_hash hashes the n bytes at p. The seed makes a table choose its own function.
// Bounds: the 16-byte blocks need n > 16, the two end loads need n >= 8, 4 or 1 as tested.
@(private)
route_hash :: #force_inline proc "contextless" (p: [^]u8, n: int, seed: u64) -> u64 {
	a, b: u64
	s := seed ~ ROUTER_HASH_K0
	switch {
	case n > 16:
		off := 0
		for n - off > 16 {
			s = hash_fold(load_u64(p[off:]) ~ ROUTER_HASH_K1, load_u64(p[off + 8:]) ~ s)
			off += 16
		}
		a = load_u64(p[n - 16:])
		b = load_u64(p[n - 8:])
	case n >= 8:
		a = load_u64(p)
		b = load_u64(p[n - 8:])
	case n >= 4:
		a = u64(load_u32(p))
		b = u64(load_u32(p[n - 4:]))
	case n > 0:
		a = u64(p[0]) << 16 | u64(p[n >> 1]) << 8 | u64(p[n - 1])
	}
	return hash_fold(a ~ ROUTER_HASH_K2, hash_fold(b ~ s, u64(n) ~ ROUTER_HASH_K1))
}
