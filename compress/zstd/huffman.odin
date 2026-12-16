package zstd

HUF_MAX_BITS       :: 11
HUF_MAX_SYMBOLS    :: 256
HUF_MAX_TABLE_SIZE :: 1 << uint(HUF_MAX_BITS)

HUF_Table :: struct {
	max_bits: u8,
	symbols:  [HUF_MAX_TABLE_SIZE]u8,
	num_bits: [HUF_MAX_TABLE_SIZE]u8,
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
			out.symbols[j] = u8(i)
			out.num_bits[j] = u8(b)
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

// huf_decode_stream decodes one backward Huffman bitstream into dst.
@(require_results)
huf_decode_stream :: proc(table: ^HUF_Table, src: []u8, dst: []u8) -> Error {
	max_bits := int(table.max_bits)
	if max_bits <= 0 || max_bits > HUF_MAX_BITS {
		return .Corrupt_Huffman
	}
	br, ok := bbr_init(src)
	if !ok {
		return .Corrupt_Huffman
	}
	mask := (u32(1) << uint(max_bits)) - 1
	state := u32(bbr_read_bits(&br, max_bits))
	for i in 0..<len(dst) {
		sym := table.symbols[state]
		nb := int(table.num_bits[state])
		if nb <= 0 || nb > max_bits {
			return .Corrupt_Huffman
		}
		dst[i] = sym
		rest := u32(bbr_read_bits(&br, nb))
		state = ((state << uint(nb)) + rest) & mask
	}
	if br.bit_pos != -max_bits {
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
		err := huf_decode_stream(table, src[pos:pos + size], dst[offsets[i]:offsets[i] + lengths[i]])
		if err != .None {
			return err
		}
		pos += size
	}
	return .None
}
