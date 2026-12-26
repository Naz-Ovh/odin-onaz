// Per-pixel translucent source span kernels for onaz:gfx/canvas.
package canvas

import "base:intrinsics"
import "core:simd"

// blend_over_scalar composites equal-length source rows with the
// legacy alpha-0 skip and alpha-255 copy semantics. Bounds: callers
// pass src and dst of the same length; no aliasing outside that pair.
@(private)
blend_over_scalar :: #force_inline proc(dst, src: []u32) #no_bounds_check {
	for i in 0 ..< len(dst) {
		a := src[i] >> 24
		if a == 255 {
			dst[i] = src[i]
		} else if a != 0 {
			dst[i] = over(dst[i], src[i])
		}
	}
}

// ---- per-pixel source over ----

// blend_over_vec4 composites translucent source pixels over dst.
// Chunks whose source alpha is all 255 copy directly; chunks all zero
// leave dst untouched. Other chunks use the bit-exact SWAR over.
// Bounds: i+4 <= n guards each 16-byte load/store; tail is scalar.
@(private)
blend_over_vec4 :: proc(dst, src: []u32) #no_bounds_check {
	V :: simd.u32x4
	n := len(dst)
	if n <= 0 {
		return
	}
	dbase := uintptr(raw_data(dst))
	sbase := uintptr(raw_data(src))
	i := 0
	for ; i + 4 <= n; i += 4 {
		off := uintptr(i) * 4
		saddr := (^V)(sbase + off)
		src_v := intrinsics.unaligned_load(saddr)
		alphas := simd.shr(src_v, V(24))
		if simd.reduce_min(alphas) == 255 {
			intrinsics.unaligned_store((^V)(dbase + off), src_v)
			continue
		}
		if simd.reduce_max(alphas) == 0 {
			continue
		}
		daddr := (^V)(dbase + off)
		dst_v := intrinsics.unaligned_load(daddr)
		// Alpha-0 source pixels are a no-op even when their RGB is not
		// premultiplied; zero those lanes before the SWAR over.
		src_eff := src_v & simd.lanes_ne(alphas, V(0))
		intrinsics.unaligned_store(daddr, swar_over_4(dst_v, src_eff))
	}
	for ; i < n; i += 1 {
		a := src[i] >> 24
		if a == 255 {
			dst[i] = src[i]
		} else if a != 0 {
			dst[i] = over(dst[i], src[i])
		}
	}
}

// blend_over_vec8 is the AVX2 path for blend_over_vec4. Bounds:
// i+8 <= n and i+4 <= n guard the loads/stores; tail is scalar.
when ODIN_ARCH == .amd64 {
	@(private, enable_target_feature = "avx2")
	blend_over_vec8 :: proc(dst, src: []u32) #no_bounds_check {
		V :: simd.u32x8
		n := len(dst)
		if n <= 0 {
			return
		}
		dbase := uintptr(raw_data(dst))
		sbase := uintptr(raw_data(src))
		i := 0
		for ; i + 8 <= n; i += 8 {
			off := uintptr(i) * 4
			saddr := (^V)(sbase + off)
			src_v := intrinsics.unaligned_load(saddr)
			alphas := simd.shr(src_v, V(24))
			if simd.reduce_min(alphas) == 255 {
				intrinsics.unaligned_store((^V)(dbase + off), src_v)
				continue
			}
			if simd.reduce_max(alphas) == 0 {
				continue
			}
			daddr := (^V)(dbase + off)
			dst_v := intrinsics.unaligned_load(daddr)
			src_eff := src_v & simd.lanes_ne(alphas, V(0))
			intrinsics.unaligned_store(daddr, swar_over_8(dst_v, src_eff))
		}
		if i + 4 <= n {
			off := uintptr(i) * 4
			src_v := intrinsics.unaligned_load((^simd.u32x4)(sbase + off))
			alphas := simd.shr(src_v, simd.u32x4(24))
			daddr := (^simd.u32x4)(dbase + off)
			dst_v := intrinsics.unaligned_load(daddr)
			src_eff := src_v & simd.lanes_ne(alphas, simd.u32x4(0))
			intrinsics.unaligned_store(daddr, swar_over_4(dst_v, src_eff))
			i += 4
		}
		for ; i < n; i += 1 {
			a := src[i] >> 24
			if a == 255 {
				dst[i] = src[i]
			} else if a != 0 {
				dst[i] = over(dst[i], src[i])
			}
		}
	}
}

// span_blend_over composites a row of translucent source pixels.
@(private)
span_blend_over :: proc(dst, src: []u32) {
	when simd.HAS_HARDWARE_SIMD {
		when ODIN_ARCH == .amd64 {
			if span_cpu_has_avx2() {
				blend_over_vec8(dst, src)
				return
			}
		}
		blend_over_vec4(dst, src)
	} else {
		for i in 0 ..< len(dst) {
			a := src[i] >> 24
			if a == 255 {
				dst[i] = src[i]
			} else if a != 0 {
				dst[i] = over(dst[i], src[i])
			}
		}
	}
}
