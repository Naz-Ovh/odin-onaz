// VP8L lossless decoder: transforms, LZ77/color-cache pixel data, Huffman groups.
package webp

import "base:runtime"

VP8L_MAX_TRANSFORMS :: 4
VP8L_LENGTH_CODES :: 24
VP8L_LITERAL_CODES :: 256
VP8L_DISTANCE_CODES :: 40
VP8L_CACHE_LIMIT :: 280 // 256 literals + 24 length prefixes

@(private, rodata)
VP8L_CODE_LEN_ORDER := [19]u8{17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}

// kCodeToPlane maps linear distance codes 1..120 to (yoffset, 8-xoffset).
@(private, rodata)
VP8L_CODE_TO_PLANE := [120]u8{
	0x18, 0x07, 0x17, 0x19, 0x28, 0x06, 0x27, 0x29, 0x16, 0x1a, 0x26, 0x2a,
	0x38, 0x05, 0x37, 0x39, 0x15, 0x1b, 0x36, 0x3a, 0x25, 0x2b, 0x48, 0x04,
	0x47, 0x49, 0x14, 0x1c, 0x35, 0x3b, 0x46, 0x4a, 0x24, 0x2c, 0x58, 0x45,
	0x4b, 0x34, 0x3c, 0x03, 0x57, 0x59, 0x13, 0x1d, 0x56, 0x5a, 0x23, 0x2d,
	0x44, 0x4c, 0x55, 0x5b, 0x33, 0x3d, 0x68, 0x02, 0x67, 0x69, 0x12, 0x1e,
	0x66, 0x6a, 0x22, 0x2e, 0x54, 0x5c, 0x43, 0x4d, 0x65, 0x6b, 0x32, 0x3e,
	0x78, 0x01, 0x77, 0x79, 0x53, 0x5d, 0x11, 0x1f, 0x64, 0x6c, 0x42, 0x4e,
	0x76, 0x7a, 0x21, 0x2f, 0x75, 0x7b, 0x31, 0x3f, 0x63, 0x6d, 0x52, 0x5e,
	0x00, 0x74, 0x7c, 0x41, 0x4f, 0x10, 0x20, 0x62, 0x6e, 0x30, 0x73, 0x7d,
	0x51, 0x5f, 0x40, 0x72, 0x7e, 0x61, 0x6f, 0x50, 0x71, 0x7f, 0x60, 0x70,
}

@(private, require_results)
subsample_size :: #force_inline proc "contextless" (v: u32, bits: u8) -> u32 {
	if bits == 0 {
		return v
	}
	return (v + (u32(1) << uint(bits)) - 1) >> uint(bits)
}

Transform_Kind :: enum u8 {
	Predictor,
	Color,
	Subtract_Green,
	Color_Indexing,
}

// VP8L_Transform stores metadata and owned sub-images for one transform.
VP8L_Transform :: struct {
	kind:         Transform_Kind,
	bits:         u8,
	xsize:        u32,
	pred:         []u8,
	color:        []u32,
	palette:      []u32,
	palette_size: u32,
}

Huff_Group :: struct {
	trees: [5]Huff_Table,
}

VP8L_Decoder :: struct {
	allocator:  runtime.Allocator,
	br:         Bit_Reader,
	transforms: [VP8L_MAX_TRANSFORMS]VP8L_Transform,
	ntrans:     int,
}

