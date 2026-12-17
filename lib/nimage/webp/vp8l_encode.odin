// Fast VP8L lossless encoder: subtract-green, predictor, LZ77 hash-chain, Huffman.
package webp

import "base:runtime"

MAX_ENC_ALPHA :: 280
LZ_HASH_BITS :: 16
LZ_HASH_SIZE :: 1 << LZ_HASH_BITS
LZ_MAX_MATCH :: 4096
LZ_MAX_DIST :: 1048456
LZ_CHAIN_DEPTH :: 12

Bit_Writer :: struct {
	out:   [dynamic]u8,
	buf:   u64,
	count: u32,
	err:   bool,
}

@(private)
bw_byte :: proc(w: ^Bit_Writer, b: u8) {
	if w.err { return }
	_, aerr := append(&w.out, b)
	if aerr != nil { w.err = true }
}

@(private)
bw_write :: proc(w: ^Bit_Writer, val: u32, n: u32) {
	if w.err || n == 0 { return }
	v := val
	if n < 32 { v &= (u32(1) << n) - 1 }
	w.buf |= u64(v) << w.count
	w.count += n
	for w.count >= 8 {
		bw_byte(w, u8(w.buf))
		w.buf >>= 8
		w.count -= 8
	}
}

@(private)
bw_flush :: proc(w: ^Bit_Writer) {
	if w.err { return }
	if w.count > 0 {
		bw_byte(w, u8(w.buf))
		w.buf = 0
		w.count = 0
	}
}

Freq_Bundle :: struct {
	g: [MAX_ENC_ALPHA]u32,
	r: [256]u32,
	b: [256]u32,
	a: [256]u32,
	d: [40]u32,
}

@(private, require_results)
pixel_diff_sum :: #force_inline proc "contextless" (a, b: u32) -> u64 {
	sum: u64
	for sh in ([4]u32{0, 8, 16, 24}) {
		av := i32((a >> uint(sh)) & 255)
		bv := i32((b >> uint(sh)) & 255)
		sum += u64(abs(av - bv))
	}
	return sum
}

@(private, require_results)
lz_hash4 :: #force_inline proc "contextless" (p: []u32, i: int) -> int {
	h := (p[i] * 0x1e35a7bd) ~ (p[i + 1] * 0x9e3779b9) ~
		(p[i + 2] * 0x85ebca6b) ~ (p[i + 3] * 0xc2b2ae35)
	return int((h >> 16) & (LZ_HASH_SIZE - 1))
}

@(private, require_results)
value_to_prefix :: proc(v: u32) -> (prefix: u32, extra_bits: u32, extra_val: u32) {
	if v <= 4 {
		return v - 1, 0, 0
	}
	for pv in 4 ..< 40 {
		p := u32(pv)
		eb := (p - 2) >> 1
		off := (u32(2) + (p & 1)) << eb
		mn := off + 1
		if v >= mn && v < mn + (u32(1) << eb) {
			return p, eb, v - mn
		}
	}
	return 39, 0, 0
}

Near_Entry :: struct {
	dist: i64,
	code: u16,
}

Near_Table :: struct {
	e: [120]Near_Entry,
}

@(private)
near_table_build :: proc(width: u32) -> (nt: Near_Table) {
	for i in 0 ..< 120 {
		plane := VP8L_CODE_TO_PLANE[i]
		yoff := i64(plane >> 4)
		xoff := i64(8 - int(plane & 0x0f))
		d := xoff + yoff*i64(width)
		if d < 1 { d = 1 }
		nt.e[i] = Near_Entry{dist = d, code = u16(i + 1)}
	}
	for i in 1 ..< 120 {
		v := nt.e[i]
		j := i - 1
		for j >= 0 && (nt.e[j].dist > v.dist || (nt.e[j].dist == v.dist && nt.e[j].code > v.code)) {
			nt.e[j + 1] = nt.e[j]
			j -= 1
		}
		nt.e[j + 1] = v
	}
	return nt
}

@(private, require_results)
near_table_lookup :: proc(nt: ^Near_Table, dist: u32) -> (code: u32, ok: bool) {
	lo, hi := 0, 119
	for lo <= hi {
		mid := (lo + hi) >> 1
		d := nt.e[mid].dist
		if d == i64(dist) { return u32(nt.e[mid].code), true }
		if d < i64(dist) { lo = mid + 1 } else { hi = mid - 1 }
	}
	if int(dist) <= LZ_MAX_DIST { return dist + 120, true }
	return 0, false
}

