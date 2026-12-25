#+build amd64

package blake3

// 8-lane AVX2 hash_many. Runtime dispatch calls these only when CPUID and
// XGETBV report AVX2 support (core:sys/info).

import "base:intrinsics"
import "core:simd/x86"

@(private)
V8 :: x86.__m256i

@(private)
ROT16_MASK :: x86.__m256i{
	0x0504070601000302, 0x0d0c0f0e09080b0a,
	0x0504070601000302, 0x0d0c0f0e09080b0a,
}

// volatile storage keeps LLVM from turning the pshufb mask into two
// vpshuflw/vpshufhw instructions; one pshufb is strictly cheaper.
@(private)
rot16_mask_storage: x86.__m256i = ROT16_MASK

@(private)
ROT8_MASK :: x86.__m256i{
	0x0407060500030201, 0x0c0f0e0d080b0a09,
	0x0407060500030201, 0x0c0f0e0d080b0a09,
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
set1_256 :: #force_inline proc "contextless" (x: u32) -> V8 {
	return x86._mm256_set1_epi32(cast(i32)x)
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
add_256 :: #force_inline proc "contextless" (a, b: V8) -> V8 {
	return x86._mm256_add_epi32(a, b)
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
xor_256 :: #force_inline proc "contextless" (a, b: V8) -> V8 {
	return x86._mm256_xor_si256(a, b)
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
rot16_256 :: #force_inline proc "contextless" (x, mask: V8) -> V8 {
	return x86._mm256_shuffle_epi8(x, mask)
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
rot8_256 :: #force_inline proc "contextless" (x: V8) -> V8 {
	return x86._mm256_shuffle_epi8(x, ROT8_MASK)
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
rot12_256 :: #force_inline proc "contextless" (x: V8) -> V8 {
	return x86._mm256_or_si256(x86._mm256_srli_epi32(x, 12), x86._mm256_slli_epi32(x, 20))
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
rot7_256 :: #force_inline proc "contextless" (x: V8) -> V8 {
	return x86._mm256_or_si256(x86._mm256_srli_epi32(x, 7), x86._mm256_slli_epi32(x, 25))
}

@(private)
@(enable_target_feature="avx,avx2")
g_full_avx2 :: #force_inline proc "contextless" (v: ^[16]V8, m: ^[16]V8, a, b, c, d, sx, sy: int, r16: V8) #no_bounds_check {
	// Bounds: all indices are literal 0..15 from the round calls.
	v[a] = add_256(add_256(v[a], v[b]), m[sx])
	v[d] = rot16_256(xor_256(v[d], v[a]), r16)
	v[c] = add_256(v[c], v[d])
	v[b] = rot12_256(xor_256(v[b], v[c]))
	v[a] = add_256(add_256(v[a], v[b]), m[sy])
	v[d] = rot8_256(xor_256(v[d], v[a]))
	v[c] = add_256(v[c], v[d])
	v[b] = rot7_256(xor_256(v[b], v[c]))
}

@(private)
@(enable_target_feature="avx,avx2")
round_avx2 :: #force_inline proc "contextless" (v: ^[16]V8, m: ^[16]V8, r: int, r16: V8) #no_bounds_check {
	// Bounds: schedule entries and state indices are all 0..15.
	s := &MSG_SCHEDULE[r]
	g_full_avx2(v, m, 0, 4, 8, 12, int(s[0]), int(s[1]), r16)
	g_full_avx2(v, m, 1, 5, 9, 13, int(s[2]), int(s[3]), r16)
	g_full_avx2(v, m, 2, 6, 10, 14, int(s[4]), int(s[5]), r16)
	g_full_avx2(v, m, 3, 7, 11, 15, int(s[6]), int(s[7]), r16)
	g_full_avx2(v, m, 0, 5, 10, 15, int(s[8]), int(s[9]), r16)
	g_full_avx2(v, m, 1, 6, 11, 12, int(s[10]), int(s[11]), r16)
	g_full_avx2(v, m, 2, 7, 8, 13, int(s[12]), int(s[13]), r16)
	g_full_avx2(v, m, 3, 4, 9, 14, int(s[14]), int(s[15]), r16)
}

@(private)
@(enable_target_feature="avx,avx2")
transpose_vecs_256 :: #force_inline proc "contextless" (v: ^[8]V8) #no_bounds_check {
	// Bounds: v indexes 0..7 only.
	ab_0145 := x86._mm256_unpacklo_epi32(v[0], v[1])
	ab_2367 := x86._mm256_unpackhi_epi32(v[0], v[1])
	cd_0145 := x86._mm256_unpacklo_epi32(v[2], v[3])
	cd_2367 := x86._mm256_unpackhi_epi32(v[2], v[3])
	ef_0145 := x86._mm256_unpacklo_epi32(v[4], v[5])
	ef_2367 := x86._mm256_unpackhi_epi32(v[4], v[5])
	gh_0145 := x86._mm256_unpacklo_epi32(v[6], v[7])
	gh_2367 := x86._mm256_unpackhi_epi32(v[6], v[7])
	abcd_04 := x86._mm256_unpacklo_epi64(ab_0145, cd_0145)
	abcd_15 := x86._mm256_unpackhi_epi64(ab_0145, cd_0145)
	abcd_26 := x86._mm256_unpacklo_epi64(ab_2367, cd_2367)
	abcd_37 := x86._mm256_unpackhi_epi64(ab_2367, cd_2367)
	efgh_04 := x86._mm256_unpacklo_epi64(ef_0145, gh_0145)
	efgh_15 := x86._mm256_unpackhi_epi64(ef_0145, gh_0145)
	efgh_26 := x86._mm256_unpacklo_epi64(ef_2367, gh_2367)
	efgh_37 := x86._mm256_unpackhi_epi64(ef_2367, gh_2367)
	v[0] = x86._mm256_permute2x128_si256(abcd_04, efgh_04, 0x20)
	v[1] = x86._mm256_permute2x128_si256(abcd_15, efgh_15, 0x20)
	v[2] = x86._mm256_permute2x128_si256(abcd_26, efgh_26, 0x20)
	v[3] = x86._mm256_permute2x128_si256(abcd_37, efgh_37, 0x20)
	v[4] = x86._mm256_permute2x128_si256(abcd_04, efgh_04, 0x31)
	v[5] = x86._mm256_permute2x128_si256(abcd_15, efgh_15, 0x31)
	v[6] = x86._mm256_permute2x128_si256(abcd_26, efgh_26, 0x31)
	v[7] = x86._mm256_permute2x128_si256(abcd_37, efgh_37, 0x31)
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
load_256 :: #force_inline proc "contextless" (p: [^]u8, offset: int) -> V8 {
	return x86._mm256_loadu_si256((^V8)(uintptr(p) + uintptr(offset)))
}

