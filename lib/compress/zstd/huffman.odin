package zstd

HUF_MAX_BITS       :: 11
HUF_MAX_SYMBOLS    :: 256
HUF_MAX_TABLE_SIZE :: 1 << uint(HUF_MAX_BITS)

// Each entry packs the decoded symbol in the low byte and its bit length in
// the high byte, so one u16 load yields both fields.
HUF_Table :: struct {
	max_bits: u8,
	entries:  [HUF_MAX_TABLE_SIZE]u16,
}

// huf_build_from_weights builds a canonical decoding table from transmitted weights.
@(require_results)
huf_build_from_weights :: proc(out: ^HUF_Table, weights: []u8) -> Error {
	n := len(weights)
	if n == 0 || n + 1 > HUF_MAX_SYMBOLS {
		return .Corrupt_Huffman
	}

	weight_sum: u64
	for w in weights {
		if w > HUF_MAX_BITS {
			return .Corrupt_Huffman
		}
		if w > 0 {
			weight_sum += u64(1) << uint(w - 1)
		}
	}
	if weight_sum == 0 || weight_sum > u64(max(u32)) {
		return .Corrupt_Huffman
	}
	max_bits := high_bit_u32(u32(weight_sum)) + 1
	if max_bits < 1 || max_bits > HUF_MAX_BITS {
		return .Corrupt_Huffman
	}
	total := u64(1) << uint(max_bits)
	if weight_sum >= total {
		return .Corrupt_Huffman
	}
	leftover := total - weight_sum
	if leftover == 0 || (leftover & (leftover - 1)) != 0 {
		return .Corrupt_Huffman
	}
	last_weight := high_bit_u32(u32(leftover)) + 1
	if last_weight < 1 || last_weight > max_bits {
		return .Corrupt_Huffman
	}

	bits: [HUF_MAX_SYMBOLS]u8
	num_symbs := n + 1
	for i in 0..<n {
		w := int(weights[i])
		if w > 0 {
			b := max_bits + 1 - w
			if b < 1 || b > max_bits {
				return .Corrupt_Huffman
			}
			bits[i] = u8(b)
		}
	}
	last_bits := max_bits + 1 - last_weight
	if last_bits < 1 || last_bits > max_bits {
		return .Corrupt_Huffman
	}
	bits[n] = u8(last_bits)

	rank_count: [HUF_MAX_BITS + 1]int
	for i in 0..<num_symbs {
		b := int(bits[i])
		if b > max_bits {
			return .Corrupt_Huffman
		}
		rank_count[b] += 1
	}
	if rank_count[max_bits] < 2 || (rank_count[max_bits] & 1) != 0 {
		return .Corrupt_Huffman
	}

	rank_idx: [HUF_MAX_BITS + 1]int
	rank_idx[max_bits] = 0
	for i := max_bits; i >= 1; i -= 1 {
		rank_idx[i - 1] = rank_idx[i] + rank_count[i] * (1 << uint(max_bits - i))
	}
	table_size := 1 << uint(max_bits)
	if rank_idx[0] != table_size {
		return .Corrupt_Huffman
	}

	out.max_bits = u8(max_bits)
	for i in 0..<num_symbs {
		b := int(bits[i])
		if b == 0 {
			continue
		}
		code := rank_idx[b]
		length := 1 << uint(max_bits - b)
		if code < 0 || length <= 0 || code + length > table_size {
			return .Corrupt_Huffman
		}
		for j in code..<code + length {
			out.entries[j] = u16(i) | u16(b) << 8
		}
		rank_idx[b] += length
	}
	return .None
}