// tokenize converts pixels to literal/LZ tokens and symbol frequencies.
@(private, require_results)
tokenize :: proc(pixels: []u32, width, height: u32, allocator: runtime.Allocator, use_lz: bool) -> (tokens: []u64, ntok: int, freqs: Freq_Bundle, err: Error) {
	count := len(pixels)
	tok_buf, merr := make([]u64, count, allocator)
	if merr != nil { return nil, 0, {}, .Out_Of_Memory }
	head: []i32
	prev: []i32
	defer if head != nil { delete(head, allocator) }
	defer if prev != nil { delete(prev, allocator) }
	if use_lz && count >= 4 {
		head, merr = make([]i32, LZ_HASH_SIZE, allocator)
		if merr != nil { delete(tok_buf, allocator); return nil, 0, {}, .Out_Of_Memory }
		for i in 0 ..< LZ_HASH_SIZE { head[i] = -1 }
		prev, merr = make([]i32, count, allocator)
		if merr != nil { delete(tok_buf, allocator); return nil, 0, {}, .Out_Of_Memory }
	}
	near_t := near_table_build(width)
	pos := 0
	for pos < count {
		best_len := 0
		best_dist := 0
		if use_lz && head != nil && pos + 4 <= count {
			h := lz_hash4(pixels, pos)
			cand := head[h]
			max_match := min(LZ_MAX_MATCH, count - pos)
			steps := 0
			for cand >= 0 && steps < LZ_CHAIN_DEPTH {
				d := pos - int(cand)
				if d <= 0 || d > LZ_MAX_DIST { break }
				if pixels[int(cand)] == pixels[pos] {
					l := 1
					for l < max_match && pixels[int(cand) + l] == pixels[pos + l] { l += 1 }
					if l > best_len {
						best_len = l
						best_dist = d
						if l == max_match { break }
					}
				}
				cand = prev[int(cand)]
				steps += 1
			}
			prev[pos] = head[h]
			head[h] = i32(pos)
		}
		if best_len >= 4 {
			tok_buf[ntok] = (u64(1) << 63) | u64(best_len) | (u64(best_dist) << 13)
			ntok += 1
			lp, _, _ := value_to_prefix(u32(best_len))
			freqs.g[256 + lp] += 1
			dc, _ := near_table_lookup(&near_t, u32(best_dist))
			dp, _, _ := value_to_prefix(dc)
			freqs.d[dp] += 1
			pos += best_len
			continue
		}
		p := pixels[pos]
		tok_buf[ntok] = u64(p)
		ntok += 1
		freqs.g[(p >> 8) & 255] += 1
		freqs.r[(p >> 16) & 255] += 1
		freqs.b[p & 255] += 1
		freqs.a[(p >> 24) & 255] += 1
		pos += 1
	}
	return tok_buf, ntok, freqs, .None
}

// encode_image_stream_pixels writes cache info, optional meta bit, 5 Huffman
// headers and the entropy-coded pixel data.
@(private, require_results)
encode_image_stream_pixels :: proc(w: ^Bit_Writer, pixels: []u32, width, height: u32, allocator: runtime.Allocator, allow_meta: bool, use_lz: bool) -> Error {
	tokens, ntok, freqs, terr := tokenize(pixels, width, height, allocator, use_lz)
	if terr != .None { return terr }
	defer delete(tokens, allocator)
	bw_write(w, 0, 1) // no color cache
	if allow_meta { bw_write(w, 0, 1) } // single meta prefix group
	he: [5]Huff_Enc
	enc_huff_build(freqs.g[:], MAX_ENC_ALPHA, &he[0])
	enc_huff_build(freqs.r[:], 256, &he[1])
	enc_huff_build(freqs.b[:], 256, &he[2])
	enc_huff_build(freqs.a[:], 256, &he[3])
	enc_huff_build(freqs.d[:], 40, &he[4])
	for k in 0 ..< 5 {
		write_huff_header(w, &he[k], k == 0 ? MAX_ENC_ALPHA : (k == 4 ? 40 : 256))
	}
	near_t := near_table_build(width)
	for i in 0 ..< ntok {
		tok := tokens[i]
		if (tok >> 63) == 0 {
			p := u32(tok)
			enc_write_symbol(w, &he[0], int((p >> 8) & 255))
			enc_write_symbol(w, &he[1], int((p >> 16) & 255))
			enc_write_symbol(w, &he[2], int(p & 255))
			enc_write_symbol(w, &he[3], int((p >> 24) & 255))
		} else {
			length := u32(tok & 0x1fff)
			dist := u32((tok >> 13) & 0x1fffff)
			lp, leb, lev := value_to_prefix(length)
			enc_write_symbol(w, &he[0], 256 + int(lp))
			if leb > 0 { bw_write(w, lev, leb) }
			dc, _ := near_table_lookup(&near_t, dist)
			dp, deb, dev := value_to_prefix(dc)
			enc_write_symbol(w, &he[4], int(dp))
			if deb > 0 { bw_write(w, dev, deb) }
		}
	}
	if w.err { return .Out_Of_Memory }
	return .None
}

