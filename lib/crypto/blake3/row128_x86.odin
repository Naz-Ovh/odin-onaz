#+build i386, amd64
package blake3

// x86 SSSE3/SSE4.1 single-block compression using the official row layout
// and message-shuffle sequence. Called only when CPUID reports SSE4.1.

import "core:simd"
import "core:simd/x86"

@(private)
SSE41_FEATURES :: "sse,sse2,ssse3,sse4.1"

@(private)
M128 :: x86.__m128i

@(private)
ROT16_X :: x86.__m128i{0x0504070601000302, 0x0d0c0f0e09080b0a}

@(private)
ROT8_X :: x86.__m128i{0x0407060500030201, 0x0c0f0e0d080b0a09}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
set4_x :: #force_inline proc "contextless" (a, b, c, d: u32) -> M128 {
	return transmute(M128)simd.u32x4{a, b, c, d}
}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
load_x :: #force_inline proc "contextless" (p: [^]u8, byte_offset: int) -> M128 {
	return x86._mm_loadu_si128((^M128)(uintptr(p) + uintptr(byte_offset)))
}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
shuffle_ps_x :: #force_inline proc "contextless" (a, b: M128, $imm: i32) -> M128 {
	return x86._mm_castps_si128(x86._mm_shuffle_ps(x86._mm_castsi128_ps(a), x86._mm_castsi128_ps(b), imm))
}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
rot16_x :: #force_inline proc "contextless" (x: M128) -> M128 {
	return x86._mm_shuffle_epi8(x, ROT16_X)
}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
rot8_x :: #force_inline proc "contextless" (x: M128) -> M128 {
	return x86._mm_shuffle_epi8(x, ROT8_X)
}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
rot12_x :: #force_inline proc "contextless" (x: M128) -> M128 {
	return x86._mm_or_si128(x86._mm_srli_epi32(x, 12), x86._mm_slli_epi32(x, 20))
}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
rot7_x :: #force_inline proc "contextless" (x: M128) -> M128 {
	return x86._mm_or_si128(x86._mm_srli_epi32(x, 7), x86._mm_slli_epi32(x, 25))
}

@(private)
@(enable_target_feature=SSE41_FEATURES)
g1_x :: #force_inline proc "contextless" (r0, r1, r2, r3: ^M128, m: M128) {
	r0^ = x86._mm_add_epi32(x86._mm_add_epi32(r0^, m), r1^)
	r3^ = rot16_x(x86._mm_xor_si128(r3^, r0^))
	r2^ = x86._mm_add_epi32(r2^, r3^)
	r1^ = rot12_x(x86._mm_xor_si128(r1^, r2^))
}

@(private)
@(enable_target_feature=SSE41_FEATURES)
g2_x :: #force_inline proc "contextless" (r0, r1, r2, r3: ^M128, m: M128) {
	r0^ = x86._mm_add_epi32(x86._mm_add_epi32(r0^, m), r1^)
	r3^ = rot8_x(x86._mm_xor_si128(r3^, r0^))
	r2^ = x86._mm_add_epi32(r2^, r3^)
	r1^ = rot7_x(x86._mm_xor_si128(r1^, r2^))
}

@(private)
@(enable_target_feature=SSE41_FEATURES)
diagonalize_x :: #force_inline proc "contextless" (r0, r2, r3: ^M128) {
	r0^ = x86._mm_shuffle_epi32(r0^, 0x93)
	r3^ = x86._mm_shuffle_epi32(r3^, 0x4e)
	r2^ = x86._mm_shuffle_epi32(r2^, 0x39)
}

@(private)
@(enable_target_feature=SSE41_FEATURES)
undiagonalize_x :: #force_inline proc "contextless" (r0, r2, r3: ^M128) {
	r0^ = x86._mm_shuffle_epi32(r0^, 0x39)
	r3^ = x86._mm_shuffle_epi32(r3^, 0x4e)
	r2^ = x86._mm_shuffle_epi32(r2^, 0x93)
}

@(private)
@(enable_target_feature=SSE41_FEATURES)
round_x :: #force_inline proc "contextless" (r0, r1, r2, r3: ^M128, t0, t1, t2, t3: M128) {
	g1_x(r0, r1, r2, r3, t0)
	g2_x(r0, r1, r2, r3, t1)
	diagonalize_x(r0, r2, r3)
	g1_x(r0, r1, r2, r3, t2)
	g2_x(r0, r1, r2, r3, t3)
	undiagonalize_x(r0, r2, r3)
}

