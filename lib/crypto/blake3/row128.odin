package blake3

// 128-bit row-wise single-block compression: four state rows of four u32
// lanes, one G per column in parallel. Used by the one-block paths and
// streaming chunk absorption; portable over SSE/NEON/WASM SIMD.

import "base:intrinsics"
import "core:simd"

@(private)
ROW128_FEATURES :: "sse2,ssse3" when ODIN_ARCH == .amd64 || ODIN_ARCH == .i386 else
	"neon" when ODIN_ARCH == .arm64 || ODIN_ARCH == .arm32 else ""

when simd.HAS_HARDWARE_SIMD && ODIN_ENDIAN == .Little {
	@(private)
	V4R :: simd.u32x4

	@(private)
	row16_mask_storage: simd.u8x16 = {2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13}

	@(private, require_results)
	@(enable_target_feature=ROW128_FEATURES)
	rot16_row :: #force_inline proc "contextless" (x: V4R, mask: simd.u8x16) -> V4R {
		return transmute(V4R)simd.runtime_swizzle(transmute(simd.u8x16)x, mask)
	}

	@(private, require_results)
	@(enable_target_feature=ROW128_FEATURES)
	rot8_row :: #force_inline proc "contextless" (x: V4R) -> V4R {
		b := transmute(simd.u8x16)x
		return transmute(V4R)simd.shuffle(b, b, 1, 2, 3, 0, 5, 6, 7, 4, 9, 10, 11, 8, 13, 14, 15, 12)
	}

	@(private, require_results)
	@(enable_target_feature=ROW128_FEATURES)
	rot12_row :: #force_inline proc "contextless" (x: V4R) -> V4R {
		return simd.bit_or(simd.shr(x, V4R{12, 12, 12, 12}), simd.shl(x, V4R{20, 20, 20, 20}))
	}

	@(private, require_results)
	@(enable_target_feature=ROW128_FEATURES)
	rot7_row :: #force_inline proc "contextless" (x: V4R) -> V4R {
		return simd.bit_or(simd.shr(x, V4R{7, 7, 7, 7}), simd.shl(x, V4R{25, 25, 25, 25}))
	}

	@(private)
	@(enable_target_feature=ROW128_FEATURES)
	g1_row :: #force_inline proc "contextless" (r0, r1, r2, r3: ^V4R, m: V4R, mask: simd.u8x16) {
		r0^ = simd.add(simd.add(r0^, m), r1^)
		r3^ = rot16_row(simd.bit_xor(r3^, r0^), mask)
		r2^ = simd.add(r2^, r3^)
		r1^ = rot12_row(simd.bit_xor(r1^, r2^))
	}

	@(private)
	@(enable_target_feature=ROW128_FEATURES)
	g2_row :: #force_inline proc "contextless" (r0, r1, r2, r3: ^V4R, m: V4R) {
		r0^ = simd.add(simd.add(r0^, m), r1^)
		r3^ = rot8_row(simd.bit_xor(r3^, r0^))
		r2^ = simd.add(r2^, r3^)
		r1^ = rot7_row(simd.bit_xor(r1^, r2^))
	}

	@(private)
	@(enable_target_feature=ROW128_FEATURES)
	round_rows128 :: #force_inline proc "contextless" (r0, r1, r2, r3: ^V4R, t0, t1, t2, t3: V4R, mask: simd.u8x16) {
		g1_row(r0, r1, r2, r3, t0, mask)
		g2_row(r0, r1, r2, r3, t1)
		r0^ = simd.shuffle(r0^, r0^, 3, 0, 1, 2)
		r2^ = simd.shuffle(r2^, r2^, 1, 2, 3, 0)
		r3^ = simd.shuffle(r3^, r3^, 2, 3, 0, 1)
		g1_row(r0, r1, r2, r3, t2, mask)
		g2_row(r0, r1, r2, r3, t3)
		r0^ = simd.shuffle(r0^, r0^, 1, 2, 3, 0)
		r2^ = simd.shuffle(r2^, r2^, 3, 0, 1, 2)
		r3^ = simd.shuffle(r3^, r3^, 2, 3, 0, 1)
	}

	@(private, require_results)
	@(enable_target_feature=ROW128_FEATURES)
	compress_pre_rows128 :: #force_inline proc "contextless" (cv: [8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8) -> (V4R, V4R, V4R, V4R) #no_bounds_check {
		// Bounds: block is a 16-word array; four 16-byte unaligned loads
		// start at word offsets 0, 4, 8, 12 and stay inside it.
		mask := intrinsics.volatile_load(&row16_mask_storage)
		base := uintptr(block)
		m0 := intrinsics.unaligned_load((^V4R)(base + 0))
		m1 := intrinsics.unaligned_load((^V4R)(base + 16))
		m2 := intrinsics.unaligned_load((^V4R)(base + 32))
		m3 := intrinsics.unaligned_load((^V4R)(base + 48))
		r0 := V4R{cv[0], cv[1], cv[2], cv[3]}
		r1 := V4R{cv[4], cv[5], cv[6], cv[7]}
		r2 := V4R{IV[0], IV[1], IV[2], IV[3]}
		r3 := V4R{u32(counter), u32(counter >> 32), block_len, u32(flags)}
		// Round 0 reads the sequential word groups directly.
		t0 := simd.shuffle(m0, m1, 0, 2, 4, 6)
		t1 := simd.shuffle(m0, m1, 1, 3, 5, 7)
		t2 := simd.shuffle(m2, m3, 6, 0, 2, 4)
		t3 := simd.shuffle(m2, m3, 7, 1, 3, 5)
		round_rows128(&r0, &r1, &r2, &r3, t0, t1, t2, t3, mask)
		m0, m1, m2, m3 = t0, t1, t2, t3
		// Every later round applies the same permutation to the previous
		// four message vectors (BLAKE3's schedule has period 1 after round 0).
		#unroll for _ in 0 ..< 6 {
			b0 := simd.shuffle(m0, m1, 1, 5, 7, 2)
			a1 := simd.shuffle(m0, m2, 3, 6, 0, 0)
			b1 := simd.shuffle(a1, m3, 0, 1, 2, 7)
			a2 := simd.shuffle(m1, m2, 0, 0, 7, 0)
			b2 := simd.shuffle(a2, m3, 4, 1, 2, 5)
			a3 := simd.shuffle(m1, m2, 5, 0, 2, 4)
			b3 := simd.shuffle(a3, m3, 0, 6, 2, 3)
			round_rows128(&r0, &r1, &r2, &r3, b0, b1, b2, b3, mask)
			m0, m1, m2, m3 = b0, b1, b2, b3
		}
		return r0, r1, r2, r3
	}
}

