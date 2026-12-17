// VP8 YUV planes, loop filter, ALPH plane decode/unfilter and SIMD YUV->RGBA.
package webp

import "base:runtime"
import "base:intrinsics"
import "core:simd"

YUV :: struct {
	width:      u32,
	height:     u32,
	y:          []u8,
	u:          []u8,
	v:          []u8,
	y_stride:   int,
	uv_stride:  int,
	y_origin:   int,
	uv_origin:  int,
	allocator:  runtime.Allocator,
}

@(private)
vp8_yuv_destroy :: proc(y: ^YUV) {
	if y == nil { return }
	if y.y != nil { delete(y.y, y.allocator) }
	if y.u != nil { delete(y.u, y.allocator) }
	if y.v != nil { delete(y.v, y.allocator) }
	y^ = {}
}

@(private, require_results)
vp8_yuv_create :: proc(width, height: u32, allocator: runtime.Allocator) -> (out: YUV, err: Error) {
	mb_cols := int((width + 15) / 16)
	mb_rows := int((height + 15) / 16)
	y_stride := mb_cols*16 + 32
	y_h := mb_rows*16 + 32
	uv_stride := mb_cols*8 + 16
	uv_h := mb_rows*8 + 16
	y_sz := u64(y_stride) * u64(y_h)
	uv_sz := u64(uv_stride) * u64(uv_h)
	if y_sz > u64(max(int)) || uv_sz > u64(max(int)) {
		return {}, .Dimensions_Too_Large
	}
	y_buf, yerr := make([]u8, int(y_sz), allocator)
	if yerr != nil { return {}, .Out_Of_Memory }
	u_buf, uerr := make([]u8, int(uv_sz), allocator)
	if uerr != nil { delete(y_buf, allocator); return {}, .Out_Of_Memory }
	v_buf, verr := make([]u8, int(uv_sz), allocator)
	if verr != nil {
		delete(y_buf, allocator)
		delete(u_buf, allocator)
		return {}, .Out_Of_Memory
	}
	return YUV{
		width = width, height = height,
		y = y_buf, u = u_buf, v = v_buf,
		y_stride = y_stride, uv_stride = uv_stride,
		y_origin = 16*y_stride + 16,
		uv_origin = 8*uv_stride + 8,
		allocator = allocator,
	}, .None
}

// ---- Loop filter ----

@(private, require_results)
lf_sat8 :: #force_inline proc "contextless" (x: int) -> int {
	if x < -128 { return -128 }
	if x > 127 { return 127 }
	return x
}

@(private, require_results)
lf_satu8 :: #force_inline proc "contextless" (x: int) -> u8 {
	if x < 0 { return 0 }
	if x > 255 { return 255 }
	return u8(x)
}

@(private, require_results)
lf_abs :: #force_inline proc "contextless" (x: int) -> int {
	return x < 0 ? -x : x
}

@(private, require_results)
lf_simple_ok :: #force_inline proc (p: [^]u8, st, limit: int) -> bool {
	return lf_abs(int(p[-st]) - int(p[0]))*2 + (lf_abs(int(p[-2*st]) - int(p[st])) >> 1) <= limit
}

@(private, require_results)
lf_high_var :: #force_inline proc (p: [^]u8, st, hev: int) -> bool {
	return lf_abs(int(p[-2*st]) - int(p[-st])) > hev ||
		lf_abs(int(p[st]) - int(p[0])) > hev
}

@(private, require_results)
lf_normal_ok :: proc(p: [^]u8, st, edge_limit, interior: int) -> bool {
	if !lf_simple_ok(p, st, 2*edge_limit + interior) { return false }
	I := interior
	return lf_abs(int(p[-4*st]) - int(p[-3*st])) <= I &&
		lf_abs(int(p[-3*st]) - int(p[-2*st])) <= I &&
		lf_abs(int(p[-2*st]) - int(p[-st])) <= I &&
		lf_abs(int(p[3*st]) - int(p[2*st])) <= I &&
		lf_abs(int(p[2*st]) - int(p[st])) <= I &&
		lf_abs(int(p[st]) - int(p[0])) <= I
}