// forward_predictor computes predictor modes + residual image. base is the
// (optionally subtract-green) image; residual is owned by the caller.
@(private, require_results)
forward_predictor :: proc(base: []u32, width, height: u32, allocator: runtime.Allocator) -> (residual: []u32, pred_img: []u32, err: Error) {
	BITS :: 4
	BS :: 16
	pw := (width + BS - 1) / BS
	ph := (height + BS - 1) / BS
	pb_count := int(u64(pw) * u64(ph))
	modes, merr := make([]u8, pb_count, allocator)
	if merr != nil { return nil, nil, .Out_Of_Memory }
	defer delete(modes, allocator)
	pred_img, merr = make([]u32, pb_count, allocator)
	if merr != nil { return nil, nil, .Out_Of_Memory }
	residual, merr = make([]u32, len(base), allocator)
	if merr != nil { delete(pred_img, allocator); return nil, nil, .Out_Of_Memory }
	W := int(width)
	H := int(height)
	for by in 0 ..< int(ph) {
		y0 := by * BS
		y1 := min(y0 + BS, H)
		for bx in 0 ..< int(pw) {
			x0 := bx * BS
			x1 := min(x0 + BS, W)
			costs: [14]u64
			samples := 0
			sy_step := max(1, (y1 - y0) / 4)
			sx_step := max(1, (x1 - x0) / 4)
			for sy := y0; sy < y1; sy += sy_step {
				if sy == 0 { continue }
				for sx := x0; sx < x1; sx += sx_step {
					if sx == 0 { continue }
					L := base[sy*W + sx - 1]
					T := base[(sy-1)*W + sx]
					TL := base[(sy-1)*W + sx - 1]
					TR := base[(sy-1)*W + sx + 1] if sx + 1 < W else base[sy*W]
					for m in 0 ..< 14 {
						costs[m] += pixel_diff_sum(base[sy*W + sx], predict_pixel(u8(m), L, T, TL, TR))
					}
					samples += 1
				}
			}
			best := 0
			if samples > 0 {
				best_cost := costs[0]
				for m in 1 ..< 14 {
					if costs[m] < best_cost { best_cost = costs[m]; best = m }
				}
			}
			modes[by*int(pw) + bx] = u8(best)
			pred_img[by*int(pw) + bx] = 0xFF000000 | (u32(best) << 8)
		}
	}
	// Recompute residual using the chosen per-block predictor mode.
	for y in 0 ..< H {
		row := base[y*W : (y+1)*W]
		for x in 0 ..< W {
			pred: u32
			if y == 0 && x == 0 {
				pred = 0xFF000000
			} else if y == 0 {
				pred = row[x - 1]
			} else if x == 0 {
				pred = base[(y - 1)*W]
			} else {
				L := row[x - 1]
				T := base[(y - 1)*W + x]
				TL := base[(y - 1)*W + x - 1]
				TR := base[(y - 1)*W + x + 1] if x + 1 < W else row[0]
				mode := modes[(y >> BITS)*int(pw) + (x >> BITS)]
				pred = predict_pixel(mode, L, T, TL, TR)
			}
			residual[y*W + x] = sub_pixels_mod(row[x], pred)
		}
	}
	return residual, pred_img, .None
}

// rgba_to_argb allocates internal ARGB pixels and reports whether any alpha is
// non-opaque.
@(private, require_results)
rgba_to_argb_alloc :: proc(pixels: []u8, count: int, allocator: runtime.Allocator) -> (out: []u32, has_alpha: bool, err: Error) {
	buf, merr := make([]u32, count, allocator)
	if merr != nil { return nil, false, .Out_Of_Memory }
	for i in 0 ..< count {
		off := i * 4
		r := pixels[off]
		g := pixels[off + 1]
		b := pixels[off + 2]
		a := pixels[off + 3]
		if a != 255 { has_alpha = true }
		buf[i] = rgba_to_argb(r, g, b, a)
	}
	return buf, has_alpha, .None
}

