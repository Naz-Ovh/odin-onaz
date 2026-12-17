// Public types and defaults for the pure-Odin WebP codec.
package webp

import "base:runtime"
import "base:intrinsics"
import "core:simd"

// Error is the single error channel returned by every public procedure.
Error :: enum u8 {
	None,
	Empty_Input,
	Invalid_Riff,
	Unsupported_Format,
	Invalid_Dimensions,
	Dimensions_Too_Large,
	Corrupt_Bitstream,
	Unsupported_Feature,
	Out_Of_Memory,
	Buffer_Too_Small,
}

// Kind names the container/image shape found by probe.
Kind :: enum u8 {
	Unknown,
	Lossy,
	Lossless,
	Extended,
}

// Info is the zero-allocation description of a WebP byte slice. Metadata
// slices borrow the input buffer supplied to probe.
Info :: struct {
	width, height: u32,
	kind:          Kind,
	has_alpha:     bool,
	has_animation: bool,
	iccp, exif:    []u8,
	xmp:           []u8,
}

// Decode_Options limits decoded dimensions before pixel allocation. Zero
// fields select the default 16384x16384 ceiling.
Decode_Options :: struct {
	max_width, max_height: u32,
}

// Image owns a packed RGBA8 row-major pixel buffer. The zero value is valid;
// release it with image_destroy.
Image :: struct {
	pixels:    []u8,
	width:     u32,
	height:    u32,
	stride:    u32,
	has_alpha: bool,
	allocator: runtime.Allocator,
}

// Encode_Options selects the lossless transforms used by the encoder.
Encode_Options :: struct {
	use_subtract_green: bool,
	use_predictor:      bool,
	use_lz77:           bool,
}

// Default encoder configuration: subtract-green + predictor + LZ77.
DEFAULT_ENCODE_OPTIONS :: Encode_Options {
	use_subtract_green = true,
	use_predictor = true,
	use_lz77 = true,
}

DEFAULT_MAX_DIMENSION :: u32(16384)
WEBP_MAX_LOSSLESS_DIMENSION :: u32(16384)
WEBP_MAX_LOSSY_DIMENSION :: u32(16383)

// decode_limits resolves Decode_Options ceilings, applying defaults per axis.
@(private)
decode_limits :: proc(opts: Decode_Options) -> (u32, u32) {
	mw := opts.max_width
	mh := opts.max_height
	if mw == 0 { mw = DEFAULT_MAX_DIMENSION }
	if mh == 0 { mh = DEFAULT_MAX_DIMENSION }
	return mw, mh
}

// validate_dimensions checks positive, caller ceilings and 32-bit pixel span
// before any pixel allocation or byte-size arithmetic.
@(private)
validate_dimensions :: proc(w, h: u32, opts: Decode_Options) -> (byte_len: u64, err: Error) {
	if w == 0 || h == 0 {
		return 0, .Invalid_Dimensions
	}
	mw, mh := decode_limits(opts)
	if w > mw || h > mh {
		return 0, .Dimensions_Too_Large
	}
	// Checked u64 arithmetic: reject products that cannot fit in memory sizes.
	pixels := u64(w) * u64(h)
	if pixels == 0 || pixels > u64(max(int)) {
		return 0, .Dimensions_Too_Large
	}
	if pixels > (u64(max(int)) / 4) {
		return 0, .Dimensions_Too_Large
	}
	byte_len = pixels * 4
	if u64(w) * 4 > u64(max(u32)) {
		return 0, .Dimensions_Too_Large
	}
	return byte_len, .None
}

// image_destroy releases the pixel storage and resets img to its zero value.
image_destroy :: proc(img: ^Image) {
	if img == nil {
		return
	}
	if img.pixels != nil {
		delete(img.pixels, img.allocator)
	}
	img^ = {}
}

// rgba_to_argb converts one packed RGBA byte quadruple to internal 0xAARRGGBB.
@(private, require_results)
rgba_to_argb :: #force_inline proc "contextless" (r, g, b, a: u8) -> u32 {
	return (u32(a) << 24) | (u32(r) << 16) | (u32(g) << 8) | u32(b)
}

