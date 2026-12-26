// SIMD A8 coverage mask blending kernels for onaz:gfx/canvas.
//
// Composites a row of A8 coverage values against a constant premultiplied
// ARGB colour using SWAR arithmetic that matches scalar
// over(dst, scale(u32(color), cov)) bit-for-bit for every input pixel,
// colour, and coverage value.
package canvas

import "base:intrinsics"
import "core:simd"

// blend_mask_scalar blends a short span or tail of A8 mask bytes.
// Bounds: callers assert len(mask) >= len(dst), so every index i in
// 0..<len(dst) is valid for both dst and mask.
@(private)
blend_mask_scalar :: #force_inline proc(dst: []u32, mask: []u8, src: u32) #no_bounds_check {
	src_opaque := (src >> 24) == 255
	for i in 0 ..< len(dst) {
		cov := u32(mask[i])
		if cov == 0 {
			continue
		}
		if cov == 255 && src_opaque {
			dst[i] = src
		} else {
			dst[i] = over(dst[i], scale(src, cov))
		}
	}
}

// blend_mask_load_cov4 widens four contiguous mask bytes into u32x4 lanes.
// Bounds: callers guarantee i+4 <= len(mask) before invoking.
@(private)
blend_mask_load_cov4 :: #force_inline proc(mask: []u8, i: int) -> simd.u32x4 #no_bounds_check {
	return simd.u32x4{u32(mask[i]), u32(mask[i + 1]), u32(mask[i + 2]), u32(mask[i + 3])}
}

// blend_mask_load_cov8 widens eight contiguous mask bytes into u32x8 lanes.
// Bounds: callers guarantee i+8 <= len(mask) before invoking.
@(private)
blend_mask_load_cov8 :: #force_inline proc(mask: []u8, i: int) -> simd.u32x8 #no_bounds_check {
	return simd.u32x8{
		u32(mask[i]), u32(mask[i + 1]), u32(mask[i + 2]), u32(mask[i + 3]),
		u32(mask[i + 4]), u32(mask[i + 5]), u32(mask[i + 6]), u32(mask[i + 7]),
	}
}

// blend_mask_vec4 blends an A8 mask row over dst in 4-pixel SIMD chunks.
// Bounds: callers assert len(mask) >= len(dst); i+4 <= n guards every
// 16-byte dst load/store and 4-byte mask load, and tail is scalar.
@(private)
blend_mask_vec4 :: proc(dst: []u32, mask: []u8, color: Color) #no_bounds_check {
	V :: simd.u32x4
	n := len(dst)
	if n <= 0 {
		return
	}
	src := u32(color)
	src_opaque := (src >> 24) == 255
	src_v := V(src)
	src_even := V(src & 0x00FF00FF)
	src_odd := V((src >> 8) & 0x00FF00FF)
	dbase := uintptr(raw_data(dst))
	mbase := uintptr(raw_data(mask))
	i := 0
	for ; i + 4 <= n; i += 4 {
		raw4 := intrinsics.unaligned_load((^u32)(mbase + uintptr(i)))
		if raw4 == 0 {
			continue
		}
		daddr := (^V)(dbase + uintptr(i) * 4)
		if src_opaque && raw4 == 0xFFFF_FFFF {
			intrinsics.unaligned_store(daddr, src_v)
			continue
		}
		cov := blend_mask_load_cov4(mask, i)
		scaled_even := swar_div255_4(src_even * cov)
		scaled_odd := swar_div255_4(src_odd * cov)
		inv := V(255) - simd.shr(scaled_odd, V(16))
		dst_v := intrinsics.unaligned_load(daddr)
		intrinsics.unaligned_store(daddr, swar_over_const_4(dst_v, scaled_even, scaled_odd, inv))
	}
	for ; i < n; i += 1 {
		cov := u32(mask[i])
		if cov == 0 {
			continue
		}
		if cov == 255 && src_opaque {
			dst[i] = src
		} else {
			dst[i] = over(dst[i], scale(src, cov))
		}
	}
}

