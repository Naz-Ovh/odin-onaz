// VP8 keyframe decoder: boolean decoder, frame header, modes, tokens, MB loop.
package webp

import "base:runtime"

VP8_Segment_Hdr :: struct {
	enabled, update_map, update_data, abs: bool,
	quant_idx:  [4]i32,
	lf_level:   [4]i32,
	tree_probs: [3]u8,
}

VP8_Loopfilter_Hdr :: struct {
	use_simple:    bool,
	level:         u32,
	sharpness:     u32,
	delta_enabled: bool,
	ref_delta:     [4]i32,
	mode_delta:    [4]i32,
}

VP8_MB_Info :: struct {
	y_mode:     u8,
	uv_mode:    u8,
	segment_id: u8,
	skip_coeff: bool,
	has_coeff:  bool,
	bmodes:     [16]u8,
}

Token_Ctx :: [9]u8

Bool_Decoder :: struct {
	data:      []u8,
	pos:       int,
	range:     u32,
	value:     u32,
	bit_count: int,
}

@(private, require_results)
bd_init :: proc(data: []u8) -> Bool_Decoder {
	d: Bool_Decoder
	d.data = data
	d.range = 255
	if len(data) >= 2 {
		d.value = (u32(data[0]) << 8) | u32(data[1])
		d.pos = 2
	} else {
		d.value = 0
		d.pos = len(data)
	}
	return d
}

@(private, require_results)
bd_get :: #force_inline proc (d: ^Bool_Decoder, prob: u32) -> int {
	split := 1 + (((d.range - 1) * prob) >> 8)
	sval := split << 8
	ret := 0
	if d.value >= sval {
		ret = 1
		d.range -= split
		d.value -= sval
	} else {
		d.range = split
	}
	for d.range < 128 {
		d.value <<= 1
		d.range <<= 1
		d.bit_count += 1
		if d.bit_count == 8 {
			d.bit_count = 0
			if d.pos < len(d.data) {
				d.value |= u32(d.data[d.pos])
				d.pos += 1
			}
		}
	}
	return ret
}

@(private, require_results)
bd_get_bit :: #force_inline proc (d: ^Bool_Decoder) -> int {
	return bd_get(d, 128)
}

@(private, require_results)
bd_get_uint :: proc(d: ^Bool_Decoder, bits: int) -> u32 {
	v: u32
	for _ in 0 ..< bits {
		v = (v << 1) | u32(bd_get(d, 128))
	}
	return v
}

@(private, require_results)
bd_get_int :: proc(d: ^Bool_Decoder, bits: int) -> i32 {
	z := i32(bd_get_uint(d, bits))
	if bd_get_bit(d) != 0 { return -z }
	return z
}

@(private, require_results)
bd_maybe_get_int :: proc(d: ^Bool_Decoder, bits: int) -> i32 {
	if bd_get_bit(d) != 0 { return bd_get_int(d, bits) }
	return 0
}

@(private, require_results)
bd_read_tree :: proc(d: ^Bool_Decoder, tree: []i8, probs: []u8) -> int {
	i := 0
	for {
		bit := bd_get(d, u32(probs[i >> 1]))
		i = int(tree[i + bit])
		if i <= 0 { return -i }
	}
}

@(private, require_results)
read_segment_id :: proc(d: ^Bool_Decoder, seg: ^VP8_Segment_Hdr) -> u8 {
	if bd_get(d, u32(seg.tree_probs[0])) != 0 {
		return u8(2 + bd_get(d, u32(seg.tree_probs[2])))
	}
	return u8(bd_get(d, u32(seg.tree_probs[1])))
}

@(private, require_results)
vp8_map_bmode :: #force_inline proc "contextless" (ymode: u8) -> u8 {
	switch ymode {
	case 0: return 0 // DC -> B_DC
	case 1: return 2 // V  -> B_VE
	case 2: return 3 // H  -> B_HE
	case 3: return 1 // TM -> B_TM
	}
	return 0
}

@(private, require_results)
above_block_mode :: proc(grid: []VP8_MB_Info, gw, mb_idx, b: int) -> int {
	if b < 4 {
		am := &grid[mb_idx - gw]
		if am.y_mode == 4 {
			return int(am.bmodes[b + 12])
		}
		return int(vp8_map_bmode(am.y_mode))
	}
	return int(grid[mb_idx].bmodes[b - 4])
}