// argb_to_rgba writes internal 0xAARRGGBB to packed RGBA8 bytes.
@(private)
argb_to_rgba :: #force_inline proc "contextless" (dst: []u8, off: int, p: u32) {
	dst[off + 0] = u8(p >> 16)
	dst[off + 1] = u8(p >> 8)
	dst[off + 2] = u8(p)
	dst[off + 3] = u8(p >> 24)
}

// argb_slice_to_rgba converts a decoded ARGB slice into packed RGBA8 rows.
@(private)
argb_slice_to_rgba :: proc(dst: []u8, src: []u32) {
	// Bound: src and dst are sized to the same pixel count by callers; the
	// loop guard on len(src) prevents a short destination from overrunning.
	n := min(len(src), len(dst) / 4)
	for i in 0 ..< n {
		argb_to_rgba(dst, i * 4, src[i])
	}
}

// Bit_Reader consumes LSB-first VP8L bits from a byte slice. Refilling loads
// 32-bit chunks; bits beyond the end are zero padded while overrun tracks use.
Bit_Reader :: struct {
	data:       []u8,
	pos:        int,
	buf:        u64,
	nbits:      u32,
	bit_pos:    u64,
	total_bits: u64,
	overrun:    bool,
}

// br_init starts a fresh bit reader over data.
@(private, require_results)
br_init :: proc(data: []u8) -> Bit_Reader {
	return Bit_Reader{
		data = data,
		pos = 0,
		buf = 0,
		nbits = 0,
		bit_pos = 0,
		total_bits = u64(len(data)) * 8,
		overrun = false,
	}
}

// load_u32_le reads four bytes at pos. Bounds: callers only invoke this with
// pos >= 0 and pos + 4 <= len(data); unaligned_load has no alignment premise.
@(private, require_results)
load_u32_le :: #force_inline proc "contextless" (data: []u8, pos: int) -> u32 #no_bounds_check {
	base := uintptr(raw_data(data))
	return intrinsics.unaligned_load((^u32)(base + uintptr(pos)))
}

// br_refill loads one 32-bit chunk when nbits < need (need <= 32). Since nbits
// <= 31 here, shifting a 32-bit chunk left by nbits fits in the 64-bit buffer.
@(private)
br_refill :: proc (r: ^Bit_Reader, need: u32) {
	n := len(r.data)
	for r.nbits < need {
		w: u32
		if r.pos + 4 <= n {
			w = load_u32_le(r.data, r.pos)
			r.pos += 4
		} else if r.pos < n {
			rem := n - r.pos
			for k in 0 ..< rem {
				w |= u32(r.data[r.pos + k]) << uint(k * 8)
			}
			r.pos = n
		}
		r.buf |= u64(w) << r.nbits
		r.nbits += 32
	}
}

// br_peek_bits returns the next n bits without consuming them (n <= 32).
@(private, require_results)
br_peek_bits :: #force_inline proc (r: ^Bit_Reader, n: u32) -> u32 {
	if n == 0 {
		return 0
	}
	if r.nbits < n {
		br_refill(r, n)
	}
	mask := (u64(1) << n) - 1
	return u32(r.buf & mask)
}

// br_consume discards n already-peeked bits.
@(private)
br_consume :: #force_inline proc (r: ^Bit_Reader, n: u32) {
	if n == 0 {
		return
	}
	r.buf >>= n
	r.nbits -= n
	r.bit_pos += u64(n)
	if r.bit_pos > r.total_bits {
		r.overrun = true
	}
}

// br_read_bits reads and returns the next n bits.
@(private, require_results)
br_read_bits :: #force_inline proc (r: ^Bit_Reader, n: u32) -> u32 {
	v := br_peek_bits(r, n)
	br_consume(r, n)
	return v
}

// ---- Packed channel helpers and inverse transforms ----

@(private, require_results)
add_bytes_packed :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	lo := ((a & 0x00FF00FF) + (b & 0x00FF00FF)) & 0x00FF00FF
	hi := ((a & 0xFF00FF00) + (b & 0xFF00FF00)) & 0xFF00FF00
	return lo | hi
}

@(private, require_results)
add_pixels_mod :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	return add_bytes_packed(a, b)
}

@(private, require_results)
sub_pixels_mod :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	return add_bytes_packed(a, add_bytes_packed(~b, 0x01010101))
}