// read_huffman_code reads one prefix-code description and builds/validates it.
@(private, require_results)
read_huffman_code :: proc(allocator: runtime.Allocator, br: ^Bit_Reader, alphabet: int, lengths: []u8, build: bool, out: ^Huff_Table) -> Error {
	for i in 0 ..< alphabet { lengths[i] = 0 }
	simple := br_read_bits(br, 1) != 0
	if simple {
		num_syms := br_read_bits(br, 1) + 1
		first8 := br_read_bits(br, 1) != 0
		sym0 := int(br_read_bits(br, first8 ? 8 : 1))
		if sym0 >= alphabet { return .Corrupt_Bitstream }
		lengths[sym0] = 1
		if num_syms == 2 {
			sym1 := int(br_read_bits(br, 8))
			if sym1 >= alphabet { return .Corrupt_Bitstream }
			lengths[sym1] = 1
		}
	} else {
		cl_lengths: [19]u8
		num_codes := int(br_read_bits(br, 4) + 4)
		for i in 0 ..< num_codes {
			cl_lengths[VP8L_CODE_LEN_ORDER[i]] = u8(br_read_bits(br, 3))
		}
		cl_table, cl_err := huff_build(cl_lengths[:], 19, allocator)
		if cl_err != .None { return cl_err }
		defer huff_destroy(&cl_table)
		max_symbol := alphabet
		if br_read_bits(br, 1) != 0 {
			len_bits := 2 + 2*int(br_read_bits(br, 3))
			max_symbol = 2 + int(br_read_bits(br, u32(len_bits)))
			if max_symbol > alphabet { return .Corrupt_Bitstream }
		}
		symbol := 0
		prev_len := 8
		for symbol < alphabet {
			if max_symbol == 0 { break }
			max_symbol -= 1
			code_len := int(huff_decode(br, &cl_table))
			if br.overrun { return .Corrupt_Bitstream }
			if code_len < 16 {
				lengths[symbol] = u8(code_len)
				if code_len != 0 { prev_len = code_len }
				symbol += 1
			} else {
				use_prev := code_len == 16
				slot := code_len - 16
				extra_bits: [3]u32 = {2, 3, 7}
				repeat_off: [3]int = {3, 3, 11}
				if slot < 0 || slot > 2 { return .Corrupt_Bitstream }
				repeat := int(br_read_bits(br, extra_bits[slot])) + repeat_off[slot]
				if symbol + repeat > alphabet { return .Corrupt_Bitstream }
				val := u8(use_prev ? prev_len : 0)
				for k in 0 ..< repeat {
					lengths[symbol + k] = val
				}
				symbol += repeat
			}
		}
	}
	if br.overrun { return .Corrupt_Bitstream }
	if !build { return .None }
	t, err := huff_build(lengths, alphabet, allocator)
	if err != .None { return err }
	out^ = t
	return .None
}

// validate_huffman_code consumes one unused group's five code descriptions.
@(private, require_results)
validate_huffman_code :: proc(allocator: runtime.Allocator, br: ^Bit_Reader, alphabet: int, lengths: []u8) -> Error {
	return read_huffman_code(allocator, br, alphabet, lengths, false, nil)
}

// lz77_value decodes a length/distance prefix symbol and its extra bits.
@(private, require_results)
lz77_value :: #force_inline proc (br: ^Bit_Reader, prefix: u32) -> u32 {
	if prefix < 4 {
		return prefix + 1
	}
	extra := (prefix - 2) >> 1
	offset := (u32(2) + (prefix & 1)) << extra
	return offset + br_read_bits(br, extra) + 1
}

// read_group_tables reads the five Huffman codes for every meta group slot.
@(private, require_results)
read_group_tables :: proc(d: ^VP8L_Decoder, max_group, green_alpha: int, needs_map: bool, mapping: []i32, groups: []Huff_Group, lengths: []u8) -> Error {
	alloc := d.allocator
	br := &d.br
	alphas: [5]int = {green_alpha, 256, 256, 256, 40}
	for i in 0 ..< max_group {
		slot := i
		store := true
		if needs_map {
			store = mapping[i] >= 0
			slot = int(mapping[i])
		}
		if store && slot >= len(groups) { store = false }
		for k in 0 ..< 5 {
			cerr: Error
			if store {
				cerr = read_huffman_code(alloc, br, alphas[k], lengths, true, &groups[slot].trees[k])
			} else {
				cerr = validate_huffman_code(alloc, br, alphas[k], lengths)
			}
			if cerr != .None { return cerr }
		}
	}
	return .None
}