// huf_read_table parses a Huffman tree description and returns its byte size.
@(require_results)
huf_read_table :: proc(out: ^HUF_Table, src: []u8) -> (consumed: int, err: Error) {
	if len(src) == 0 {
		return 0, .Corrupt_Huffman
	}
	header := int(src[0])
	if header >= 128 {
		num_weights := header - 127
		bytes := (num_weights + 1) / 2
		if 1 + bytes > len(src) {
			return 0, .Corrupt_Huffman
		}
		weights: [HUF_MAX_SYMBOLS]u8
		for i in 0..<num_weights {
			b := src[1 + i / 2]
			if (i & 1) == 0 {
				weights[i] = b >> 4
			} else {
				weights[i] = b & 0xf
			}
		}
		build_err := huf_build_from_weights(out, weights[:num_weights])
		if build_err != .None {
			return 0, build_err
		}
		return 1 + bytes, .None
	}

	if header == 0 || 1 + header > len(src) {
		return 0, .Corrupt_Huffman
	}
	section := src[1:1 + header]
	fse_table: FSE_Table
	table_bytes, fse_err := fse_read_table_description(&fse_table, section, HUF_MAX_BITS, 6)
	if fse_err != .None {
		return 0, .Corrupt_FSE
	}
	if table_bytes >= len(section) {
		return 0, .Corrupt_Huffman
	}
	weights: [HUF_MAX_SYMBOLS - 1]u8
	count, dec_err := fse_decode_interleaved2(&fse_table, section[table_bytes:], weights[:])
	if dec_err != .None {
		return 0, .Corrupt_FSE
	}
	if count == 0 || count > HUF_MAX_SYMBOLS - 1 {
		return 0, .Corrupt_Huffman
	}
	build_err := huf_build_from_weights(out, weights[:count])
	if build_err != .None {
		return 0, build_err
	}
	return 1 + header, .None
}

// huf_decode_step decodes one symbol and advances state and bit_pos.
// #no_bounds_check safety: caller keeps state masked below 1<<max_bits with
// max_bits <= HUF_MAX_BITS, so entries[state] is inside the 2048-entry table.
@(require_results)
huf_decode_step :: #force_inline proc(
	entries: ^[HUF_MAX_TABLE_SIZE]u16,
	data: []u8,
	bit_pos: ^int,
	state: ^u32,
	mask: u32,
	max_bits: int,
) -> (u8, bool) #no_bounds_check {
	entry := entries[state^]
	sym := u8(entry & 0xff)
	nb := int(entry >> 8)
	if nb <= 0 || nb > max_bits {
		return 0, false
	}
	rest := u32(bbr_read_fast(data, bit_pos, nb))
	state^ = ((state^ << uint(nb)) + rest) & mask
	return sym, true
}

// huf_decode_stream decodes one backward Huffman bitstream into dst.
// #no_bounds_check safety: state is always masked below 1<<max_bits with
// max_bits <= HUF_MAX_BITS, so table.entries[state] stays within the table;
// dst[i] is covered by the range loop; bbr_read_fast proves its load bounds.
@(require_results)
huf_decode_stream :: proc(table: ^HUF_Table, src: []u8, dst: []u8) -> Error #no_bounds_check {
	max_bits := int(table.max_bits)
	if max_bits <= 0 || max_bits > HUF_MAX_BITS {
		return .Corrupt_Huffman
	}
	br, ok := bbr_init(src)
	if !ok {
		return .Corrupt_Huffman
	}
	mask := (u32(1) << uint(max_bits)) - 1
	bit_pos := br.bit_pos
	state := u32(bbr_read_fast(src, &bit_pos, max_bits))
	for i in 0..<len(dst) {
		sym, step_ok := huf_decode_step(&table.entries, src, &bit_pos, &state, mask, max_bits)
		if !step_ok {
			return .Corrupt_Huffman
		}
		dst[i] = sym
	}
	if bit_pos != -max_bits {
		return .Corrupt_Huffman
	}
	return .None
}