// encode_lossless_rgba encodes packed RGBA8 pixels as a complete RIFF/WebP
// lossless file.
@(require_results)
encode_lossless_rgba :: proc(pixels: []u8, width, height: u32, opts := DEFAULT_ENCODE_OPTIONS, allocator := context.allocator) -> ([]u8, Error) {
	if width == 0 || height == 0 {
		return nil, .Invalid_Dimensions
	}
	if width > WEBP_MAX_LOSSLESS_DIMENSION || height > WEBP_MAX_LOSSLESS_DIMENSION {
		return nil, .Dimensions_Too_Large
	}
	pixels_u64 := u64(width) * u64(height)
	if pixels_u64 > u64(max(int)) / 4 {
		return nil, .Dimensions_Too_Large
	}
	count := int(pixels_u64)
	if u64(len(pixels)) < pixels_u64 * 4 {
		return nil, .Buffer_Too_Small
	}
	argb, has_alpha, cerr := rgba_to_argb_alloc(pixels, count, allocator)
	if cerr != .None { return nil, cerr }
	defer delete(argb, allocator)
	base := argb
	if opts.use_subtract_green {
		for i in 0 ..< count {
			p := base[i]
			g := (p >> 8) & 0xFF
			g2 := g | (g << 16)
			base[i] = sub_pixels_mod(p, g2)
		}
	}
	residual: []u32
	pred_img: []u32
	pred_w, pred_h: u32
	defer if residual != nil { delete(residual, allocator) }
	defer if pred_img != nil { delete(pred_img, allocator) }
	if opts.use_predictor {
		perr: Error
		residual, pred_img, perr = forward_predictor(base, width, height, allocator)
		if perr != .None { return nil, perr }
		pred_w = (width + 15) / 16
		pred_h = (height + 15) / 16
		base = residual
	}
	w := Bit_Writer{out = make([dynamic]u8, allocator)}
	defer delete(w.out)
	bw_byte(&w, 0x2f) // VP8L signature byte
	bw_write(&w, width - 1, 14)
	bw_write(&w, height - 1, 14)
	bw_write(&w, has_alpha ? 1 : 0, 1)
	bw_write(&w, 0, 3) // version
	if opts.use_subtract_green {
		bw_write(&w, 1, 1)
		bw_write(&w, 2, 2) // SUBTRACT_GREEN_TRANSFORM
	}
	if opts.use_predictor {
		bw_write(&w, 1, 1)
		bw_write(&w, 0, 2) // PREDICTOR_TRANSFORM
		bw_write(&w, 4 - 2, 3) // size_bits = 4 (16x16 blocks)
		serr := encode_image_stream_pixels(&w, pred_img, pred_w, pred_h, allocator, false, false)
		if serr != .None { return nil, serr }
	}
	bw_write(&w, 0, 1) // end of transforms
	merr := encode_image_stream_pixels(&w, base, width, height, allocator, true, opts.use_lz77)
	if merr != .None { return nil, merr }
	bw_flush(&w)
	if w.err { return nil, .Out_Of_Memory }
	payload := w.out[:]
	pad := len(payload) & 1
	total := 12 + 8 + len(payload) + pad
	if u64(total) > u64(max(int)) {
		return nil, .Out_Of_Memory
	}
	out, oerr := make([]u8, total, allocator)
	if oerr != nil { return nil, .Out_Of_Memory }
	out[0] = 'R'; out[1] = 'I'; out[2] = 'F'; out[3] = 'F'
	put_le32(out, 4, u32(total - 8))
	out[8] = 'W'; out[9] = 'E'; out[10] = 'B'; out[11] = 'P'
	out[12] = 'V'; out[13] = 'P'; out[14] = '8'; out[15] = 'L'
	put_le32(out, 16, u32(len(payload)))
	copy(out[20:20 + len(payload)], payload)
	return out, .None
}

@(private)
put_le32 :: proc(dst: []u8, off: int, v: u32) {
	dst[off] = u8(v)
	dst[off + 1] = u8(v >> 8)
	dst[off + 2] = u8(v >> 16)
	dst[off + 3] = u8(v >> 24)
}
