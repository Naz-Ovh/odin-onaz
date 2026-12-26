// Shared span kernels for onaz:gfx/canvas.
//
// One set of row kernels covers opaque fill, constant-colour
// translucent fill, opaque copy and per-pixel translucent source
// blend. Every rectangle, rounded-box straight edge, border straight
// edge and bitmap row goes through these instead of its own loop.
// The SIMD paths use SWAR on packed ARGB pixels so the per-channel
// div255 rounding is bit-for-bit the scalar over() result for every
// input colour, premultiplied or not.
package canvas

import "base:intrinsics"
import "core:mem"
import "core:simd"

// FILL_STREAM_MIN_BYTES is the total rectangle size above which opaque
// fills use non-temporal stores on amd64. Tuned against scene cases:
// uncached writes keep large clears from polluting the cache that the
// widgets drawn on top immediately read back.
@(private)
FILL_STREAM_MIN_BYTES :: 8 * 1024 * 1024

// FILL_STREAM_MIN_ROW_BYTES keeps narrow tall rectangles on cached
// stores, where per-row alignment overhead would dominate.
@(private)
FILL_STREAM_MIN_ROW_BYTES :: 512

// span_sfence orders non-temporal stores before later reads by another
// thread or process. Only amd64 emits non-temporal stores. The Odin
// compiler lowers atomic_thread_fence(.Seq_Cst) on amd64 to the mfence
// instruction (verified in the built binary: bytes 0f ae f0), a full
// memory barrier that orders all prior stores, including weakly ordered
// non-temporal/write-combining stores, before later loads and stores.
@(private)
span_sfence :: proc() {
	when ODIN_ARCH == .amd64 {
		intrinsics.atomic_thread_fence(.Seq_Cst)
	}
}

// span_cpu_probe_avx2 queries CPUID for OS-enabled AVX2. Pure CPUID,
// no OS calls, so the package stays OS-agnostic.
when ODIN_ARCH == .amd64 {
	@(private)
	span_cpu_probe_avx2 :: proc() -> bool {
		max_leaf, _, _, _ := intrinsics.x86_cpuid(0, 0)
		if max_leaf < 7 {
			return false
		}
		_, _, ecx1, _ := intrinsics.x86_cpuid(1, 0)
		if (ecx1 & (u32(1) << 27)) == 0 || (ecx1 & (u32(1) << 28)) == 0 {
			return false
		}
		xcr0_lo, _ := intrinsics.x86_xgetbv(0)
		if (xcr0_lo & 0x6) != 0x6 {
			return false
		}
		_, ebx7, _, _ := intrinsics.x86_cpuid(7, 0)
		return (ebx7 & (u32(1) << 5)) != 0
	}
}

// 0 = unknown, 1 = no AVX2, 2 = AVX2. Only atomic load/store access
// this global. Relaxed ordering is correct: the value is a pure cached
// CPUID result with no associated published data.
@(private)
span_avx2_state: u8

@(private)
span_cpu_has_avx2 :: proc() -> bool {
	when ODIN_ARCH == .amd64 {
		state := intrinsics.atomic_load_explicit(&span_avx2_state, .Relaxed)
		if state != 0 {
			return state == 2
		}
		yes := span_cpu_probe_avx2()
		next: u8 = 2 if yes else 1
		intrinsics.atomic_store_explicit(&span_avx2_state, next, .Relaxed)
		return yes
	} else {
		return false
	}
}

// ---- SWAR helpers ----

// swar_div255_4 divides two packed 16-bit channels per u32 lane by 255
// with the same rounding as div255. Bounds: products are <= 65025, so
// +128 stays below 65536 and neither 16-bit half carries into the next.
@(private)
swar_div255_4 :: #force_inline proc(x: simd.u32x4) -> simd.u32x4 {
	V :: simd.u32x4
	x2 := x + V(0x00800080)
	return ((simd.shr(x2 + (simd.shr(x2, V(8)) & V(0x00FF00FF)), V(8)))) & V(0x00FF00FF)
}

// swar_div255_8 is swar_div255_4 on eight u32 lanes.
@(private)
swar_div255_8 :: #force_inline proc(x: simd.u32x8) -> simd.u32x8 {
	V :: simd.u32x8
	x2 := x + V(0x00800080)
	return ((simd.shr(x2 + (simd.shr(x2, V(8)) & V(0x00FF00FF)), V(8)))) & V(0x00FF00FF)
}