// huf_decode_four_fast decodes four equal-ish streams in lockstep for ILP.
// #no_bounds_check safety: every dst index is bounded by its loop range and
// every table lookup goes through huf_decode_step's masked-state invariant.
@(require_results)
huf_decode_four_fast :: proc(
	table: ^HUF_Table,
	s0, s1, s2, s3: []u8,
	d0, d1, d2, d3: []u8,
) -> Error #no_bounds_check {
	max_bits := int(table.max_bits)
	if max_bits <= 0 || max_bits > HUF_MAX_BITS {
		return .Corrupt_Huffman
	}
	br0, ok0 := bbr_init(s0)
	br1, ok1 := bbr_init(s1)
	br2, ok2 := bbr_init(s2)
	br3, ok3 := bbr_init(s3)
	if !ok0 || !ok1 || !ok2 || !ok3 {
		return .Corrupt_Huffman
	}
	mask := (u32(1) << uint(max_bits)) - 1
	p0, p1, p2, p3 := br0.bit_pos, br1.bit_pos, br2.bit_pos, br3.bit_pos
	st0 := u32(bbr_read_fast(s0, &p0, max_bits))
	st1 := u32(bbr_read_fast(s1, &p1, max_bits))
	st2 := u32(bbr_read_fast(s2, &p2, max_bits))
	st3 := u32(bbr_read_fast(s3, &p3, max_bits))
	entries := &table.entries
	m := min(min(len(d0), len(d1)), min(len(d2), len(d3)))
	for i in 0..<m {
		v0, k0 := huf_decode_step(entries, s0, &p0, &st0, mask, max_bits)
		v1, k1 := huf_decode_step(entries, s1, &p1, &st1, mask, max_bits)
		v2, k2 := huf_decode_step(entries, s2, &p2, &st2, mask, max_bits)
		v3, k3 := huf_decode_step(entries, s3, &p3, &st3, mask, max_bits)
		if !k0 || !k1 || !k2 || !k3 {
			return .Corrupt_Huffman
		}
		d0[i] = v0
		d1[i] = v1
		d2[i] = v2
		d3[i] = v3
	}
	for i in m..<len(d0) {
		v, k := huf_decode_step(entries, s0, &p0, &st0, mask, max_bits)
		if !k {
			return .Corrupt_Huffman
		}
		d0[i] = v
	}
	for i in m..<len(d1) {
		v, k := huf_decode_step(entries, s1, &p1, &st1, mask, max_bits)
		if !k {
			return .Corrupt_Huffman
		}
		d1[i] = v
	}
	for i in m..<len(d2) {
		v, k := huf_decode_step(entries, s2, &p2, &st2, mask, max_bits)
		if !k {
			return .Corrupt_Huffman
		}
		d2[i] = v
	}
	for i in m..<len(d3) {
		v, k := huf_decode_step(entries, s3, &p3, &st3, mask, max_bits)
		if !k {
			return .Corrupt_Huffman
		}
		d3[i] = v
	}
	if p0 != -max_bits || p1 != -max_bits || p2 != -max_bits || p3 != -max_bits {
		return .Corrupt_Huffman
	}
	return .None
}

// huf_decode_section decodes a 1-stream or 4-stream Huffman literals payload.
@(require_results)
huf_decode_section :: proc(table: ^HUF_Table, src: []u8, dst: []u8, four_streams: bool) -> Error {
	if !four_streams {
		return huf_decode_stream(table, src, dst)
	}
	if len(src) < 6 {
		return .Corrupt_Huffman
	}
	c1 := int(u16(src[0]) | u16(src[1]) << 8)
	c2 := int(u16(src[2]) | u16(src[3]) << 8)
	c3 := int(u16(src[4]) | u16(src[5]) << 8)
	total := len(src) - 6
	if c1 > total || c2 > total - c1 || c3 > total - c1 - c2 {
		return .Corrupt_Huffman
	}
	c4 := total - c1 - c2 - c3
	regen := len(dst)
	seg := (regen + 3) / 4
	if seg * 3 > regen {
		return .Corrupt_Literals
	}
	csizes := [4]int{c1, c2, c3, c4}
	offsets := [4]int{0, seg, seg * 2, seg * 3}
	lengths := [4]int{seg, seg, seg, regen - seg * 3}
	pos := 6
	for i in 0..<4 {
		size := csizes[i]
		if size < 0 || size > len(src) - pos {
			return .Corrupt_Huffman
		}
		pos += size
	}
	slices: [4][]u8
	out_slices: [4][]u8
	pos = 6
	for i in 0..<4 {
		size := csizes[i]
		slices[i] = src[pos:pos + size]
		out_slices[i] = dst[offsets[i]:offsets[i] + lengths[i]]
		pos += size
	}
	if lengths[0] > 0 && lengths[1] > 0 && lengths[2] > 0 && lengths[3] > 0 {
		return huf_decode_four_fast(
			table,
			slices[0], slices[1], slices[2], slices[3],
			out_slices[0], out_slices[1], out_slices[2], out_slices[3],
		)
	}
	for i in 0..<4 {
		err := huf_decode_stream(table, slices[i], out_slices[i])
		if err != .None {
			return err
		}
	}
	return .None
}