// read_huffman_groups reads meta codes and the 5 code tables per group.
@(private, require_results)
read_huffman_groups :: proc(d: ^VP8L_Decoder, w, h: u32, cache_bits: u32, allow_meta: bool) -> (groups: []Huff_Group, meta_used: bool, entropy: []u16, meta_bits: u8, pref_w: u32, err: Error) {
	alloc := d.allocator
	br := &d.br
	lengths: [MAX_HUFF_ALPHABET]u8
	meta_bits = 0
	pref_w = 0
	max_group := 1
	entropy_img: []u32
	if allow_meta && br_read_bits(br, 1) != 0 {
		mb := u8(br_read_bits(br, 3) + 2)
		if br.overrun { return nil, false, nil, 0, 0, .Corrupt_Bitstream }
		pw := subsample_size(w, mb)
		ph := subsample_size(h, mb)
		entropy_img, err = decode_image_stream(d, pw, ph, false)
		if err != .None { return nil, false, nil, 0, 0, err }
		defer delete(entropy_img, alloc)
		pref_w = pw
		meta_bits = mb
		meta_used = true
		total := int(u64(pw) * u64(ph))
		// Compact used meta indices so malicious sparse images stay bounded.
		for i in 0 ..< total {
			g := int((entropy_img[i] >> 8) & 0xffff)
			if g + 1 > max_group { max_group = g + 1 }
		}
		mapping: []i32
		needs_map := max_group > 200 || max_group > total
		if needs_map {
			mapping = make([]i32, max_group, alloc)
			if mapping == nil { return nil, false, nil, 0, 0, .Out_Of_Memory }
			for i in 0 ..< max_group { mapping[i] = -1 }
		}
		defer delete(mapping, alloc)
		entropy = make([]u16, total, alloc)
		if entropy == nil { return nil, false, nil, 0, 0, .Out_Of_Memory }
		compact := 0
		for i in 0 ..< total {
			g := int((entropy_img[i] >> 8) & 0xffff)
			if needs_map {
				if mapping[g] < 0 {
					mapping[g] = i32(compact)
					compact += 1
				}
				entropy[i] = u16(mapping[g])
			} else {
				entropy[i] = u16(g)
			}
		}
		read_count := needs_map ? compact : max_group
		groups = make([]Huff_Group, read_count, alloc)
		if groups == nil { delete(entropy, alloc); return nil, false, nil, 0, 0, .Out_Of_Memory }
		// The bitstream still stores tables for every index up to max_group-1.
		remaining := u64(0)
		if br.bit_pos <= br.total_bits { remaining = br.total_bits - br.bit_pos }
		if u64(max_group)*20 > remaining + 64 {
			delete(entropy, alloc)
			destroy_groups(groups, alloc)
			return nil, false, nil, 0, 0, .Corrupt_Bitstream
		}
		green_alpha := VP8L_LITERAL_CODES + VP8L_LENGTH_CODES + int(cache_bits > 0 ? 1 << cache_bits : 0)
		if terr := read_group_tables(d, max_group, green_alpha, needs_map, mapping, groups, lengths[:]); terr != .None {
			delete(entropy, alloc); destroy_groups(groups, alloc)
			return nil, false, nil, 0, 0, terr
		}
		if br.overrun {
			delete(entropy, alloc); destroy_groups(groups, alloc)
			return nil, false, nil, 0, 0, .Corrupt_Bitstream
		}
		if len(groups) == 1 {
			meta_used = false
			delete(entropy, alloc)
			entropy = nil
		}
		return groups, meta_used, entropy, meta_bits, pref_w, .None
	}
	green_alpha := VP8L_LITERAL_CODES + VP8L_LENGTH_CODES + int(cache_bits > 0 ? 1 << cache_bits : 0)
	groups = make([]Huff_Group, 1, alloc)
	if groups == nil { return nil, false, nil, 0, 0, .Out_Of_Memory }
	alphas: [5]int = {green_alpha, 256, 256, 256, 40}
	for k in 0 ..< 5 {
		cerr := read_huffman_code(alloc, br, alphas[k], lengths[:], true, &groups[0].trees[k])
		if cerr != .None {
			destroy_groups(groups, alloc)
			return nil, false, nil, 0, 0, cerr
		}
	}
	if br.overrun {
		destroy_groups(groups, alloc)
		return nil, false, nil, 0, 0, .Corrupt_Bitstream
	}
	return groups, false, nil, 0, 0, .None
}

@(private, require_results)
cache_hash :: #force_inline proc "contextless" (p: u32, bits: u32) -> u32 {
	return (u32(0x1e35a7bd) * p) >> (32 - bits)
}