@(private)
lf_common :: proc(p: [^]u8, st: int, use_outer: bool) {
	p0 := int(p[-st])
	p1 := int(p[-2*st])
	q0 := int(p[0])
	q1 := int(p[st])
	a := 3*(q0 - p0)
	if use_outer { a += lf_sat8(p1 - q1) }
	a = lf_sat8(a)
	f1v := a + 4
	if f1v > 127 { f1v = 127 }
	f2v := a + 3
	if f2v > 127 { f2v = 127 }
	f1 := f1v >> 3
	f2 := f2v >> 3
	p[-st] = lf_satu8(p0 + f2)
	p[0] = lf_satu8(q0 - f1)
	if !use_outer {
		a2 := (f1 + 1) >> 1
		p[-2*st] = lf_satu8(p1 + a2)
		p[st] = lf_satu8(q1 - a2)
	}
}

@(private)
lf_mb_edge :: proc(p: [^]u8, st: int) {
	p0 := int(p[-st])
	p1 := int(p[-2*st])
	q0 := int(p[0])
	q1 := int(p[st])
	w := lf_sat8(lf_sat8(p1 - q1) + 3*(q0 - p0))
	a := (27*w + 63) >> 7
	p[-st] = lf_satu8(p0 + a)
	p[0] = lf_satu8(q0 - a)
	a = (18*w + 63) >> 7
	p[-2*st] = lf_satu8(p1 + a)
	p[st] = lf_satu8(q1 - a)
	a = (9*w + 63) >> 7
	p[-3*st] = lf_satu8(int(p[-3*st]) + a)
	p[2*st] = lf_satu8(int(p[2*st]) - a)
}

@(private)
lf_mb_v :: proc(src: [^]u8, plane_stride, edge_limit, interior, hev, size: int) {
	s := src
	for _ in 0 ..< 8*size {
		if lf_normal_ok(s, 1, edge_limit, interior) {
			if lf_high_var(s, 1, hev) { lf_common(s, 1, true) } else { lf_mb_edge(s, 1) }
		}
		s = ptr_u8(s, plane_stride)
	}
}

@(private)
lf_sub_v :: proc(src: [^]u8, plane_stride, edge_limit, interior, hev, size: int) {
	s := src
	for _ in 0 ..< 8*size {
		if lf_normal_ok(s, 1, edge_limit, interior) {
			lf_common(s, 1, lf_high_var(s, 1, hev))
		}
		s = ptr_u8(s, plane_stride)
	}
}

@(private)
lf_mb_h :: proc(src: [^]u8, str, edge_limit, interior, hev, size: int) {
	s := src
	for _ in 0 ..< 8*size {
		if lf_normal_ok(s, str, edge_limit, interior) {
			if lf_high_var(s, str, hev) { lf_common(s, str, true) } else { lf_mb_edge(s, str) }
		}
		s = ptr_u8(s, 1)
	}
}

@(private)
lf_sub_h :: proc(src: [^]u8, str, edge_limit, interior, hev, size: int) {
	s := src
	for _ in 0 ..< 8*size {
		if lf_normal_ok(s, str, edge_limit, interior) {
			lf_common(s, str, lf_high_var(s, str, hev))
		}
		s = ptr_u8(s, 1)
	}
}

@(private)
lf_simple_v :: proc(src: [^]u8, plane_stride, limit: int) {
	s := src
	for _ in 0 ..< 16 {
		if lf_simple_ok(s, 1, limit) { lf_common(s, 1, true) }
		s = ptr_u8(s, plane_stride)
	}
}

@(private)
lf_simple_h :: proc(src: [^]u8, str, limit: int) {
	s := src
	for _ in 0 ..< 16 {
		if lf_simple_ok(s, str, limit) { lf_common(s, str, true) }
		s = ptr_u8(s, 1)
	}
}