@(private)
@(enable_target_feature=ROW128_FEATURES)
compress_in_place_128 :: proc "contextless" (cv: ^[8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8) {
	when simd.HAS_HARDWARE_SIMD && ODIN_ENDIAN == .Little {
		input := cv^
		r0, r1, r2, r3 := compress_pre_rows128(input, block, block_len, counter, flags)
		lo := simd.bit_xor(r0, r2)
		hi := simd.bit_xor(r1, r3)
		lo_arr := transmute([4]u32)lo
		hi_arr := transmute([4]u32)hi
		cv[0] = lo_arr[0]
		cv[1] = lo_arr[1]
		cv[2] = lo_arr[2]
		cv[3] = lo_arr[3]
		cv[4] = hi_arr[0]
		cv[5] = hi_arr[1]
		cv[6] = hi_arr[2]
		cv[7] = hi_arr[3]
	} else {
		compress_in_place_scalar_bytes(cv, block, block_len, counter, flags)
	}
}

@(private)
@(enable_target_feature=ROW128_FEATURES)
compress_xof_128 :: proc "contextless" (cv: [8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8, out: ^[64]u8) #no_bounds_check {
	when simd.HAS_HARDWARE_SIMD && ODIN_ENDIAN == .Little {
		r0, r1, r2, r3 := compress_pre_rows128(cv, block, block_len, counter, flags)
		cv_lo := V4R{cv[0], cv[1], cv[2], cv[3]}
		cv_hi := V4R{cv[4], cv[5], cv[6], cv[7]}
		lo := simd.bit_xor(r0, r2)
		hi := simd.bit_xor(r1, r3)
		x0 := simd.bit_xor(r2, cv_lo)
		x1 := simd.bit_xor(r3, cv_hi)
		when ODIN_ENDIAN == .Little {
			// Bounds: out is a 64-byte block; stores at 0, 16, 32, 48
			// fill it exactly. Alignment is unaligned-load safe.
			base := uintptr(out)
			intrinsics.unaligned_store((^V4R)(base + 0), lo)
			intrinsics.unaligned_store((^V4R)(base + 16), hi)
			intrinsics.unaligned_store((^V4R)(base + 32), x0)
			intrinsics.unaligned_store((^V4R)(base + 48), x1)
		} else {
			lo_arr := transmute([4]u32)lo
			hi_arr := transmute([4]u32)hi
			x0_arr := transmute([4]u32)x0
			x1_arr := transmute([4]u32)x1
			for i in 0 ..< 4 {
				endian_put_u32(out, i, lo_arr[i])
				endian_put_u32(out, i + 4, hi_arr[i])
				endian_put_u32(out, i + 8, x0_arr[i])
				endian_put_u32(out, i + 12, x1_arr[i])
			}
		}
	} else {
		compress_xof_scalar_bytes(cv, block, block_len, counter, flags, out)
	}
}

// endian_put_u32 stores one little-endian word at word index i of out.
@(private)
endian_put_u32 :: #force_inline proc "contextless" (out: ^[64]u8, i: int, w: u32) #no_bounds_check {
	// Bounds: i is 0..15; offset i*4 is 0..60, inside the 64-byte block.
	out[i * 4 + 0] = u8(w)
	out[i * 4 + 1] = u8(w >> 8)
	out[i * 4 + 2] = u8(w >> 16)
	out[i * 4 + 3] = u8(w >> 24)
}