@(private, require_results)
avg2_pixels :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	return (a & b) + (((a ~ b) >> 1) & 0x7F7F7F7F)
}

@(private, require_results)
clamp255 :: #force_inline proc "contextless" (v: i32) -> u8 {
	if v < 0 { return 0 }
	if v > 255 { return 255 }
	return u8(v)
}

@(private, require_results)
select_pixel :: proc(L, T, TL: u32) -> u32 {
	pa := i32((L >> 24) & 255) + i32((T >> 24) & 255) - i32((TL >> 24) & 255)
	pr := i32((L >> 16) & 255) + i32((T >> 16) & 255) - i32((TL >> 16) & 255)
	pg := i32((L >> 8) & 255) + i32((T >> 8) & 255) - i32((TL >> 8) & 255)
	pb := i32(L & 255) + i32(T & 255) - i32(TL & 255)
	pL := abs(pa - i32((L >> 24) & 255)) + abs(pr - i32((L >> 16) & 255)) +
		abs(pg - i32((L >> 8) & 255)) + abs(pb - i32(L & 255))
	pT := abs(pa - i32((T >> 24) & 255)) + abs(pr - i32((T >> 16) & 255)) +
		abs(pg - i32((T >> 8) & 255)) + abs(pb - i32(T & 255))
	return pL < pT ? L : T
}

@(private, require_results)
clamp_add_sub_full :: proc(L, T, TL: u32) -> u32 {
	out: u32
	for sh in ([4]u32{0, 8, 16, 24}) {
		a := i32((L >> uint(sh)) & 255)
		b := i32((T >> uint(sh)) & 255)
		c := i32((TL >> uint(sh)) & 255)
		out |= u32(clamp255(a + b - c)) << uint(sh)
	}
	return out
}

@(private, require_results)
clamp_add_sub_half :: proc(a, b: u32) -> u32 {
	out: u32
	for sh in ([4]u32{0, 8, 16, 24}) {
		av := i32((a >> uint(sh)) & 255)
		bv := i32((b >> uint(sh)) & 255)
		out |= u32(clamp255(av + (av - bv) / 2)) << uint(sh)
	}
	return out
}

// predict_pixel computes one interior VP8L spatial predictor for mode 0..13.
@(private, require_results)
predict_pixel :: proc(mode: u8, L, T, TL, TR: u32) -> u32 {
	switch mode {
	case 0: return 0xFF000000
	case 1: return L
	case 2: return T
	case 3: return TR
	case 4: return TL
	case 5: return avg2_pixels(avg2_pixels(L, TR), T)
	case 6: return avg2_pixels(L, TL)
	case 7: return avg2_pixels(L, T)
	case 8: return avg2_pixels(TL, T)
	case 9: return avg2_pixels(T, TR)
	case 10: return avg2_pixels(avg2_pixels(L, TL), avg2_pixels(T, TR))
	case 11: return select_pixel(L, T, TL)
	case 12: return clamp_add_sub_full(L, T, TL)
	case 13: return clamp_add_sub_half(avg2_pixels(L, T), TL)
	}
	return 0
}

// inverse_subtract_green adds green to red and blue, vectorized over 8 pixels.
@(private)
inverse_subtract_green :: proc(pixels: []u32) {
	when simd.HAS_HARDWARE_SIMD {
		V :: simd.u32x8
		si := 0
		for si + 8 <= len(pixels) {
			p := intrinsics.unaligned_load((^V)(&pixels[si]))
			g := simd.shr(p, V(8)) & V(0xFF)
			lo := ((p & V(0x00FF00FF)) + g * V(0x00010001)) & V(0x00FF00FF)
			res := (p & V(0xFF00FF00)) | lo
			intrinsics.unaligned_store((^V)(&pixels[si]), res)
			si += 8
		}
		for sj in si ..< len(pixels) {
			pixels[sj] = add_inverse_green_scalar(pixels[sj])
		}
		return
	}
	for k in 0 ..< len(pixels) {
		pixels[k] = add_inverse_green_scalar(pixels[k])
	}
}

@(private, require_results)
add_inverse_green_scalar :: #force_inline proc "contextless" (p: u32) -> u32 {
	g := (p >> 8) & 0xFF
	g2 := g | (g << 16)
	return (p & 0xFF00FF00) | (((p & 0x00FF00FF) + g2) & 0x00FF00FF)
}