@(private, require_results)
vp8_filter_params :: proc(hdr: ^VP8_Loopfilter_Hdr, seg: ^VP8_Segment_Hdr, mb: ^VP8_MB_Info) -> (edge_limit, interior, hev: int) {
	fl := int(hdr.level)
	if seg.enabled {
		if !seg.abs { fl += int(seg.lf_level[mb.segment_id]) } else { fl = int(seg.lf_level[mb.segment_id]) }
	}
	if fl > 63 { fl = 63 } else if fl < 0 { fl = 0 }
	if hdr.delta_enabled {
		fl += int(hdr.ref_delta[0])
		if mb.y_mode == 4 { fl += int(hdr.mode_delta[0]) }
	}
	if fl > 63 { fl = 63 } else if fl < 0 { fl = 0 }
	interior = fl
	if hdr.sharpness != 0 {
		interior >>= uint(2 if hdr.sharpness > 4 else 1)
		lim := 9 - int(hdr.sharpness)
		if interior > lim { interior = lim }
	}
	if interior < 1 { interior = 1 }
	hev = fl >= 15 ? 1 : 0
	if fl >= 40 { hev += 1 }
	return fl, interior, hev
}

// vp8_loopfilter_row filters all macroblocks of one completed row in place.
@(private)
vp8_loopfilter_row :: proc(yuv: ^YUV, grid: []VP8_MB_Info, gw, row, mb_cols: int, hdr: ^VP8_Loopfilter_Hdr, seg: ^VP8_Segment_Hdr) {
	if hdr.level == 0 { return }
	yrow := yuv.y_origin + row*16*yuv.y_stride
	urow := yuv.uv_origin + row*8*yuv.uv_stride
	vrow := yuv.uv_origin + row*8*yuv.uv_stride
	is_simple := hdr.use_simple
	for col in 0 ..< mb_cols {
		mb := &grid[(row+1)*gw + col + 1]
		el, il, hev := vp8_filter_params(hdr, seg, mb)
		if el != 0 {
			y := vp8_ptr(yuv.y, yrow + col*16)
			u := vp8_ptr(yuv.u, urow + col*8)
			v := vp8_ptr(yuv.v, vrow + col*8)
			if is_simple {
				sub := mb.has_coeff || mb.y_mode == 4
				mb_limit := (el + 2)*2 + il
				b_limit := el*2 + il
				if col > 0 { lf_simple_v(y, yuv.y_stride, mb_limit) }
				if sub {
					lf_simple_v(ptr_u8(y, 4), yuv.y_stride, b_limit)
					lf_simple_v(ptr_u8(y, 8), yuv.y_stride, b_limit)
					lf_simple_v(ptr_u8(y, 12), yuv.y_stride, b_limit)
				}
				if row > 0 { lf_simple_h(y, yuv.y_stride, mb_limit) }
				if sub {
					lf_simple_h(ptr_u8(y, 4*yuv.y_stride), yuv.y_stride, b_limit)
					lf_simple_h(ptr_u8(y, 8*yuv.y_stride), yuv.y_stride, b_limit)
					lf_simple_h(ptr_u8(y, 12*yuv.y_stride), yuv.y_stride, b_limit)
				}
				continue
			}
			if col > 0 {
				lf_mb_v(y, yuv.y_stride, el + 2, il, hev, 2)
				lf_mb_v(u, yuv.uv_stride, el + 2, il, hev, 1)
				lf_mb_v(v, yuv.uv_stride, el + 2, il, hev, 1)
			}
			sub := mb.has_coeff || mb.y_mode == 4
			if sub {
				for off in ([3]int{4, 8, 12}) {
					lf_sub_v(ptr_u8(y, off), yuv.y_stride, el, il, hev, 2)
				}
				lf_sub_v(ptr_u8(u, 4), yuv.uv_stride, el, il, hev, 1)
				lf_sub_v(ptr_u8(v, 4), yuv.uv_stride, el, il, hev, 1)
			}
			if row > 0 {
				lf_mb_h(y, yuv.y_stride, el + 2, il, hev, 2)
				lf_mb_h(u, yuv.uv_stride, el + 2, il, hev, 1)
				lf_mb_h(v, yuv.uv_stride, el + 2, il, hev, 1)
			}
			if sub {
				for off in ([3]int{4, 8, 12}) {
					lf_sub_h(ptr_u8(y, off*yuv.y_stride), yuv.y_stride, el, il, hev, 2)
				}
				lf_sub_h(ptr_u8(u, 4*yuv.uv_stride), yuv.uv_stride, el, il, hev, 1)
				lf_sub_h(ptr_u8(v, 4*yuv.uv_stride), yuv.uv_stride, el, il, hev, 1)
			}
		}
	}
}