// msg_next_x maps four message vectors to the next round's four vectors.
@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
msg_next_x :: #force_inline proc "contextless" (m0, m1, m2, m3: M128) -> (M128, M128, M128, M128) {
	t0 := shuffle_ps_x(m0, m1, 0xd6)
	t0 = x86._mm_shuffle_epi32(t0, 0x39)
	t1 := shuffle_ps_x(m2, m3, 0xfa)
	tt := x86._mm_shuffle_epi32(m0, 0x0f)
	t1 = x86._mm_blend_epi16(tt, t1, 0xcc)
	t2 := x86._mm_unpacklo_epi64(m3, m1)
	tt = x86._mm_blend_epi16(t2, m2, 0xc0)
	t2 = x86._mm_shuffle_epi32(tt, 0x78)
	t3 := x86._mm_unpackhi_epi32(m1, m3)
	tt = x86._mm_unpacklo_epi32(m2, t3)
	t3 = x86._mm_shuffle_epi32(tt, 0x1e)
	return t0, t1, t2, t3
}

@(private, require_results)
@(enable_target_feature=SSE41_FEATURES)
compress_pre_x86 :: #force_inline proc "contextless" (cv: [8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8) -> (M128, M128, M128, M128) #no_bounds_check {
	// Bounds: cv is 8 words, block is 16 words; loads read 4 words at
	// offsets 0..12 and stay inside. Alignment is unaligned-load safe.
	cv_local := cv
	cv_ptr := ([^]u8)(rawptr(&cv_local[0]))
	r0 := load_x(cv_ptr, 0)
	r1 := load_x(cv_ptr, 16)
	r2 := set4_x(IV[0], IV[1], IV[2], IV[3])
	r3 := set4_x(u32(counter), u32(counter >> 32), block_len, u32(flags))
	m0 := load_x(block, 0)
	m1 := load_x(block, 16)
	m2 := load_x(block, 32)
	m3 := load_x(block, 48)

	// Round 1: transform the message words from input order.
	t0 := shuffle_ps_x(m0, m1, 0x88)
	g1_x(&r0, &r1, &r2, &r3, t0)
	t1 := shuffle_ps_x(m0, m1, 0xdd)
	g2_x(&r0, &r1, &r2, &r3, t1)
	diagonalize_x(&r0, &r2, &r3)
	t2 := shuffle_ps_x(m2, m3, 0x88)
	t2 = x86._mm_shuffle_epi32(t2, 0x93)
	g1_x(&r0, &r1, &r2, &r3, t2)
	t3 := shuffle_ps_x(m2, m3, 0xdd)
	t3 = x86._mm_shuffle_epi32(t3, 0x93)
	g2_x(&r0, &r1, &r2, &r3, t3)
	undiagonalize_x(&r0, &r2, &r3)
	m0, m1, m2, m3 = t0, t1, t2, t3

	#unroll for _ in 0 ..< 6 {
		n0, n1, n2, n3 := msg_next_x(m0, m1, m2, m3)
		round_x(&r0, &r1, &r2, &r3, n0, n1, n2, n3)
		m0, m1, m2, m3 = n0, n1, n2, n3
	}
	return r0, r1, r2, r3
}

@(private)
@(enable_target_feature=SSE41_FEATURES)
compress_in_place_x86 :: proc "contextless" (cv: ^[8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8) #no_bounds_check {
	// Bounds: cv points to 8 words; two 16-byte stores fill it exactly.
	r0, r1, r2, r3 := compress_pre_x86(cv^, block, block_len, counter, flags)
	lo := x86._mm_xor_si128(r0, r2)
	hi := x86._mm_xor_si128(r1, r3)
	x86._mm_storeu_si128((^M128)(uintptr(cv) + 0), lo)
	x86._mm_storeu_si128((^M128)(uintptr(cv) + 16), hi)
}

@(private)
@(enable_target_feature=SSE41_FEATURES)
compress_xof_x86 :: proc "contextless" (cv: [8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8, out: ^[64]u8) #no_bounds_check {
	// Bounds: out is a 64-byte block; four 16-byte stores fill it exactly.
	r0, r1, r2, r3 := compress_pre_x86(cv, block, block_len, counter, flags)
	cv_local := cv
	cv_ptr := ([^]u8)(rawptr(&cv_local[0]))
	cv_lo := load_x(cv_ptr, 0)
	cv_hi := load_x(cv_ptr, 16)
	x86._mm_storeu_si128((^M128)(uintptr(out) + 0), x86._mm_xor_si128(r0, r2))
	x86._mm_storeu_si128((^M128)(uintptr(out) + 16), x86._mm_xor_si128(r1, r3))
	x86._mm_storeu_si128((^M128)(uintptr(out) + 32), x86._mm_xor_si128(r2, cv_lo))
	x86._mm_storeu_si128((^M128)(uintptr(out) + 48), x86._mm_xor_si128(r3, cv_hi))
}