// swar_over_4 computes over(dst, src) packed in 4 pixels. Even bytes
// (B, R) sit in the low 16-bit halves, odd bytes (G, A) likewise; the
// final OR reproduces scalar over()'s overlap bits for invalid colours.
@(private)
swar_over_4 :: #force_inline proc(dst_v, src_v: simd.u32x4) -> simd.u32x4 {
	V :: simd.u32x4
	M :: V(0x00FF00FF)
	inv := V(255) - simd.shr(src_v, V(24))
	src_even := src_v & M
	src_odd := simd.shr(src_v, V(8)) & M
	dst_even := (dst_v & M) * inv
	dst_odd := (simd.shr(dst_v, V(8)) & M) * inv
	even := src_even + swar_div255_4(dst_even)
	odd := src_odd + swar_div255_4(dst_odd)
	return even | simd.shl(odd, V(8))
}

// swar_over_8 is swar_over_4 on eight u32 lanes.
@(private)
swar_over_8 :: #force_inline proc(dst_v, src_v: simd.u32x8) -> simd.u32x8 {
	V :: simd.u32x8
	M :: V(0x00FF00FF)
	inv := V(255) - simd.shr(src_v, V(24))
	src_even := src_v & M
	src_odd := simd.shr(src_v, V(8)) & M
	dst_even := (dst_v & M) * inv
	dst_odd := (simd.shr(dst_v, V(8)) & M) * inv
	even := src_even + swar_div255_8(dst_even)
	odd := src_odd + swar_div255_8(dst_odd)
	return even | simd.shl(odd, V(8))
}

// swar_over_const_4 blends a constant source over 4 pixels; the
// source unpack and inverse alpha are hoisted by the caller.
@(private)
swar_over_const_4 :: #force_inline proc(dst_v, src_even, src_odd, inv: simd.u32x4) -> simd.u32x4 {
	V :: simd.u32x4
	M :: V(0x00FF00FF)
	dst_even := (dst_v & M) * inv
	dst_odd := (simd.shr(dst_v, V(8)) & M) * inv
	even := src_even + swar_div255_4(dst_even)
	odd := src_odd + swar_div255_4(dst_odd)
	return even | simd.shl(odd, V(8))
}

// swar_over_const_8 is swar_over_const_4 on eight lanes.
@(private)
swar_over_const_8 :: #force_inline proc(dst_v, src_even, src_odd, inv: simd.u32x8) -> simd.u32x8 {
	V :: simd.u32x8
	M :: V(0x00FF00FF)
	dst_even := (dst_v & M) * inv
	dst_odd := (simd.shr(dst_v, V(8)) & M) * inv
	even := src_even + swar_div255_8(dst_even)
	odd := src_odd + swar_div255_8(dst_odd)
	return even | simd.shl(odd, V(8))
}

// ---- opaque fill ----

// fill_solid_vec4 overwrites dst with color using 4x-unrolled u32x4
// stores. Bounds: each store at byte offset i*4+0..48 covers its vector
// inside the loop guard i+16 <= len(dst).
@(private)
fill_solid_vec4 :: proc(dst: []u32, color: u32) #no_bounds_check {
	V :: simd.u32x4
	n := len(dst)
	if n <= 0 {
		return
	}
	base := uintptr(raw_data(dst))
	val := V(color)
	i := 0
	for ; i + 16 <= n; i += 16 {
		intrinsics.unaligned_store((^V)(base + uintptr(i) * 4), val)
		intrinsics.unaligned_store((^V)(base + uintptr(i) * 4 + 16), val)
		intrinsics.unaligned_store((^V)(base + uintptr(i) * 4 + 32), val)
		intrinsics.unaligned_store((^V)(base + uintptr(i) * 4 + 48), val)
	}
	for ; i + 4 <= n; i += 4 {
		intrinsics.unaligned_store((^V)(base + uintptr(i) * 4), val)
	}
	for ; i < n; i += 1 {
		dst[i] = color
	}
}

