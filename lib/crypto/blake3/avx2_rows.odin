#+build amd64

package blake3

// Row-wise AVX2 compression for small hash_many tails: two independent
// streams share one 256-bit register as low/high 128-bit lanes. Used for
// 4, 2 and 1 remaining inputs so parents and chunk tails keep SIMD width.

import "core:simd"
import "core:simd/x86"

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
pair_row :: #force_inline proc "contextless" (a, b, c, d: u32) -> V8 {
	return transmute(V8)simd.u32x8{a, b, c, d, a, b, c, d}
}

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
pair_load :: #force_inline proc "contextless" (p0, p1: [^]u8, offset: int) -> V8 {
	lo := x86._mm_loadu_si128((^x86.__m128i)(uintptr(p0) + uintptr(offset)))
	hi := x86._mm_loadu_si128((^x86.__m128i)(uintptr(p1) + uintptr(offset)))
	return x86._mm256_inserti128_si256(x86._mm256_castsi128_si256(lo), hi, 1)
}

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
rot16_256_c :: #force_inline proc "contextless" (x: V8) -> V8 {
	return x86._mm256_shuffle_epi8(x, ROT16_MASK)
}

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
rot8_256_c :: #force_inline proc "contextless" (x: V8) -> V8 {
	return x86._mm256_shuffle_epi8(x, ROT8_MASK)
}

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
rot12_256_c :: #force_inline proc "contextless" (x: V8) -> V8 {
	return x86._mm256_or_si256(x86._mm256_srli_epi32(x, 12), x86._mm256_slli_epi32(x, 20))
}

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
rot7_256_c :: #force_inline proc "contextless" (x: V8) -> V8 {
	return x86._mm256_or_si256(x86._mm256_srli_epi32(x, 7), x86._mm256_slli_epi32(x, 25))
}

@(private)
@(enable_target_feature="sse,sse2,avx,avx2")
g1_rows_256 :: #force_inline proc "contextless" (r0, r1, r2, r3: ^V8, m: V8) {
	r0^ = x86._mm256_add_epi32(x86._mm256_add_epi32(r0^, m), r1^)
	r3^ = rot16_256_c(x86._mm256_xor_si256(r3^, r0^))
	r2^ = x86._mm256_add_epi32(r2^, r3^)
	r1^ = rot12_256_c(x86._mm256_xor_si256(r1^, r2^))
}

@(private)
@(enable_target_feature="sse,sse2,avx,avx2")
g2_rows_256 :: #force_inline proc "contextless" (r0, r1, r2, r3: ^V8, m: V8) {
	r0^ = x86._mm256_add_epi32(x86._mm256_add_epi32(r0^, m), r1^)
	r3^ = rot8_256_c(x86._mm256_xor_si256(r3^, r0^))
	r2^ = x86._mm256_add_epi32(r2^, r3^)
	r1^ = rot7_256_c(x86._mm256_xor_si256(r1^, r2^))
}

@(private)
@(enable_target_feature="sse,sse2,avx,avx2")
diagonalize_256 :: #force_inline proc "contextless" (r0, r2, r3: ^V8) {
	r0^ = x86._mm256_shuffle_epi32(r0^, 0x93)
	r3^ = x86._mm256_shuffle_epi32(r3^, 0x4e)
	r2^ = x86._mm256_shuffle_epi32(r2^, 0x39)
}

@(private)
@(enable_target_feature="sse,sse2,avx,avx2")
undiagonalize_256 :: #force_inline proc "contextless" (r0, r2, r3: ^V8) {
	r0^ = x86._mm256_shuffle_epi32(r0^, 0x39)
	r3^ = x86._mm256_shuffle_epi32(r3^, 0x4e)
	r2^ = x86._mm256_shuffle_epi32(r2^, 0x93)
}

@(private)
@(enable_target_feature="sse,sse2,avx,avx2")
round_rows_256 :: #force_inline proc "contextless" (r0, r1, r2, r3: ^V8, t0, t1, t2, t3: V8) {
	g1_rows_256(r0, r1, r2, r3, t0)
	g2_rows_256(r0, r1, r2, r3, t1)
	diagonalize_256(r0, r2, r3)
	g1_rows_256(r0, r1, r2, r3, t2)
	g2_rows_256(r0, r1, r2, r3, t3)
	undiagonalize_256(r0, r2, r3)
}

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
shuffle_ps_256 :: #force_inline proc "contextless" (a, b: V8, $imm: i32) -> V8 {
	return x86._mm256_castps_si256(x86._mm256_shuffle_ps(x86._mm256_castsi256_ps(a), x86._mm256_castsi256_ps(b), imm))
}