@(private)
@(enable_target_feature="avx,avx2")
load_msg_vecs_256 :: #force_inline proc "contextless" (inputs: [][^]u8, block_offset: int, msg: ^[16]V8) #no_bounds_check {
	// Bounds: 8 inputs; each has block_offset+64 bytes; msg has 16 vectors.
	for i in 0 ..< 8 {
		msg[i] = load_256(inputs[i], block_offset)
		intrinsics.prefetch_read_data(rawptr(uintptr(inputs[i]) + uintptr(block_offset + 256)), 3)
	}
	transpose_vecs_256((^[8]V8)(&msg[0]))
	for i in 0 ..< 8 {
		msg[8 + i] = load_256(inputs[i], block_offset + 32)
	}
	transpose_vecs_256((^[8]V8)(&msg[8]))
}

@(private, require_results)
@(enable_target_feature="avx,avx2")
counter_vecs_256 :: #force_inline proc "contextless" (counter: u64, increment: bool) -> (V8, V8) {
	lo: [8]u32
	hi: [8]u32
	for i in 0 ..< 8 {
		c := counter + (u64(i) if increment else 0)
		lo[i] = u32(c)
		hi[i] = u32(c >> 32)
	}
	return transmute(V8)lo, transmute(V8)hi
}

@(private)
@(enable_target_feature="avx,avx2")
hash8_avx2 :: proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) #no_bounds_check {
	// Bounds: inputs has 8 streams of blocks*64 bytes; out has 8*32 bytes;
	// transpose stores eight 32-byte vectors at offsets 0..224.
	h: [8]V8
	for i in 0 ..< 8 {
		h[i] = set1_256(key[i])
	}
	ctr_lo, ctr_hi := counter_vecs_256(counter, increment_counter)
	r16 := intrinsics.volatile_load(&rot16_mask_storage)
	block_flags := flags | flags_start
	for b in 0 ..< blocks {
		if b + 1 == blocks {
			block_flags |= flags_end
		}
		msg: [16]V8
		load_msg_vecs_256(inputs, b * 64, &msg)
		v := [16]V8{
			h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7],
			set1_256(IV[0]), set1_256(IV[1]), set1_256(IV[2]), set1_256(IV[3]),
			ctr_lo, ctr_hi, set1_256(64), set1_256(u32(block_flags)),
		}
		#unroll for r in 0 ..< 7 {
			round_avx2(&v, &msg, r, r16)
		}
		for i in 0 ..< 8 {
			h[i] = xor_256(v[i], v[i + 8])
		}
		block_flags = flags
	}
	transpose_vecs_256(&h)
	base := uintptr(raw_data(out))
	for i in 0 ..< 8 {
		x86._mm256_storeu_si256((^V8)(base + uintptr(i * 32)), h[i])
	}
}

// hash_many_avx2 hashes groups of eight streams, then handles 4, 2 and 1
// remaining streams with row-wise AVX2 (two lanes per register) or SSE.
@(private)
@(enable_target_feature="avx,avx2")
hash_many_avx2 :: proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) #no_bounds_check {
	// Bounds: every input slice and output slice length is checked against
	// len(inputs) and read/written only up to its count.
	n := 0
	c := counter
	for n + 8 <= len(inputs) {
		hash8_avx2(inputs[n:n + 8], blocks, key, c, increment_counter, flags, flags_start, flags_end, out[n * 32:n * 32 + 8 * 32])
		if increment_counter {
			c += 8
		}
		n += 8
	}
	if len(inputs) - n >= 4 {
		hash2_rows_avx2(inputs[n:n + 2], blocks, key, c, increment_counter, flags, flags_start, flags_end, out[n * 32:n * 32 + 64])
		c2 := c + (2 if increment_counter else 0)
		hash2_rows_avx2(inputs[n + 2:n + 4], blocks, key, c2, increment_counter, flags, flags_start, flags_end, out[n * 32 + 64:n * 32 + 128])
		if increment_counter {
			c += 4
		}
		n += 4
	}
	if len(inputs) - n >= 2 {
		hash2_rows_avx2(inputs[n:n + 2], blocks, key, c, increment_counter, flags, flags_start, flags_end, out[n * 32:n * 32 + 64])
		if increment_counter {
			c += 2
		}
		n += 2
	}
	if len(inputs) - n >= 1 {
		hash_one_row(inputs[n], blocks, key, c, flags, flags_start, flags_end, out[n * 32:n * 32 + 32])
	}
	_ = c
}