@(private, require_results)
left_block_mode :: proc(grid: []VP8_MB_Info, mb_idx, b: int) -> int {
	if (b & 3) == 0 {
		lm := &grid[mb_idx - 1]
		if lm.y_mode == 4 {
			return int(lm.bmodes[b + 3])
		}
		return int(vp8_map_bmode(lm.y_mode))
	}
	return int(grid[mb_idx].bmodes[b - 1])
}

@(private, rodata)
VP8_LEFT_CTX := [25]u8{
	0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3,
	4, 4, 5, 5, 6, 6, 7, 7, 8,
}

@(private, rodata)
VP8_ABOVE_CTX := [25]u8{
	0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3,
	4, 5, 4, 5, 6, 7, 6, 7, 8,
}

@(private, rodata)
VP8_EXTRA_PROBS := [121]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	159, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	145, 165, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	140, 148, 173, 0, 0, 0, 0, 0, 0, 0, 0,
	135, 140, 155, 176, 0, 0, 0, 0, 0, 0, 0,
	130, 134, 141, 157, 180, 0, 0, 0, 0, 0, 0,
	129, 130, 133, 140, 153, 177, 196, 230, 243, 254, 254,
}

@(private, require_results)
vp8_extra_value :: proc(br: ^Bool_Decoder, tok: int) -> i32 {
	base_vals: [12]i32 = {0, 1, 2, 3, 4, 5, 7, 11, 19, 35, 67, 0}
	lengths: [12]int = {-1, 0, 0, 0, 0, 0, 1, 2, 3, 4, 10, -1}
	v := base_vals[tok]
	n := lengths[tok]
	for bit := n; bit >= 0; bit -= 1 {
		v += i32(bd_get(br, u32(VP8_EXTRA_PROBS[tok*11 + bit]))) << uint(bit)
	}
	return v
}

// decode_token_block decodes one 4x4 DCT/WHT coefficient block.
@(private, require_results)
decode_token_block :: proc(br: ^Bool_Decoder, left: ^Token_Ctx, above: ^Token_Ctx, block_idx, typ: int, dqf_dc, dqf_ac: i32, coeffs: [^]i32, probs: [^]u8) -> bool {
	li := int(VP8_LEFT_CTX[block_idx])
	ai := int(VP8_ABOVE_CTX[block_idx])
	ctx := int(left[li]) + int(above[ai])
	start := typ == 0 ? 1 : 0
	c := start
	base := typ * 264 // 8 bands * 3 contexts * 11 nodes
	skip_eob := false
	has := false
	out := ptr_i32(coeffs, block_idx*16)
	for {
		band := int(VP8_COEFF_BANDS[c])
		prob := base + (band*3 + ctx)*11
		if !skip_eob {
			if bd_get(br, u32(probs[prob + 0])) == 0 {
				break
			}
		}
		if bd_get(br, u32(probs[prob + 1])) == 0 {
			if c < 15 {
				c += 1
				ctx = 0
				skip_eob = true
				continue
			}
			break
		}
		skip_eob = false
		absval: i32
		if bd_get(br, u32(probs[prob + 2])) == 0 {
			absval = 1
		} else if bd_get(br, u32(probs[prob + 3])) == 0 {
			if bd_get(br, u32(probs[prob + 4])) == 0 {
				absval = 2
			} else if bd_get(br, u32(probs[prob + 5])) == 0 {
				absval = 3
			} else {
				absval = 4
			}
		} else if bd_get(br, u32(probs[prob + 6])) == 0 {
			if bd_get(br, u32(probs[prob + 7])) == 0 {
				absval = vp8_extra_value(br, 5)
			} else {
				absval = vp8_extra_value(br, 6)
			}
		} else if bd_get(br, u32(probs[prob + 8])) == 0 {
			if bd_get(br, u32(probs[prob + 9])) == 0 {
				absval = vp8_extra_value(br, 7)
			} else {
				absval = vp8_extra_value(br, 8)
			}
		} else if bd_get(br, u32(probs[prob + 10])) == 0 {
			absval = vp8_extra_value(br, 9)
		} else {
			absval = vp8_extra_value(br, 10)
		}
		val := absval
		if bd_get_bit(br) != 0 { val = -val }
		val *= c == 0 ? dqf_dc : dqf_ac
		out[int(VP8_ZIGZAG[c])] = val
		has = true
		if c < 15 {
			c += 1
			ctx = absval == 1 ? 1 : 2
			continue
		}
		break
	}
	t := u8(c != start ? 1 : 0)
	left[li] = t
	above[ai] = t
	return has
}