// decode_pixels decodes the entropy-coded LZ77/color-cache pixel stream.
@(private, require_results)
decode_pixels :: proc(d: ^VP8L_Decoder, w, h: u32, cache_bits: u32, groups: []Huff_Group, meta_used: bool, entropy: []u16, meta_bits: u8, pref_w: u32) -> (out: []u32, err: Error) {
	alloc := d.allocator
	br := &d.br
	total_u64 := u64(w) * u64(h)
	if total_u64 > u64(max(int)) { return nil, .Dimensions_Too_Large }
	pixels, merr := make([]u32, int(total_u64), alloc)
	if merr != nil { return nil, .Out_Of_Memory }
	defer if err != .None { delete(pixels, alloc) }
	cache: []u32
	if cache_bits > 0 {
		cache, merr = make([]u32, 1 << uint(cache_bits), alloc)
		if merr != nil { return nil, .Out_Of_Memory }
	}
	defer if cache != nil { delete(cache, alloc) }
	total := int(total_u64)
	pos := 0
	x := 0
	y := 0
	for pos < total {
		group := &groups[0]
		if meta_used {
			gi := int(entropy[int(y >> uint(meta_bits))*int(pref_w) + int(x >> uint(meta_bits))])
			if gi >= len(groups) { return nil, .Corrupt_Bitstream }
			group = &groups[gi]
		}
		sym := int(huff_decode(br, &group.trees[0]))
		if sym < VP8L_LITERAL_CODES {
			red := int(huff_decode(br, &group.trees[1]))
			blue := int(huff_decode(br, &group.trees[2]))
			alpha := int(huff_decode(br, &group.trees[3]))
			p := (u32(alpha) << 24) | (u32(red) << 16) | (u32(sym) << 8) | u32(blue)
			pixels[pos] = p
			if cache_bits > 0 { cache[cache_hash(p, cache_bits)] = p }
			pos += 1
			x += 1
			if x == int(w) { x = 0; y += 1 }
		} else if sym < VP8L_CACHE_LIMIT {
			length := int(lz77_value(br, u32(sym - 256)))
			dcode := int(huff_decode(br, &group.trees[4]))
			if dcode < 0 || dcode >= 40 {
				err = .Corrupt_Bitstream
				return nil, err
			}
			dist_code := int(lz77_value(br, u32(dcode)))
			dist := 0
			if dist_code <= 120 {
				plane := VP8L_CODE_TO_PLANE[dist_code - 1]
				yoff := int(plane >> 4)
				xoff := 8 - int(plane & 0x0f)
				dist = xoff + yoff*int(w)
				if dist < 1 { dist = 1 }
			} else {
				dist = dist_code - 120
			}
			if length <= 0 || dist <= 0 || dist > pos || length > total - pos {
				err = .Corrupt_Bitstream
				return nil, err
			}
			for k in 0 ..< length {
				p := pixels[pos + k - dist]
				pixels[pos + k] = p
				if cache_bits > 0 { cache[cache_hash(p, cache_bits)] = p }
			}
			pos += length
			nx := x + length
			y += nx / int(w)
			x = nx % int(w)
		} else {
			idx := sym - VP8L_CACHE_LIMIT
			if cache_bits == 0 || idx >= len(cache) {
				err = .Corrupt_Bitstream
				return nil, err
			}
			p := cache[idx]
			pixels[pos] = p
			cache[cache_hash(p, cache_bits)] = p
			pos += 1
			x += 1
			if x == int(w) { x = 0; y += 1 }
		}
		if br.overrun {
			err = .Corrupt_Bitstream
			return nil, err
		}
	}
	if br.overrun {
		err = .Corrupt_Bitstream
		return nil, err
	}
	return pixels, .None
}

// decode_image_stream parses transforms (level 0 only) and pixel data.
@(private, require_results)
decode_image_stream :: proc(d: ^VP8L_Decoder, xsize, ysize: u32, is_level0: bool) -> ([]u32, Error) {
	alloc := d.allocator
	br := &d.br
	coded_x := xsize
	if xsize == 0 || ysize == 0 { return nil, .Invalid_Dimensions }
	if is_level0 {
		for br_read_bits(br, 1) != 0 {
			if d.ntrans >= VP8L_MAX_TRANSFORMS { return nil, .Corrupt_Bitstream }
			typ := br_read_bits(br, 2)
			if br.overrun { return nil, .Corrupt_Bitstream }
			for i in 0 ..< d.ntrans {
				if u8(d.transforms[i].kind) == u8(typ) { return nil, .Corrupt_Bitstream }
			}
			t := &d.transforms[d.ntrans]
			t^ = {}
			t.kind = Transform_Kind(typ)
			t.xsize = coded_x
			d.ntrans += 1
			switch t.kind {
			case .Predictor, .Color:
				t.bits = u8(br_read_bits(br, 3) + 2)
				if br.overrun { return nil, .Corrupt_Bitstream }
				bw := subsample_size(coded_x, t.bits)
				bh := subsample_size(ysize, t.bits)
				sub, err := decode_image_stream(d, bw, bh, false)
				if err != .None { return nil, err }
				if t.kind == .Predictor {
					pred, merr := make([]u8, len(sub), alloc)
					if merr != nil { delete(sub, alloc); return nil, .Out_Of_Memory }
					for i in 0 ..< len(sub) { pred[i] = u8(sub[i] >> 8) }
					delete(sub, alloc)
					t.pred = pred
				} else {
					t.color = sub
				}
			case .Subtract_Green:
				// No transform payload.
			case .Color_Indexing:
				ncolors := br_read_bits(br, 8) + 1
				if br.overrun { return nil, .Corrupt_Bitstream }
				wb: u8 = ncolors > 16 ? 0 : ncolors > 4 ? 1 : ncolors > 2 ? 2 : 3
				t.bits = wb
				t.palette_size = ncolors
				coded_x = subsample_size(coded_x, wb)
				sub, err := decode_image_stream(d, ncolors, 1, false)
				if err != .None { return nil, err }
				for i in 1 ..< int(ncolors) {
					sub[i] = add_pixels_mod(sub[i], sub[i - 1])
				}
				t.palette = sub
			}
		}
		if br.overrun { return nil, .Corrupt_Bitstream }
	}
	cache_bits: u32 = 0
	if br_read_bits(br, 1) != 0 {
		cache_bits = br_read_bits(br, 4)
		if cache_bits < 1 || cache_bits > 11 { return nil, .Corrupt_Bitstream }
	}
	if br.overrun { return nil, .Corrupt_Bitstream }
	if u64(coded_x) * u64(ysize) > u64(max(int)) { return nil, .Dimensions_Too_Large }
	groups, meta_used, entropy, meta_bits, pref_w, gerr := read_huffman_groups(d, coded_x, ysize, cache_bits, is_level0)
	if gerr != .None { return nil, gerr }
	defer {
		destroy_groups(groups, alloc)
		if entropy != nil { delete(entropy, alloc) }
	}
	pixels, perr := decode_pixels(d, coded_x, ysize, cache_bits, groups, meta_used, entropy, meta_bits, pref_w)
	if perr != .None { return nil, perr }
	if !is_level0 {
		return pixels, .None
	}
	out, ierr := apply_inverse_transforms(d, pixels, coded_x, ysize, alloc)
	if ierr != .None { return nil, ierr }
	return out, .None
}