@(private)
inverse_predictor :: proc(pixels: []u32, w, h: u32, t: ^VP8L_Transform) {
	bw := subsample_size(t.xsize, t.bits)
	shift := uint(t.bits)
	rows := int(h)
	width := int(w)
	for y in 0 ..< rows {
		row := pixels[y*width : (y+1)*width]
		prev: []u32
		if y > 0 { prev = pixels[(y-1)*width : y*width] }
		block_row := int(y >> shift) * int(bw)
		for x in 0 ..< width {
			mode := t.pred[block_row + int(x >> shift)]
			pred: u32
			if y == 0 && x == 0 {
				pred = 0xFF000000
			} else if y == 0 {
				pred = row[x - 1]
			} else if x == 0 {
				pred = prev[0]
			} else {
				L := row[x - 1]
				T := prev[x]
				TL := prev[x - 1]
				TR := prev[x + 1] if x + 1 < width else row[0]
				pred = predict_pixel(mode, L, T, TL, TR)
			}
			row[x] = add_pixels_mod(row[x], pred)
		}
	}
}

@(private, require_results)
color_delta :: #force_inline proc "contextless" (t: u8, c: u8) -> i32 {
	return (i32(i8(t)) * i32(i8(c))) >> 5
}

@(private)
inverse_color_transform :: proc(pixels: []u32, w, h: u32, t: ^VP8L_Transform) {
	bw := subsample_size(t.xsize, t.bits)
	shift := uint(t.bits)
	rows := int(h)
	width := int(w)
	for y in 0 ..< rows {
		row := pixels[y*width : (y+1)*width]
		block_row := int(y >> shift) * int(bw)
		for x in 0 ..< width {
			tp := t.color[block_row + int(x >> shift)]
			gr := u8(tp & 0xFF)
			gb := u8((tp >> 8) & 0xFF)
			rb := u8((tp >> 16) & 0xFF)
			p := row[x]
			green := u8((p >> 8) & 255)
			red := i32((p >> 16) & 255)
			blue := i32(p & 255)
			new_red := (red + color_delta(gr, green)) & 255
			new_blue := (blue + color_delta(gb, green) + color_delta(rb, u8(new_red))) & 255
			row[x] = (p & 0xFF00FF00) | (u32(new_red) << 16) | u32(new_blue)
		}
	}
}

@(private)
inverse_color_indexing :: proc(out: []u32, out_w, h: u32, src_pix: []u32, in_w: u32, t: ^VP8L_Transform) {
	size := int(t.palette_size)
	pal := t.palette
	width := int(out_w)
	rows := int(h)
	if t.bits == 0 {
		total := width * rows
		iw := int(in_w)
		for y in 0 ..< rows {
			for x in 0 ..< width {
				idx := int((src_pix[y*iw + x] >> 8) & 255)
				out[y*width + x] = idx < size ? pal[idx] : 0
			}
		}
		_ = total
		return
	}
	wb := uint(t.bits)
	nper := 1 << wb
	shift := 8 >> wb
	mask := u32((1 << uint(shift)) - 1)
	iw := int(in_w)
	for y in 0 ..< rows {
		for x in 0 ..< width {
			packed := src_pix[y*iw + int(x >> wb)]
			idx := int(((packed >> 8) >> uint((x & (nper - 1)) * shift)) & mask)
			out[y*width + x] = idx < size ? pal[idx] : 0
		}
	}
}

@(private)
destroy_transforms :: proc(d: ^VP8L_Decoder) {
	for i in 0 ..< d.ntrans {
		t := &d.transforms[i]
		if t.pred != nil { delete(t.pred, d.allocator) }
		if t.color != nil { delete(t.color, d.allocator) }
		if t.palette != nil { delete(t.palette, d.allocator) }
		t^ = {}
	}
	d.ntrans = 0
}

@(private)
destroy_groups :: proc(groups: []Huff_Group, allocator: runtime.Allocator) {
	for i in 0 ..< len(groups) {
		for k in 0 ..< 5 {
			huff_destroy(&groups[i].trees[k])
		}
	}
	if groups != nil { delete(groups, allocator) }
}