// decode_mb_tokens decodes all 24/25 blocks of one macroblock.
@(private)
decode_mb_tokens :: proc(br: ^Bool_Decoder, left: ^Token_Ctx, above: ^Token_Ctx, y_mode: int, coeffs: ^[400]i32, probs: ^[1056]u8, dq: ^VP8_Dequant) -> bool {
	has_any := false
	pp := ([^]u8)(&probs[0])
	cp := ([^]i32)(&coeffs[0])
	if y_mode != 4 {
		if decode_token_block(br, left, above, 24, 1, dq.y2_dc, dq.y2_ac, cp, pp) {
			has_any = true
		}
		for b in 0 ..< 16 {
			if decode_token_block(br, left, above, b, 0, dq.y1_dc, dq.y1_ac, cp, pp) {
				has_any = true
			}
		}
	} else {
		for b in 0 ..< 16 {
			if decode_token_block(br, left, above, b, 3, dq.y1_dc, dq.y1_ac, cp, pp) {
				has_any = true
			}
		}
	}
	for b in 16 ..< 24 {
		if decode_token_block(br, left, above, b, 2, dq.uv_dc, dq.uv_ac, cp, pp) {
			has_any = true
		}
	}
	return has_any
}

@(private)
reset_mb_contexts :: proc(left: ^Token_Ctx, above: ^Token_Ctx, y_mode: int) {
	for i in 0 ..< 8 {
		left[i] = 0
		above[i] = 0
	}
	if y_mode != 4 {
		left[8] = 0
		above[8] = 0
	}
}

@(private)
vp8_fixup_left :: proc(p: [^]u8, width, stride, row, mode: int) {
	if mode == 0 && row > 0 {
		above := ptr_u8(p, -stride)
		for i in 0 ..< width {
			p[-1 + i*stride] = above[i]
		}
		return
	}
	left := ptr_u8(p, -1 - stride)
	for i in 0 ..= width {
		left[i*stride] = 129
	}
}

@(private)
vp8_fixup_above :: proc(p: [^]u8, width, stride, col, mode: int) {
	above := ptr_u8(p, -stride)
	if mode == 0 && col > 0 {
		for i in 0 ..< width {
			above[i] = p[-1 + i*stride]
		}
	} else {
		for i in -1 ..< width {
			above[i] = 127
		}
	}
	for i in 0 ..< 4 {
		above[width + i] = 127
	}
}

@(private, require_results)
parse_token_partitions :: proc(rest: []u8, partitions: int) -> (parts: [8][]u8, err: Error) {
	hlen := 3 * (partitions - 1)
	if len(rest) < hlen {
		return parts, .Corrupt_Bitstream
	}
	total_data := len(rest) - hlen
	sizes: [8]int
	sum := 0
	for i in 0 ..< partitions - 1 {
		sz := int(read_le24(rest, i*3))
		if sz < 0 || sz > total_data - sum {
			return parts, .Corrupt_Bitstream
		}
		sizes[i] = sz
		sum += sz
	}
	sizes[partitions - 1] = total_data - sum
	off := hlen
	for i in 0 ..< partitions {
		parts[i] = rest[off:off + sizes[i]]
		off += sizes[i]
	}
	return parts, .None
}

VP8_Frame_Header :: struct {
	w, h:          u32,
	part0_sz:      int,
	partitions:    int,
	parts:         [8][]u8,
	seg:           VP8_Segment_Hdr,
	lf:            VP8_Loopfilter_Hdr,
	dq:            [4]VP8_Dequant,
	coeff_probs:   [1056]u8,
	skip_enabled:  bool,
	skip_prob:     u8,
	bd:            Bool_Decoder,
}