// fill_solid_vec8 is the AVX2 path for fill_solid_vec4. Bounds: the
// same i+32 <= n loop guard keeps every 32-byte store in the slice.
when ODIN_ARCH == .amd64 {
	@(private, enable_target_feature = "avx2")
	fill_solid_vec8 :: proc(dst: []u32, color: u32) #no_bounds_check {
		V :: simd.u32x8
		n := len(dst)
		if n <= 0 {
			return
		}
		base := uintptr(raw_data(dst))
		val := V(color)
		i := 0
		for ; i + 32 <= n; i += 32 {
			intrinsics.unaligned_store((^V)(base + uintptr(i) * 4), val)
			intrinsics.unaligned_store((^V)(base + uintptr(i) * 4 + 32), val)
			intrinsics.unaligned_store((^V)(base + uintptr(i) * 4 + 64), val)
			intrinsics.unaligned_store((^V)(base + uintptr(i) * 4 + 96), val)
		}
		for ; i + 8 <= n; i += 8 {
			intrinsics.unaligned_store((^V)(base + uintptr(i) * 4), val)
		}
		for ; i < n; i += 1 {
			dst[i] = color
		}
	}
}

// span_fill_solid overwrites one row.
@(private)
span_fill_solid :: #force_inline proc(dst: []u32, color: u32) {
	if len(dst) <= 8 {
		for &pixel in dst {
			pixel = color
		}
		return
	}
	when simd.HAS_HARDWARE_SIMD {
		when ODIN_ARCH == .amd64 {
			if span_cpu_has_avx2() {
				fill_solid_vec8(dst, color)
				return
			}
		}
		fill_solid_vec4(dst, color)
	} else {
		for &pixel in dst {
			pixel = color
		}
	}
}

// fill_solid_stream_vec4 overwrites dst with 16-byte non-temporal
// stores after aligning to 16 bytes. Bounds: head/tail scalar loops
// cover the whole slice; aligned stores are at base+i*4 with 16-byte
// alignment and i+4 <= n.
@(private)
fill_solid_stream_vec4 :: proc(dst: []u32, color: u32) #no_bounds_check {
	V :: simd.u32x4
	n := len(dst)
	if n <= 0 {
		return
	}
	base := uintptr(raw_data(dst))
	head := min(int((16 - (base & 15)) & 15) / 4, n)
	for i in 0 ..< head {
		dst[i] = color
	}
	val := V(color)
	i := head
	for ; i + 4 <= n; i += 4 {
		intrinsics.non_temporal_store((^V)(base + uintptr(i) * 4), val)
	}
	for ; i < n; i += 1 {
		dst[i] = color
	}
}

// fill_solid_stream_vec8 overwrites dst with 32-byte non-temporal
// stores after aligning to 32 bytes. Bounds: head/tail scalar loops
// cover the rest; aligned stores sit at base+i*4 with i+8 <= n.
when ODIN_ARCH == .amd64 {
	@(private, enable_target_feature = "avx2")
	fill_solid_stream_vec8 :: proc(dst: []u32, color: u32) #no_bounds_check {
		V :: simd.u32x8
		n := len(dst)
		if n <= 0 {
			return
		}
		base := uintptr(raw_data(dst))
		head := min(int((32 - (base & 31)) & 31) / 4, n)
		for i in 0 ..< head {
			dst[i] = color
		}
		val := V(color)
		i := head
		for ; i + 8 <= n; i += 8 {
			intrinsics.non_temporal_store((^V)(base + uintptr(i) * 4), val)
		}
		for ; i < n; i += 1 {
			dst[i] = color
		}
	}
}