// ---- Alpha plane decode and unfilter ----

@(private, require_results)
decode_alpha_plane :: proc(alph: []u8, w, h: u32, allocator: runtime.Allocator) -> (alpha: []u8, err: Error) {
	if len(alph) <= 1 { return nil, .Corrupt_Bitstream }
	hdr := alph[0]
	method := hdr & 3
	filter := (hdr >> 2) & 3
	preproc := (hdr >> 4) & 3
	rsrv := (hdr >> 6) & 3
	if method > 1 || preproc > 1 || rsrv != 0 { return nil, .Corrupt_Bitstream }
	count_u64 := u64(w) * u64(h)
	if count_u64 > u64(max(int)) { return nil, .Dimensions_Too_Large }
	count := int(count_u64)
	out, aerr := make([]u8, count, allocator)
	if aerr != nil { return nil, .Out_Of_Memory }
	defer if err != .None { delete(out, allocator) }
	if method == 0 {
		data := alph[1:]
		if len(data) < count {
			err = .Corrupt_Bitstream
			return nil, err
		}
		copy(out, data[:count])
	} else {
		pixels, perr := vp8l_decode_image_stream(allocator, alph[1:], w, h)
		if perr != .None { err = perr; return nil, err }
		defer delete(pixels, allocator)
		for i in 0 ..< count {
			out[i] = u8(pixels[i] >> 8)
		}
	}
	if filter != 0 {
		alpha_unfilter(out, int(w), int(h), filter)
	}
	return out, .None
}

@(private)
alpha_unfilter :: proc(a: []u8, w, h: int, filter: u8) {
	for y in 0 ..< h {
		row := y*w
		for x in 0 ..< w {
			pred: int
			switch filter {
			case 1: // horizontal
				if y == 0 {
					pred = x == 0 ? 0 : int(a[row + x - 1])
				} else {
					pred = x == 0 ? int(a[row - w]) : int(a[row + x - 1])
				}
			case 2: // vertical
				if y == 0 {
					pred = x == 0 ? 0 : int(a[row + x - 1])
				} else {
					pred = int(a[row - w + x])
				}
			case 3: // gradient
				if y == 0 {
					pred = x == 0 ? 0 : int(a[row + x - 1])
				} else if x == 0 {
					pred = int(a[row - w])
				} else {
					pred = int(a[row + x - 1]) + int(a[row - w + x]) - int(a[row - w + x - 1])
					if pred < 0 { pred = 0 } else if pred > 255 { pred = 255 }
				}
			case:
				pred = 0
			}
			a[row + x] = u8((int(a[row + x]) + pred) & 255)
		}
	}
}

// ---- Fixed-point BT.601 YUV420 -> RGBA ----

@(private, require_results)
yuv_clip8 :: #force_inline proc "contextless" (v: i32) -> u8 {
	if v < 0 { return 0 }
	if v > 16383 { return 255 }
	return u8(v >> 6)
}