// vp8_parse_keyframe_header decodes the unpredicted key-frame header and
// partition layout from the first VP8 partition.
@(private, require_results)
vp8_parse_keyframe_header :: proc(vp8: []u8, opts: Decode_Options) -> (hdr: VP8_Frame_Header, err: Error) {
	w, h, herr := parse_vp8_header(vp8)
	if herr != .None { return {}, herr }
	if _, verr := validate_dimensions(w, h, opts); verr != .None { return {}, verr }
	raw := u32(vp8[0]) | (u32(vp8[1]) << 8) | (u32(vp8[2]) << 16)
	part0_sz := int((raw >> 5) & 0x7ffff)
	if u64(len(vp8)) <= u64(10 + part0_sz) { return {}, .Corrupt_Bitstream }
	hdr.w, hdr.h, hdr.part0_sz = w, h, part0_sz
	bd := bd_init(vp8[10 : 10 + part0_sz])
	cs := bd_get_bit(&bd)
	_ = bd_get_bit(&bd)
	if cs != 0 { return {}, .Unsupported_Feature }
	seg := &hdr.seg
	seg.enabled = bd_get_bit(&bd) != 0
	if seg.enabled {
		seg.update_map = bd_get_bit(&bd) != 0
		seg.update_data = bd_get_bit(&bd) != 0
		if seg.update_data {
			seg.abs = bd_get_bit(&bd) != 0
			for i in 0 ..< 4 { seg.quant_idx[i] = bd_maybe_get_int(&bd, 7) }
			for i in 0 ..< 4 { seg.lf_level[i] = bd_maybe_get_int(&bd, 6) }
		}
		if seg.update_map {
			for i in 0 ..< 3 {
				seg.tree_probs[i] = bd_get_bit(&bd) != 0 ? u8(bd_get_uint(&bd, 8)) : 255
			}
		}
	}
	lf := &hdr.lf
	lf.use_simple = bd_get_bit(&bd) != 0
	lf.level = bd_get_uint(&bd, 6)
	lf.sharpness = bd_get_uint(&bd, 3)
	lf.delta_enabled = bd_get_bit(&bd) != 0
	if lf.delta_enabled && bd_get_bit(&bd) != 0 {
		for i in 0 ..< 4 { lf.ref_delta[i] = bd_maybe_get_int(&bd, 6) }
		for i in 0 ..< 4 { lf.mode_delta[i] = bd_maybe_get_int(&bd, 6) }
	}
	hdr.partitions = 1 << uint(bd_get_uint(&bd, 2))
	parts, perr := parse_token_partitions(vp8[10 + part0_sz:], hdr.partitions)
	if perr != .None { return {}, perr }
	hdr.parts = parts
	q_index := i32(bd_get_uint(&bd, 7))
	y1d := bd_maybe_get_int(&bd, 4)
	y2dcd := bd_maybe_get_int(&bd, 4)
	y2acd := bd_maybe_get_int(&bd, 4)
	uvdc := bd_maybe_get_int(&bd, 4)
	uvac := bd_maybe_get_int(&bd, 4)
	_ = bd_get_bit(&bd)
	hdr.coeff_probs = VP8_DEFAULT_COEFF_PROBS
	for i in 0 ..< 4 {
		for j in 0 ..< 8 {
			for k in 0 ..< 3 {
				for l in 0 ..< 11 {
					idx := ((i*8 + j)*3 + k)*11 + l
					if bd_get(&bd, u32(VP8_COEFF_UPDATE_PROBS[idx])) != 0 {
						hdr.coeff_probs[idx] = u8(bd_get_uint(&bd, 8))
					}
				}
			}
		}
	}
	hdr.skip_enabled = bd_get_bit(&bd) != 0
	if hdr.skip_enabled { hdr.skip_prob = u8(bd_get_uint(&bd, 8)) }
	hdr.dq = vp8_compute_dequant(seg.enabled, seg.abs, seg.quant_idx, q_index, y1d, y2dcd, y2acd, uvdc, uvac)
	hdr.bd = bd
	return hdr, .None
}