// span_fill_solid_rect fills a clipped rectangle, switching to
// non-temporal stores for large areas on amd64 and fencing once after
// all rows. Bounds: callers pass bounds clipped to the canvas and
// canvas_make guarantees len(pixels) >= stride*height; x..x+w and
// y..y+h are then inside that slice. Short rows use direct stores
// rather than per-row kernel setup.
@(private)
span_fill_solid_rect :: proc(pixels: []u32, stride, x, y, w, h: i32, color: u32) #no_bounds_check {
	if w <= 0 || h <= 0 {
		return
	}
	if w <= 8 {
		base := uintptr(raw_data(pixels)) + (uintptr(y) * uintptr(stride) + uintptr(x)) * 4
		step := uintptr(stride) * 4
		if w == 1 {
			for _ in 0 ..< h {
				ptr := (^u32)(base)
				ptr^ = color
				base += step
			}
			return
		}
		for _ in 0 ..< h {
			ptr := ([^]u32)(base)
			for dx in 0 ..< int(w) {
				ptr[dx] = color
			}
			base += step
		}
		return
	}
	total := i64(w) * i64(h) * 4
	stream :=
		ODIN_ARCH == .amd64 && total >= FILL_STREAM_MIN_BYTES && i64(w) * 4 >= FILL_STREAM_MIN_ROW_BYTES
	if stream {
		when ODIN_ARCH == .amd64 {
			avx := span_cpu_has_avx2()
			for row in y ..< y + h {
				dst := pixels[int(row) * int(stride) + int(x):][:int(w)]
				if avx {
					fill_solid_stream_vec8(dst, color)
				} else {
					fill_solid_stream_vec4(dst, color)
				}
			}
			span_sfence()
			return
		}
	}
	when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
		avx := span_cpu_has_avx2()
		for row in y ..< y + h {
			dst := pixels[int(row) * int(stride) + int(x):][:int(w)]
			if avx {
				fill_solid_vec8(dst, color)
			} else {
				fill_solid_vec4(dst, color)
			}
		}
	} else {
		for row in y ..< y + h {
			dst := pixels[int(row) * int(stride) + int(x):][:int(w)]
			span_fill_solid(dst, color)
		}
	}
}

// ---- translucent constant-colour fill ----

// fill_over_const_vec4 blends a constant source over dst. Bounds: the
// load/store pair at base+i*4 needs i+4 <= n; tail covers the rest.
@(private)
fill_over_const_vec4 :: proc(dst: []u32, color: u32) #no_bounds_check {
	V :: simd.u32x4
	M :: V(0x00FF00FF)
	n := len(dst)
	if n <= 0 {
		return
	}
	base := uintptr(raw_data(dst))
	src_v := V(color)
	inv := V(255 - (color >> 24))
	src_even := src_v & M
	src_odd := simd.shr(src_v, V(8)) & M
	i := 0
	for ; i + 4 <= n; i += 4 {
		addr := (^V)(base + uintptr(i) * 4)
		dst_v := intrinsics.unaligned_load(addr)
		intrinsics.unaligned_store(addr, swar_over_const_4(dst_v, src_even, src_odd, inv))
	}
	for ; i < n; i += 1 {
		dst[i] = over(dst[i], color)
	}
}

// fill_over_const_vec8 is the AVX2 path for fill_over_const_vec4.
// Bounds: every load/store pair is guarded by i+8 <= n or i+4 <= n.
when ODIN_ARCH == .amd64 {
	@(private, enable_target_feature = "avx2")
	fill_over_const_vec8 :: proc(dst: []u32, color: u32) #no_bounds_check {
		V :: simd.u32x8
		M :: V(0x00FF00FF)
		n := len(dst)
		if n <= 0 {
			return
		}
		base := uintptr(raw_data(dst))
		src_v := V(color)
		inv := V(255 - (color >> 24))
		src_even := src_v & M
		src_odd := simd.shr(src_v, V(8)) & M
		i := 0
		for ; i + 8 <= n; i += 8 {
			addr := (^V)(base + uintptr(i) * 4)
			dst_v := intrinsics.unaligned_load(addr)
			intrinsics.unaligned_store(addr, swar_over_const_8(dst_v, src_even, src_odd, inv))
		}
		if i + 4 <= n {
			addr := (^simd.u32x4)(base + uintptr(i) * 4)
			dst_v := intrinsics.unaligned_load(addr)
			intrinsics.unaligned_store(addr, swar_over_4(dst_v, simd.u32x4(color)))
			i += 4
		}
		for ; i < n; i += 1 {
			dst[i] = over(dst[i], color)
		}
	}
}

// span_fill_over blends one constant source row. The SWAR arithmetic
// is exact for every alpha, including 0 and 255.
@(private)
span_fill_over :: #force_inline proc(dst: []u32, color: u32) {
	if len(dst) < 4 {
		for &pixel in dst {
			pixel = over(pixel, color)
		}
		return
	}
	when simd.HAS_HARDWARE_SIMD {
		when ODIN_ARCH == .amd64 {
			if span_cpu_has_avx2() {
				fill_over_const_vec8(dst, color)
				return
			}
		}
		fill_over_const_vec4(dst, color)
	} else {
		for &pixel in dst {
			pixel = over(pixel, color)
		}
	}
}

