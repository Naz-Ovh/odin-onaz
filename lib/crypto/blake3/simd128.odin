package blake3

// Portable 4-lane 128-bit SIMD hash_many (SSE2 baseline, NEON, WASM
// simd128). Falls back to scalar on targets without hardware SIMD.

import "base:intrinsics"
import "core:simd"

@(private)
TARGET_128_FEATURES :: "sse2" when ODIN_ARCH == .amd64 || ODIN_ARCH == .i386 else
	"neon" when ODIN_ARCH == .arm64 || ODIN_ARCH == .arm32 else ""

when simd.HAS_HARDWARE_SIMD && ODIN_ENDIAN == .Little {
	@(private)
	V4 :: simd.u32x4

	@(private)
	SH16 :: V4{16, 16, 16, 16}
	@(private)
	SH12 :: V4{12, 12, 12, 12}
	@(private)
	SH8 :: V4{8, 8, 8, 8}
	@(private)
	SH7 :: V4{7, 7, 7, 7}
	@(private)
	SH20 :: V4{20, 20, 20, 20}
	@(private)
	SH24 :: V4{24, 24, 24, 24}
	@(private)
	SH25 :: V4{25, 25, 25, 25}

	@(private, require_results)
	@(enable_target_feature=TARGET_128_FEATURES)
	rotr_v4 :: #force_inline proc "contextless" (x: V4, r, l: V4) -> V4 {
		return simd.bit_or(simd.shr(x, r), simd.shl(x, l))
	}

	@(private)
	@(enable_target_feature=TARGET_128_FEATURES)
	g_vec4 :: #force_inline proc "contextless" (v: ^[16]V4, a, b, c, d: int, x, y: V4) #no_bounds_check {
		// Bounds: a..d are literal 0..15 from round_vec4.
		v[a] = simd.add(simd.add(v[a], v[b]), x)
		v[d] = rotr_v4(simd.bit_xor(v[d], v[a]), SH16, SH16)
		v[c] = simd.add(v[c], v[d])
		v[b] = rotr_v4(simd.bit_xor(v[b], v[c]), SH12, SH20)
		v[a] = simd.add(simd.add(v[a], v[b]), y)
		v[d] = rotr_v4(simd.bit_xor(v[d], v[a]), SH8, SH24)
		v[c] = simd.add(v[c], v[d])
		v[b] = rotr_v4(simd.bit_xor(v[b], v[c]), SH7, SH25)
	}

	@(private)
	@(enable_target_feature=TARGET_128_FEATURES)
	round_vec4 :: #force_inline proc "contextless" (v: ^[16]V4, m: ^[16]V4, r: int) #no_bounds_check {
		// Bounds: schedule and v indices are all 0..15.
		s := &MSG_SCHEDULE[r]
		g_vec4(v, 0, 4, 8, 12, m[s[0]], m[s[1]])
		g_vec4(v, 1, 5, 9, 13, m[s[2]], m[s[3]])
		g_vec4(v, 2, 6, 10, 14, m[s[4]], m[s[5]])
		g_vec4(v, 3, 7, 11, 15, m[s[6]], m[s[7]])
		g_vec4(v, 0, 5, 10, 15, m[s[8]], m[s[9]])
		g_vec4(v, 1, 6, 11, 12, m[s[10]], m[s[11]])
		g_vec4(v, 2, 7, 8, 13, m[s[12]], m[s[13]])
		g_vec4(v, 3, 4, 9, 14, m[s[14]], m[s[15]])
	}

	// transpose4_v4 transposes a 4x4 matrix of u32 lanes.
	@(private, require_results)
	@(enable_target_feature=TARGET_128_FEATURES)
	transpose4_v4 :: #force_inline proc "contextless" (a, b, c, d: V4) -> (V4, V4, V4, V4) {
		t0 := simd.shuffle(a, b, 0, 4, 1, 5)
		t1 := simd.shuffle(a, b, 2, 6, 3, 7)
		t2 := simd.shuffle(c, d, 0, 4, 1, 5)
		t3 := simd.shuffle(c, d, 2, 6, 3, 7)
		return simd.shuffle(t0, t2, 0, 1, 4, 5),
		       simd.shuffle(t0, t2, 2, 3, 6, 7),
		       simd.shuffle(t1, t3, 0, 1, 4, 5),
		       simd.shuffle(t1, t3, 2, 3, 6, 7)
	}

	@(private, require_results)
	@(enable_target_feature=TARGET_128_FEATURES)
	load_v4 :: #force_inline proc "contextless" (p: [^]u8, offset: int) -> V4 {
		return intrinsics.unaligned_load((^V4)(uintptr(p) + uintptr(offset)))
	}

	@(private)
	@(enable_target_feature=TARGET_128_FEATURES)
	load_msg4 :: proc "contextless" (inputs: [][^]u8, block_offset: int, msg: ^[16]V4) #no_bounds_check {
		// Bounds: inputs has exactly 4 lanes; each points at a buffer with
		// at least block_offset + 64 bytes (one or 16 blocks).
		for g in 0 ..< 4 {
			off := block_offset + g * 16
			a := load_v4(inputs[0], off)
			b := load_v4(inputs[1], off)
			c := load_v4(inputs[2], off)
			d := load_v4(inputs[3], off)
			if g == 0 {
				for i in 0 ..< 4 {
					intrinsics.prefetch_read_data(rawptr(uintptr(inputs[i]) + uintptr(block_offset + 256)), 3)
				}
			}
			m0, m1, m2, m3 := transpose4_v4(a, b, c, d)
			msg[g * 4 + 0] = m0
			msg[g * 4 + 1] = m1
			msg[g * 4 + 2] = m2
			msg[g * 4 + 3] = m3
		}
	}

	@(private, require_results)
	@(enable_target_feature=TARGET_128_FEATURES)
	counter_v4 :: #force_inline proc "contextless" (counter: u64, increment: bool) -> (V4, V4) {
		lo: [4]u32
		hi: [4]u32
		for i in 0 ..< 4 {
			c := counter + (u64(i) if increment else 0)
			lo[i] = u32(c)
			hi[i] = u32(c >> 32)
		}
		return transmute(V4)lo, transmute(V4)hi
	}

	// hash4_simd hashes four streams in parallel with 128-bit vectors.
	@(private)
	@(enable_target_feature=TARGET_128_FEATURES)
	hash4_simd :: proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) #no_bounds_check {
		// Bounds: inputs has 4 pointers; each stream has blocks*64 bytes;
		// out has 4*32 bytes; transpose stores 4 CVs of 32 bytes.
		h: [8]V4
		for i in 0 ..< 8 {
			h[i] = V4(key[i])
		}
		ctr_lo, ctr_hi := counter_v4(counter, increment_counter)
		block_flags := flags | flags_start
		for b in 0 ..< blocks {
			if b + 1 == blocks {
				block_flags |= flags_end
			}
			msg: [16]V4
			load_msg4(inputs, b * 64, &msg)
			v := [16]V4{
				h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7],
				V4(IV[0]), V4(IV[1]), V4(IV[2]), V4(IV[3]),
				ctr_lo, ctr_hi, V4(64), V4(u32(block_flags)),
			}
			#unroll for r in 0 ..< 7 {
				round_vec4(&v, &msg, r)
			}
			for i in 0 ..< 8 {
				h[i] = simd.bit_xor(v[i], v[i + 8])
			}
			block_flags = flags
		}
		lo0, lo1, lo2, lo3 := transpose4_v4(h[0], h[1], h[2], h[3])
		hi0, hi1, hi2, hi3 := transpose4_v4(h[4], h[5], h[6], h[7])
		base := uintptr(raw_data(out))
		intrinsics.unaligned_store((^V4)(base + 0), lo0)
		intrinsics.unaligned_store((^V4)(base + 16), hi0)
		intrinsics.unaligned_store((^V4)(base + 32), lo1)
		intrinsics.unaligned_store((^V4)(base + 48), hi1)
		intrinsics.unaligned_store((^V4)(base + 64), lo2)
		intrinsics.unaligned_store((^V4)(base + 80), hi2)
		intrinsics.unaligned_store((^V4)(base + 96), lo3)
		intrinsics.unaligned_store((^V4)(base + 112), hi3)
	}
}

// hash_many_simd128 handles groups of four streams in 128-bit SIMD and the
// remaining streams with the scalar path.
@(private)
hash_many_simd128 :: proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) {
	when simd.HAS_HARDWARE_SIMD && ODIN_ENDIAN == .Little {
		n := 0
		c := counter
		for n + 4 <= len(inputs) {
			hash4_simd(inputs[n:n + 4], blocks, key, c, increment_counter, flags, flags_start, flags_end, out[n * 32:])
			if increment_counter {
				c += 4
			}
			n += 4
		}
		for n < len(inputs) {
			hash_one_row(inputs[n], blocks, key, c, flags, flags_start, flags_end, out[n * 32:])
			if increment_counter {
				c += 1
			}
			n += 1
		}
	} else {
		hash_many_scalar(inputs, blocks, key, counter, increment_counter, flags, flags_start, flags_end, out)
	}
}