// vp8_decode_keyframe decodes one intra-only VP8 key frame into YUV planes.
@(private, require_results)
vp8_decode_keyframe :: proc(vp8: []u8, opts: Decode_Options, allocator: runtime.Allocator) -> (yuv: YUV, err: Error) {
	hdr, herr := vp8_parse_keyframe_header(vp8, opts)
	if herr != .None { return {}, herr }
	planes, yerr := vp8_yuv_create(hdr.w, hdr.h, allocator)
	if yerr != .None { return {}, yerr }
	defer if err != .None { vp8_yuv_destroy(&planes) }
	mb_cols := int((hdr.w + 15) / 16)
	mb_rows := int((hdr.h + 15) / 16)
	gw := mb_cols + 1
	gh := mb_rows + 1
	grid, gerr := make([]VP8_MB_Info, gw*gh, allocator)
	if gerr != nil { err = .Out_Of_Memory; return {}, err }
	defer delete(grid, allocator)
	above_ctx, aerr := make([]Token_Ctx, mb_cols, allocator)
	if aerr != nil { err = .Out_Of_Memory; return {}, err }
	defer delete(above_ctx, allocator)
	bd := hdr.bd
	tok_dec: [8]Bool_Decoder
	for i in 0 ..< hdr.partitions { tok_dec[i] = bd_init(hdr.parts[i]) }
	for row in 0 ..< mb_rows {
		left_ctx: Token_Ctx
		part := row & (hdr.partitions - 1)
		tok := &tok_dec[part]
		for col in 0 ..< mb_cols {
			mb_idx := (row + 1)*gw + col + 1
			mb := &grid[mb_idx]
			if hdr.seg.update_map { mb.segment_id = read_segment_id(&bd, &hdr.seg) } else { mb.segment_id = 0 }
			if hdr.skip_enabled { mb.skip_coeff = bd_get(&bd, u32(hdr.skip_prob)) != 0 } else { mb.skip_coeff = false }
			y_mode := bd_read_tree(&bd, VP8_KF_YMODE_TREE[:], VP8_KF_YMODE_PROBS[:])
			mb.y_mode = u8(y_mode)
			if y_mode == 4 {
				for b in 0 ..< 16 {
					am := above_block_mode(grid, gw, mb_idx, b)
					lm := left_block_mode(grid, mb_idx, b)
					off := (am*10 + lm)*9
					mb.bmodes[b] = u8(bd_read_tree(&bd, VP8_B_MODE_TREE[:], VP8_KF_BMODE_PROBS[off:off + 9]))
				}
			}
			uv_mode := bd_read_tree(&bd, VP8_UV_MODE_TREE[:], VP8_KF_UVMODE_PROBS[:])
			mb.uv_mode = u8(uv_mode)
			coeffs: [400]i32
			if mb.skip_coeff {
				reset_mb_contexts(&left_ctx, &above_ctx[col], y_mode)
				mb.has_coeff = false
			} else {
				mb.has_coeff = decode_mb_tokens(tok, &left_ctx, &above_ctx[col], y_mode, &coeffs, &hdr.coeff_probs, &hdr.dq[mb.segment_id])
			}
			y_ptr := vp8_ptr(planes.y, planes.y_origin + row*16*planes.y_stride + col*16)
			u_ptr := vp8_ptr(planes.u, planes.uv_origin + row*8*planes.uv_stride + col*8)
			v_ptr := vp8_ptr(planes.v, planes.uv_origin + row*8*planes.uv_stride + col*8)
			if col == 0 {
				vp8_fixup_left(y_ptr, 16, planes.y_stride, row, y_mode)
				vp8_fixup_left(u_ptr, 8, planes.uv_stride, row, uv_mode)
				vp8_fixup_left(v_ptr, 8, planes.uv_stride, row, uv_mode)
				if row == 0 { y_ptr[-planes.y_stride - 1] = 127 }
			}
			if row == 0 {
				vp8_fixup_above(y_ptr, 16, planes.y_stride, col, y_mode)
				vp8_fixup_above(u_ptr, 8, planes.uv_stride, col, uv_mode)
				vp8_fixup_above(v_ptr, 8, planes.uv_stride, col, uv_mode)
			}
			vp8_predict_intra_luma(y_ptr, planes.y_stride, y_mode, ([^]u8)(&mb.bmodes[0]), ([^]i32)(&coeffs[0]))
			vp8_predict_intra_chroma(u_ptr, v_ptr, planes.uv_stride, uv_mode, ([^]i32)(&coeffs[0]))
		}
		end_ptr := vp8_ptr(planes.y, planes.y_origin + row*16*planes.y_stride + mb_cols*16)
		lastv := end_ptr[-1 + 15*planes.y_stride]
		for j in 0 ..< 4 { end_ptr[15*planes.y_stride + j] = lastv }
		if hdr.lf.level != 0 && row > 0 {
			vp8_loopfilter_row(&planes, grid, gw, row - 1, mb_cols, &hdr.lf, &hdr.seg)
		}
	}
	if hdr.lf.level != 0 {
		vp8_loopfilter_row(&planes, grid, gw, mb_rows - 1, mb_cols, &hdr.lf, &hdr.seg)
	}
	yuv = planes
	return yuv, .None
}