// span_fill_over_rect blends a constant translucent colour over a
// clipped rectangle, one shared kernel per row. Bounds: callers pass
// clipped canvas bounds and canvas_make validates stride*height, so
// every touched index is in pixels. Short rows blend directly.
@(private)
span_fill_over_rect :: proc(pixels: []u32, stride, x, y, w, h: i32, color: u32) #no_bounds_check {
	if w <= 0 || h <= 0 {
		return
	}
	if w < 8 {
		base := uintptr(raw_data(pixels)) + (uintptr(y) * uintptr(stride) + uintptr(x)) * 4
		step := uintptr(stride) * 4
		if w == 1 {
			for _ in 0 ..< h {
				ptr := (^u32)(base)
				ptr^ = over(ptr^, color)
				base += step
			}
			return
		}
		blocks := w >= 4 && simd.HAS_HARDWARE_SIMD
		src_v := simd.u32x4(color)
		for _ in 0 ..< h {
			ptr := ([^]u32)(base)
			dx := 0
			if blocks {
				addr := (^simd.u32x4)(base) // w >= 4 keeps the 16 bytes in the row
				dst_v := intrinsics.unaligned_load(addr)
				intrinsics.unaligned_store(addr, swar_over_4(dst_v, src_v))
				dx = 4
			}
			for ; dx < int(w); dx += 1 {
				ptr[dx] = over(ptr[dx], color)
			}
			base += step
		}
		return
	}
	when simd.HAS_HARDWARE_SIMD && ODIN_ARCH == .amd64 {
		avx := span_cpu_has_avx2()
		for row in y ..< y + h {
			dst := pixels[int(row) * int(stride) + int(x):][:int(w)]
			if avx {
				fill_over_const_vec8(dst, color)
			} else {
				fill_over_const_vec4(dst, color)
			}
		}
	} else {
		for row in y ..< y + h {
			dst := pixels[int(row) * int(stride) + int(x):][:int(w)]
			span_fill_over(dst, color)
		}
	}
}

// ---- rect copy ----

// copy_rect_pixels copies src_rect from src into dst_rect of dst, safe
// for overlapping in-place moves via mem.copy (single call when full
// contiguous rows match).
copy_rect_pixels :: proc(src, dst: ^Canvas, src_rect, dst_rect: Rect) {
	if src == nil || dst == nil {
		return
	}
	w := min(src_rect.w, dst_rect.w)
	h := min(src_rect.h, dst_rect.h)
	if w <= 0 || h <= 0 || src_rect.x < 0 || src_rect.y < 0 || dst_rect.x < 0 || dst_rect.y < 0 {
		return
	}
	if src.stride < src.width || dst.stride < dst.width {
		return
	}
	if i64(src_rect.x) + i64(w) > i64(src.width) || i64(src_rect.y) + i64(h) > i64(src.height) ||
	   i64(dst_rect.x) + i64(w) > i64(dst.width) || i64(dst_rect.y) + i64(h) > i64(dst.height) {
		return
	}
	if i64(len(src.pixels)) < i64(src.stride) * i64(src.height) ||
	   i64(len(dst.pixels)) < i64(dst.stride) * i64(dst.height) {
		return
	}
	sstride := int(src.stride)
	dstride := int(dst.stride)
	row_bytes := int(w) * size_of(u32)
	if w == src.width && src.stride == w && dst.stride == w && src_rect.x == 0 && dst_rect.x == 0 {
		so := int(src_rect.y) * sstride
		do_off := int(dst_rect.y) * dstride
		mem.copy(&dst.pixels[do_off], &src.pixels[so], int(h) * row_bytes)
		return
	}
	same_buf := raw_data(src.pixels) == raw_data(dst.pixels)
	reverse := same_buf && dst_rect.y > src_rect.y
	for step in 0 ..< int(h) {
		row := int(h) - 1 - step if reverse else step
		so := (int(src_rect.y) + row) * sstride + int(src_rect.x)
		do_off := (int(dst_rect.y) + row) * dstride + int(dst_rect.x)
		mem.copy(&dst.pixels[do_off], &src.pixels[so], row_bytes)
	}
}