@(private, require_results)
@(enable_target_feature="sse,sse2,avx,avx2")
msg_next_256 :: #force_inline proc "contextless" (m0, m1, m2, m3: V8) -> (V8, V8, V8, V8) {
	t0 := shuffle_ps_256(m0, m1, 0xd6)
	t0 = x86._mm256_shuffle_epi32(t0, 0x39)
	t1 := shuffle_ps_256(m2, m3, 0xfa)
	tt := x86._mm256_shuffle_epi32(m0, 0x0f)
	t1 = x86._mm256_blend_epi16(tt, t1, 0xcc)
	t2 := x86._mm256_unpacklo_epi64(m3, m1)
	tt = x86._mm256_blend_epi16(t2, m2, 0xc0)
	t2 = x86._mm256_shuffle_epi32(tt, 0x78)
	t3 := x86._mm256_unpackhi_epi32(m1, m3)
	tt = x86._mm256_unpacklo_epi32(m2, t3)
	t3 = x86._mm256_shuffle_epi32(tt, 0x1e)
	return t0, t1, t2, t3
}

// hash2_rows_avx2 hashes two streams side by side in 128-bit lanes.
@(private)
@(enable_target_feature="sse,sse2,avx,avx2")
hash2_rows_avx2 :: proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) #no_bounds_check {
	// Bounds: inputs has two pointers, each blocks*64 bytes; out has 64
	// bytes; stores write four 16-byte CV halves.
	p0 := inputs[0]
	p1 := inputs[1]
	cv_lo := pair_row(key[0], key[1], key[2], key[3])
	cv_hi := pair_row(key[4], key[5], key[6], key[7])
	c0 := counter
	c1 := counter + (1 if increment_counter else 0)
	iv_row := pair_row(IV[0], IV[1], IV[2], IV[3])
	block_flags := flags | flags_start
	for b in 0 ..< blocks {
		if b + 1 == blocks {
			block_flags |= flags_end
		}
		r0 := cv_lo
		r1 := cv_hi
		r2 := iv_row
		r3 := transmute(V8)simd.u32x8{
			u32(c0), u32(c0 >> 32), 64, u32(block_flags),
			u32(c1), u32(c1 >> 32), 64, u32(block_flags),
		}
		off := b * 64
		m0 := pair_load(p0, p1, off + 0)
		m1 := pair_load(p0, p1, off + 16)
		m2 := pair_load(p0, p1, off + 32)
		m3 := pair_load(p0, p1, off + 48)
		t0 := shuffle_ps_256(m0, m1, 0x88)
		g1_rows_256(&r0, &r1, &r2, &r3, t0)
		t1 := shuffle_ps_256(m0, m1, 0xdd)
		g2_rows_256(&r0, &r1, &r2, &r3, t1)
		diagonalize_256(&r0, &r2, &r3)
		t2 := shuffle_ps_256(m2, m3, 0x88)
		t2 = x86._mm256_shuffle_epi32(t2, 0x93)
		g1_rows_256(&r0, &r1, &r2, &r3, t2)
		t3 := shuffle_ps_256(m2, m3, 0xdd)
		t3 = x86._mm256_shuffle_epi32(t3, 0x93)
		g2_rows_256(&r0, &r1, &r2, &r3, t3)
		undiagonalize_256(&r0, &r2, &r3)
		m0, m1, m2, m3 = t0, t1, t2, t3
		#unroll for _ in 0 ..< 6 {
			n0, n1, n2, n3 := msg_next_256(m0, m1, m2, m3)
			round_rows_256(&r0, &r1, &r2, &r3, n0, n1, n2, n3)
			m0, m1, m2, m3 = n0, n1, n2, n3
		}
		cv_lo = x86._mm256_xor_si256(r0, r2)
		cv_hi = x86._mm256_xor_si256(r1, r3)
		block_flags = flags
	}
	base := uintptr(raw_data(out))
	x86._mm_storeu_si128((^x86.__m128i)(base + 0), x86._mm256_castsi256_si128(cv_lo))
	x86._mm_storeu_si128((^x86.__m128i)(base + 16), x86._mm256_castsi256_si128(cv_hi))
	x86._mm_storeu_si128((^x86.__m128i)(base + 32), x86._mm256_extracti128_si256(cv_lo, 1))
	x86._mm_storeu_si128((^x86.__m128i)(base + 48), x86._mm256_extracti128_si256(cv_hi, 1))
}
