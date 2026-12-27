package ws_codec

// SIMD UTF-8 validation with the same verdict as the scalar validator in utf8.odin, and the
// one-pass unmask and validate for a text frame that arrived whole. All work stays in vector
// registers; a bit mask per byte in a general register compiles to very slow code here.

import "base:intrinsics"
import "core:simd"

@(private)
U8 :: simd.u8x16

// utf8_step returns a non-zero lane for every error in block v; prev is the block before it.
// A byte must be a continuation byte exactly when one of the three bytes before it asks for
// one. C0, C1 and F5..FF never occur. E0, ED, F0 and F4 also limit the byte after them.
@(private, require_results)
utf8_step :: #force_inline proc "contextless" (v, prev: U8) -> U8 {
	p1 := simd.shuffle(prev, v, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30)
	p2 := simd.shuffle(prev, v, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29)
	p3 := simd.shuffle(prev, v, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28)
	need := simd.lanes_ge(p1, U8(0xc0)) | simd.lanes_ge(p2, U8(0xe0)) | simd.lanes_ge(p3, U8(0xf0))
	err := need ~ simd.lanes_eq(v & U8(0xc0), U8(0x80))
	err |= simd.lanes_eq(v & U8(0xfe), U8(0xc0)) | simd.lanes_ge(v, U8(0xf5))
	below_a0 := simd.lanes_lt(v, U8(0xa0))
	below_90 := simd.lanes_lt(v, U8(0x90))
	err |= simd.lanes_eq(p1, U8(0xe0)) & below_a0
	err |= simd.lanes_eq(p1, U8(0xed)) &~ below_a0
	err |= simd.lanes_eq(p1, U8(0xf0)) & below_90
	err |= simd.lanes_eq(p1, U8(0xf4)) &~ below_90
	return err
}

// utf8_open is non-zero when block v ends inside a sequence.
@(private, require_results)
utf8_open :: #force_inline proc "contextless" (v: U8) -> U8 {
	most := U8{255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0xef, 0xdf, 0xbf}
	return intrinsics.simd_saturating_sub(v, most)
}

@(private, require_results)
has_high :: #force_inline proc "contextless" (v: U8) -> bool {
	return transmute(u16)intrinsics.simd_extract_msbs(v) != 0
}

// no_error reports whether every lane of err is zero.
@(private, require_results)
no_error :: #force_inline proc "contextless" (err: U8) -> bool {
	return !has_high(simd.lanes_ne(err, U8(0)))
}

// utf8_tail checks the last len(tail) < 32 bytes after prev. The zero padding is ASCII, so a
// sequence that the data cuts off fails here.
@(private, require_results)
utf8_tail :: #force_inline proc "contextless" (tail: []u8, prev: U8) -> U8 {
	block: [32]u8
	intrinsics.mem_copy_non_overlapping(&block, raw_data(tail), len(tail))
	a := intrinsics.unaligned_load((^U8)(&block[0]))
	b := intrinsics.unaligned_load((^U8)(&block[16]))
	return utf8_step(a, prev) | utf8_step(b, a)
}

// is_ascii_short reports whether a few bytes are all below 0x80.
@(private)
is_ascii_short :: #force_inline proc "contextless" (data: []u8) -> bool #no_bounds_check {
	n := len(data)
	bits: u64
	i := 0
	// Bounds: i + 8 <= n for every word load, i < n for every byte.
	for i + 8 <= n {
		bits |= intrinsics.unaligned_load((^u64)(&data[i]))
		i += 8
	}
	for i < n {
		bits |= u64(data[i])
		i += 1
	}
	return bits & 0x8080808080808080 == 0
}

// utf8_valid_short validates fewer than 32 bytes. Plain ASCII needs no block, and up to 8
// bytes the scalar steps cost less than one.
@(private, require_results)
utf8_valid_short :: #force_inline proc "contextless" (data: []u8) -> bool {
	if is_ascii_short(data) {
		return true
	}
	if len(data) <= 8 {
		state: UTF8_State
		return utf8_scalar(&state, data) && state.need == 0
	}
	return no_error(utf8_tail(data, {}))
}

// utf8_valid_blocks validates one complete string with SIMD.
@(private, require_results)
utf8_valid_blocks :: proc "contextless" (data: []u8) -> bool #no_bounds_check {
	n := len(data)
	err, prev: U8
	i := 0
	// Bounds: i + 32 <= n for both loads of every round.
	for i + 32 <= n {
		a := intrinsics.unaligned_load((^U8)(&data[i]))
		b := intrinsics.unaligned_load((^U8)(&data[i + 16]))
		if has_high(a | b) {
			err |= utf8_step(a, prev) | utf8_step(b, a)
		} else {
			err |= utf8_open(prev)
		}
		prev = b
		i += 32
	}
	if i < n {
		err |= utf8_tail(data[i:], prev)
	} else {
		err |= utf8_open(prev)
	}
	return no_error(err)
}

// unmask_validate_text removes the mask of a whole text payload and validates it as UTF-8 in
// one pass. It reports false for invalid text; the payload is unmasked in both cases.
@(require_results)
unmask_validate_text :: proc(data: []u8, key: [4]u8) -> bool #no_bounds_check {
	when !simd.HAS_HARDWARE_SIMD {
		mask_apply(data, key, 0)
		return utf8_validate(data)
	} else {
		n := len(data)
		key32 := transmute(u32)key
		word := u64(key32) | u64(key32) << 32
		mask := transmute(U8)[2]u64{word, word}
		err, prev: U8
		i := 0
		// Bounds: i + 32 <= n for every load and store. i stays a multiple of 4, so the key
		// keeps its phase.
		for i + 32 <= n {
			pa := (^U8)(&data[i])
			pb := (^U8)(&data[i + 16])
			a := intrinsics.unaligned_load(pa) ~ mask
			b := intrinsics.unaligned_load(pb) ~ mask
			intrinsics.unaligned_store(pa, a)
			intrinsics.unaligned_store(pb, b)
			if has_high(a | b) {
				err |= utf8_step(a, prev) | utf8_step(b, a)
			} else {
				err |= utf8_open(prev)
			}
			prev = b
			i += 32
		}
		if n < 32 {
			mask_apply(data, key, 0)
			return utf8_valid_short(data)
		}
		if i < n {
			rest := data[i:]
			mask_apply(rest, key, 0)
			// Short ASCII with no open sequence before it needs no block.
			if !is_ascii_short(rest) {
				err |= utf8_tail(rest, prev)
			} else {
				err |= utf8_open(prev)
			}
		} else {
			err |= utf8_open(prev)
		}
		return no_error(err)
	}
}