// blend_mask_vec8 is the AVX2 8-pixel path for blend_mask_vec4.
// Bounds: callers assert len(mask) >= len(dst); i+8 <= n and i+4 <= n
// guard every vector dst load/store and mask load, and tail is scalar.
when ODIN_ARCH == .amd64 {
	@(private, enable_target_feature = "avx2")
	blend_mask_vec8 :: proc(dst: []u32, mask: []u8, color: Color) #no_bounds_check {
		V :: simd.u32x8
		n := len(dst)
		if n <= 0 {
			return
		}
		src := u32(color)
		src_opaque := (src >> 24) == 255
		src_v := V(src)
		src_even := V(src & 0x00FF00FF)
		src_odd := V((src >> 8) & 0x00FF00FF)
		dbase := uintptr(raw_data(dst))
		mbase := uintptr(raw_data(mask))
		i := 0
		for ; i + 8 <= n; i += 8 {
			raw8 := intrinsics.unaligned_load((^u64)(mbase + uintptr(i)))
			if raw8 == 0 {
				continue
			}
			daddr := (^V)(dbase + uintptr(i) * 4)
			if src_opaque && raw8 == 0xFFFF_FFFF_FFFF_FFFF {
				intrinsics.unaligned_store(daddr, src_v)
				continue
			}
			cov := blend_mask_load_cov8(mask, i)
			scaled_even := swar_div255_8(src_even * cov)
			scaled_odd := swar_div255_8(src_odd * cov)
			inv := V(255) - simd.shr(scaled_odd, V(16))
			dst_v := intrinsics.unaligned_load(daddr)
			intrinsics.unaligned_store(daddr, swar_over_const_8(dst_v, scaled_even, scaled_odd, inv))
		}
		if i + 4 <= n {
			raw4 := intrinsics.unaligned_load((^u32)(mbase + uintptr(i)))
			if raw4 != 0 {
				V4 :: simd.u32x4
				daddr := (^V4)(dbase + uintptr(i) * 4)
				if src_opaque && raw4 == 0xFFFF_FFFF {
					intrinsics.unaligned_store(daddr, V4(src))
				} else {
					cov4 := blend_mask_load_cov4(mask, i)
					se4 := swar_div255_4(V4(src & 0x00FF00FF) * cov4)
					so4 := swar_div255_4(V4((src >> 8) & 0x00FF00FF) * cov4)
					inv4 := V4(255) - simd.shr(so4, V4(16))
					dst_v := intrinsics.unaligned_load(daddr)
					intrinsics.unaligned_store(daddr, swar_over_const_4(dst_v, se4, so4, inv4))
				}
			}
			i += 4
		}
		for ; i < n; i += 1 {
			cov := u32(mask[i])
			if cov == 0 {
				continue
			}
			if cov == 255 && src_opaque {
				dst[i] = src
			} else {
				dst[i] = over(dst[i], scale(src, cov))
			}
		}
	}
}

// span_blend_mask_avx blends an A8 mask row using a caller-hoisted AVX2 flag.
@(private)
span_blend_mask_avx :: #force_inline proc(dst: []u32, mask: []u8, color: Color, use_avx2: bool) {
	n := len(dst)
	if n <= 0 {
		return
	}
	assert(len(mask) >= n)
	src := u32(color)
	if src == 0 {
		return
	}
	if n < 4 {
		blend_mask_scalar(dst, mask, src)
		return
	}
	when simd.HAS_HARDWARE_SIMD {
		when ODIN_ARCH == .amd64 {
			if use_avx2 {
				blend_mask_vec8(dst, mask, color)
				return
			}
		}
		blend_mask_vec4(dst, mask, color)
	} else {
		blend_mask_scalar(dst, mask, src)
	}
}

// span_blend_mask blends an A8 coverage mask row over dst with color.
span_blend_mask :: proc(dst: []u32, mask: []u8, color: Color) {
	span_blend_mask_avx(dst, mask, color, span_cpu_has_avx2())
}