@(private)
yuv_convert8 :: proc(yrow: [^]u8, urow: [^]u8, vrow: [^]u8, x: int, dst: []u8, arow: []u8, has_a: bool, y: int, w: int) {
	when simd.HAS_HARDWARE_SIMD {
		V :: simd.i32x8
		VU8 :: simd.u32x8
		S8 :: VU8{8, 8, 8, 8, 8, 8, 8, 8}
		S6 :: VU8{6, 6, 6, 6, 6, 6, 6, 6}
		ys := V{
			i32(yrow[x]), i32(yrow[x + 1]), i32(yrow[x + 2]), i32(yrow[x + 3]),
			i32(yrow[x + 4]), i32(yrow[x + 5]), i32(yrow[x + 6]), i32(yrow[x + 7]),
		}
		us := V{
			i32(urow[x >> 1]), i32(urow[(x + 1) >> 1]), i32(urow[(x + 2) >> 1]), i32(urow[(x + 3) >> 1]),
			i32(urow[(x + 4) >> 1]), i32(urow[(x + 5) >> 1]), i32(urow[(x + 6) >> 1]), i32(urow[(x + 7) >> 1]),
		}
		vs := V{
			i32(vrow[x >> 1]), i32(vrow[(x + 1) >> 1]), i32(vrow[(x + 2) >> 1]), i32(vrow[(x + 3) >> 1]),
			i32(vrow[(x + 4) >> 1]), i32(vrow[(x + 5) >> 1]), i32(vrow[(x + 6) >> 1]), i32(vrow[(x + 7) >> 1]),
		}
		my := simd.shr(simd.mul(ys, V(19077)), S8)
		mur := simd.shr(simd.mul(us, V(6419)), S8)
		mub := simd.shr(simd.mul(us, V(33050)), S8)
		mvr := simd.shr(simd.mul(vs, V(26149)), S8)
		mvg := simd.shr(simd.mul(vs, V(13320)), S8)
		rv := simd.max(V(0), simd.min(V(16383), my + mvr - V(14234)))
		gv := simd.max(V(0), simd.min(V(16383), my - mur - mvg + V(8708)))
		bv := simd.max(V(0), simd.min(V(16383), my + mub - V(17685)))
		ra := simd.to_array(simd.shr(rv, S6))
		ga := simd.to_array(simd.shr(gv, S6))
		ba := simd.to_array(simd.shr(bv, S6))
		for k in 0 ..< 8 {
			off := (y*w + x + k) * 4
			dst[off] = u8(ra[k])
			dst[off + 1] = u8(ga[k])
			dst[off + 2] = u8(ba[k])
			dst[off + 3] = has_a ? arow[x + k] : 255
		}
		return
	}
	for k in 0 ..< 8 {
		yy := i32(yrow[x + k])
		u := i32(urow[(x + k) >> 1])
		v := i32(vrow[(x + k) >> 1])
		my := (yy * 19077) >> 8
		r := yuv_clip8(my + ((v * 26149) >> 8) - 14234)
		g := yuv_clip8(my - ((u * 6419) >> 8) - ((v * 13320) >> 8) + 8708)
		b := yuv_clip8(my + ((u * 33050) >> 8) - 17685)
		off := (y*w + x + k) * 4
		dst[off] = r
		dst[off + 1] = g
		dst[off + 2] = b
		dst[off + 3] = has_a ? arow[x + k] : 255
	}
}

// vp8_yuv_to_rgba converts visible YUV420 samples into packed RGBA8.
@(private)
vp8_yuv_to_rgba :: proc(dst: []u8, yuv: ^YUV, alpha: []u8) {
	w := int(yuv.width)
	h := int(yuv.height)
	has_a := alpha != nil
	for y in 0 ..< h {
		yrow := vp8_ptr(yuv.y, yuv.y_origin + y*yuv.y_stride)
		urow := vp8_ptr(yuv.u, yuv.uv_origin + (y >> 1)*yuv.uv_stride)
		vrow := vp8_ptr(yuv.v, yuv.uv_origin + (y >> 1)*yuv.uv_stride)
		arow: []u8
		if has_a { arow = alpha[y*w : (y+1)*w] }
		x := 0
		when simd.HAS_HARDWARE_SIMD {
			for x + 8 <= w {
				yuv_convert8(yrow, urow, vrow, x, dst, arow, has_a, y, w)
				x += 8
			}
		}
		for x < w {
			yy := i32(yrow[x])
			u := i32(urow[x >> 1])
			v := i32(vrow[x >> 1])
			my := (yy * 19077) >> 8
			off := (y*w + x) * 4
			dst[off] = yuv_clip8(my + ((v * 26149) >> 8) - 14234)
			dst[off + 1] = yuv_clip8(my - ((u * 6419) >> 8) - ((v * 13320) >> 8) + 8708)
			dst[off + 2] = yuv_clip8(my + ((u * 33050) >> 8) - 17685)
			dst[off + 3] = has_a ? arow[x] : 255
			x += 1
		}
	}
}