// vp8l_decode_stream_root decodes one image-stream starting at transforms bit.
@(private, require_results)
vp8l_decode_stream_root :: proc(allocator: runtime.Allocator, data: []u8, w, h: u32) -> ([]u32, Error) {
	if w == 0 || h == 0 { return nil, .Invalid_Dimensions }
	if u64(w) * u64(h) > u64(max(int)) { return nil, .Dimensions_Too_Large }
	d := VP8L_Decoder{
		allocator = allocator,
		br = br_init(data),
	}
	defer destroy_transforms(&d)
	pixels, err := decode_image_stream(&d, w, h, true)
	if err != .None { return nil, err }
	if d.br.overrun { delete(pixels, allocator); return nil, .Corrupt_Bitstream }
	return pixels, .None
}

// vp8l_decode_payload decodes the VP8L chunk body (signature+header validated).
@(require_results)
vp8l_decode_payload :: proc(payload: []u8, w, h: u32, opts: Decode_Options, allocator: runtime.Allocator) -> ([]u32, Error) {
	_ = opts
	if len(payload) < 5 { return nil, .Corrupt_Bitstream }
	if payload[0] != 0x2f || ((read_le32(payload, 1) >> 29) & 7) != 0 {
		return nil, .Corrupt_Bitstream
	}
	return vp8l_decode_stream_root(allocator, payload[5:], w, h)
}

// vp8l_decode_image_stream decodes a headerless image-stream (ALPH payload).
@(private, require_results)
vp8l_decode_image_stream :: proc(allocator: runtime.Allocator, data: []u8, w, h: u32) -> ([]u32, Error) {
	return vp8l_decode_stream_root(allocator, data, w, h)
}

@(private)
apply_inverse_transforms :: proc(d: ^VP8L_Decoder, pixels: []u32, start_w, h: u32, allocator: runtime.Allocator) -> ([]u32, Error) {
	cur := pixels
	cur_w := start_w
	for ti := d.ntrans - 1; ti >= 0; ti -= 1 {
		t := &d.transforms[ti]
		switch t.kind {
		case .Subtract_Green:
			inverse_subtract_green(cur)
		case .Predictor:
			if cur_w != t.xsize {
				delete(cur, allocator)
				return nil, .Corrupt_Bitstream
			}
			inverse_predictor(cur, cur_w, h, t)
		case .Color:
			if cur_w != t.xsize {
				delete(cur, allocator)
				return nil, .Corrupt_Bitstream
			}
			inverse_color_transform(cur, cur_w, h, t)
		case .Color_Indexing:
			new_w := t.xsize
			new_pix, merr := make([]u32, int(u64(new_w) * u64(h)), allocator)
			if merr != nil {
				delete(cur, allocator)
				return nil, .Out_Of_Memory
			}
			inverse_color_indexing(new_pix, new_w, h, cur, cur_w, t)
			delete(cur, allocator)
			cur = new_pix
			cur_w = new_w
		}
	}
	return cur, .None
}
