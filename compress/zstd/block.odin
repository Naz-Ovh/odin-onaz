package zstd

MAX_BLOCK_SIZE   :: 128 * 1024
MAX_LITERAL_SIZE :: 128 * 1024

ll_base := [36]u32{
	0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
	16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024,
	2048, 4096, 8192, 16384, 32768, 65536,
}

ll_extra := [36]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
	13, 14, 15, 16,
}

ml_base := [53]u32{
	3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
	19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
	35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
	4099, 8195, 16387, 32771, 65539,
}

ml_extra := [53]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
	12, 13, 14, 15, 16,
}

Output_Mode :: enum {
	Direct,
	Stream,
}

Window_Ring :: struct {
	data:    []u8,
	start:   int,
	len:     int,
	end_pos: u64,
}

Output_Target :: struct {
	mode:            Output_Mode,
	data:            []u8,
	base_pos:        u64,
	frame_pos:       u64,
	block_start_pos: u64,
	block_max:       u64,
	window_size:     u64,
	has_fcs:         bool,
	fcs:             u64,
	dict_content:    []u8,
	window:          ^Window_Ring,
}

ensure_literals :: proc(d: ^Decoder, n: int) -> ([]u8, Error) {
	if n < 0 || n > MAX_LITERAL_SIZE {
		return nil, .Corrupt_Literals
	}
	if n <= len(d.literals) {
		return d.literals[:n], .None
	}
	alloc := decoder_allocator(d)
	buf, aerr := make([]u8, n, alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if len(d.literals) > 0 {
		delete(d.literals, alloc)
	}
	d.literals = buf
	return buf, .None
}

@(require_results)
out_ensure_space :: proc(out: ^Output_Target, n: u64) -> (local_start: int, err: Error) {
	if out.frame_pos > max(u64) - n {
		return 0, .Corrupt_Frame
	}
	new_pos := out.frame_pos + n
	if out.has_fcs && new_pos > out.fcs {
		return 0, .Corrupt_Frame
	}
	if new_pos - out.block_start_pos > out.block_max {
		return 0, .Corrupt_Block
	}
	if out.frame_pos < out.base_pos {
		return 0, .Corrupt_Frame
	}
	rel := out.frame_pos - out.base_pos
	if rel > u64(len(out.data)) || n > u64(len(out.data)) - rel {
		if out.mode == .Direct {
			return 0, .Output_Too_Small
		}
		return 0, .Corrupt_Block
	}
	return int(rel), .None
}

@(require_results)
out_write_bytes :: proc(out: ^Output_Target, src: []u8) -> Error {
	n := u64(len(src))
	if n == 0 {
		return .None
	}
	local, err := out_ensure_space(out, n)
	if err != .None {
		return err
	}
	copy(out.data[local:local + len(src)], src)
	out.frame_pos += n
	return .None
}

@(require_results)
out_write_repeated :: proc(out: ^Output_Target, value: u8, count: u64) -> Error {
	if count == 0 {
		return .None
	}
	if count > u64(max(int)) {
		return .Corrupt_Block
	}
	local, err := out_ensure_space(out, count)
	if err != .None {
		return err
	}
	n := int(count)
	for i in 0..<n {
		out.data[local + i] = value
	}
	out.frame_pos += count
	return .None
}

@(require_results)
out_write_literals :: proc(
	out: ^Output_Target,
	literals: []u8,
	lit_pos: ^int,
	lit_len: u64,
) -> Error {
	if lit_pos^ < 0 || lit_pos^ > len(literals) {
		return .Corrupt_Sequences
	}
	avail := u64(len(literals) - lit_pos^)
	if lit_len > avail {
		return .Corrupt_Sequences
	}
	if lit_len > u64(max(int)) {
		return .Corrupt_Block
	}
	n := int(lit_len)
	if n == 0 {
		return .None
	}
	local, err := out_ensure_space(out, lit_len)
	if err != .None {
		return err
	}
	copy(out.data[local:local + n], literals[lit_pos^:lit_pos^ + n])
	lit_pos^ += n
	out.frame_pos += lit_len
	return .None
}

// copy_history_into copies already-written frame bytes into dest.
@(require_results)
copy_history_into :: proc(
	out: ^Output_Target,
	src_logical: u64,
	dest: []u8,
	written_pos: u64,
) -> Error {
	if len(dest) == 0 {
		return .None
	}
	if out.mode == .Direct {
		if src_logical > written_pos || u64(len(dest)) > written_pos - src_logical {
			return .Corrupt_Sequences
		}
		start := int(src_logical)
		if start < 0 || start + len(dest) > len(out.data) {
			return .Corrupt_Sequences
		}
		copy(dest, out.data[start:start + len(dest)])
		return .None
	}

	ring := out.window
	if ring == nil {
		return .Corrupt_Sequences
	}
	dest_pos := 0
	src := src_logical
	for dest_pos < len(dest) {
		remaining := len(dest) - dest_pos
		if src > written_pos {
			return .Corrupt_Sequences
		}
		if src >= out.block_start_pos {
			if src > u64(max(int)) {
				return .Corrupt_Sequences
			}
			local := int(src - out.base_pos)
			if local < 0 || local > len(out.data) {
				return .Corrupt_Sequences
			}
			avail := len(out.data) - local
			if written_pos >= src {
				w := written_pos - src
				if w < u64(avail) {
					avail = int(w)
				}
			} else {
				return .Corrupt_Sequences
			}
			if avail <= 0 {
				return .Corrupt_Sequences
			}
			n := min(remaining, avail)
			copy(dest[dest_pos:dest_pos + n], out.data[local:local + n])
			dest_pos += n
			src += u64(n)
		} else {
			if ring.len <= 0 || ring.len > len(ring.data) {
				return .Corrupt_Sequences
			}
			if ring.end_pos < u64(ring.len) {
				return .Corrupt_Sequences
			}
			win_start := ring.end_pos - u64(ring.len)
			if src < win_start || src >= ring.end_pos {
				return .Corrupt_Sequences
			}
			rel := int(src - win_start)
			if rel < 0 || rel >= ring.len {
				return .Corrupt_Sequences
			}
			phys := ring.start + rel
			if phys >= len(ring.data) {
				phys %= len(ring.data)
			}
			avail := ring.len - rel
			wrap_avail := len(ring.data) - phys
			if avail > wrap_avail {
				avail = wrap_avail
			}
			n := min(remaining, avail)
			if n <= 0 {
				return .Corrupt_Sequences
			}
			copy(dest[dest_pos:dest_pos + n], ring.data[phys:phys + n])
			dest_pos += n
			src += u64(n)
		}
	}
	return .None
}

copy_match_direct :: #force_inline proc(
	out: ^Output_Target,
	local_start, off, total: int,
) -> Error {
	src_local := local_start - off
	if src_local < 0 {
		return .Corrupt_Sequences
	}
	if off >= total {
		copy(out.data[local_start:local_start + total], out.data[src_local:src_local + total])
	} else {
		copy(out.data[local_start:local_start + off], out.data[src_local:src_local + off])
		written := off
		for written < total {
			chunk := min(written, total - written)
			copy(
				out.data[local_start + written:local_start + written + chunk],
				out.data[local_start:local_start + chunk],
			)
			written += chunk
		}
	}
	return .None
}

@(require_results)
out_copy_match :: proc(out: ^Output_Target, offset, match_len: u64) -> Error {
	if offset == 0 {
		return .Corrupt_Sequences
	}
	if offset > out.frame_pos {
		if out.frame_pos > out.window_size {
			return .Corrupt_Sequences
		}
		extra := offset - out.frame_pos
		if extra > u64(len(out.dict_content)) {
			return .Corrupt_Sequences
		}
	} else if out.frame_pos > out.window_size && offset > out.window_size {
		return .Corrupt_Sequences
	}
	if match_len == 0 {
		return .None
	}
	if match_len > u64(max(int)) {
		return .Corrupt_Block
	}
	local_start, err := out_ensure_space(out, match_len)
	if err != .None {
		return err
	}
	if match_len > u64(len(out.data)) - u64(local_start) {
		return .Corrupt_Block
	}

	old_pos := out.frame_pos
	total := int(match_len)
	first_len := match_len
	if offset < match_len {
		first_len = offset
	}

	if out.mode == .Direct && offset <= old_pos {
		// Fast path: Direct mode base_pos is 0, so source and destination
		// indices are plain frame offsets and no ring or dictionary is used.
		if cerr := copy_match_direct(out, local_start, int(offset), total); cerr != .None {
			return cerr
		}
		out.frame_pos = old_pos + match_len
		return .None
	}

	dest := out.data[local_start:local_start + total]
	dest_pos := int(0)
	first_left := int(first_len)

	if offset > old_pos {
		extra := offset - old_pos
		dict_skip := int(extra)
		dict_start := len(out.dict_content) - dict_skip
		if dict_start < 0 || dict_start > len(out.dict_content) {
			return .Corrupt_Sequences
		}
		n_dict := min(first_left, dict_skip)
		if n_dict > 0 {
			copy(dest[:n_dict], out.dict_content[dict_start:dict_start + n_dict])
			dest_pos += n_dict
			first_left -= n_dict
		}
		if first_left > 0 {
			cerr := copy_history_into(out, 0, dest[dest_pos:dest_pos + first_left], old_pos)
			if cerr != .None {
				return cerr
			}
		}
	} else {
		src_start := old_pos - offset
		if first_left > 0 {
			cerr := copy_history_into(out, src_start, dest[:first_left], old_pos)
			if cerr != .None {
				return cerr
			}
		}
	}

	if offset < match_len {
		written := int(offset)
		remaining := total - written
		for remaining > 0 {
			chunk := min(written, remaining)
			if chunk <= 0 {
				return .Corrupt_Sequences
			}
			copy(dest[written:written + chunk], dest[:chunk])
			written += chunk
			remaining -= chunk
		}
	}
	out.frame_pos = old_pos + match_len
	return .None
}

@(require_results)
parse_compressed_literal_header :: proc(
	block: []u8,
	b0: u8,
	size_format: int,
) -> (regen: int, comp: int, hdr: int, four_streams: bool, err: Error) {
	four_streams = true
	switch size_format {
	case 0, 1:
		if len(block) < 3 {
			return 0, 0, 0, false, .Corrupt_Literals
		}
		h := u32(b0) | u32(block[1]) << 8 | u32(block[2]) << 16
		regen = int((h >> 4) & 0x3ff)
		comp = int((h >> 14) & 0x3ff)
		hdr = 3
		four_streams = size_format == 1
	case 2:
		if len(block) < 4 {
			return 0, 0, 0, false, .Corrupt_Literals
		}
		h := u32(b0) | u32(block[1]) << 8 | u32(block[2]) << 16 | u32(block[3]) << 24
		regen = int((h >> 4) & 0x3fff)
		comp = int((h >> 18) & 0x3fff)
		hdr = 4
	case 3:
		if len(block) < 5 {
			return 0, 0, 0, false, .Corrupt_Literals
		}
		h := u64(b0) | u64(block[1]) << 8 | u64(block[2]) << 16 | u64(block[3]) << 24 | u64(block[4]) << 32
		regen = int((h >> 4) & 0x3ffff)
		comp = int((h >> 22) & 0x3ffff)
		hdr = 5
	}
	return regen, comp, hdr, four_streams, .None
}

@(require_results)
decode_literals :: proc(
	d: ^Decoder,
	block: []u8,
	block_max: u64,
) -> (lits: []u8, consumed: int, err: Error) {
	if len(block) < 1 {
		return nil, 0, .Corrupt_Literals
	}
	b0 := block[0]
	lit_type := int(b0 & 3)
	size_format := int((b0 >> 2) & 3)

	if lit_type <= 1 {
		regen := 0
		hdr := 0
		if (size_format & 1) == 0 {
			regen = int(b0 >> 3)
			hdr = 1
		} else if size_format == 1 {
			if len(block) < 2 {
				return nil, 0, .Corrupt_Literals
			}
			regen = int(b0 >> 4) | int(block[1]) << 4
			hdr = 2
		} else {
			if len(block) < 3 {
				return nil, 0, .Corrupt_Literals
			}
			regen = int(b0 >> 4) | int(block[1]) << 4 | int(block[2]) << 12
			hdr = 3
		}
		if regen < 0 || regen > MAX_LITERAL_SIZE || u64(regen) > block_max {
			return nil, 0, .Corrupt_Literals
		}
		if lit_type == 0 {
			if hdr + regen > len(block) {
				return nil, 0, .Corrupt_Literals
			}
			return block[hdr:hdr + regen], hdr + regen, .None
		}
		if hdr + 1 > len(block) {
			return nil, 0, .Corrupt_Literals
		}
		buf, lerr := ensure_literals(d, regen)
		if lerr != .None {
			return nil, 0, lerr
		}
		value := block[hdr]
		for i in 0..<regen {
			buf[i] = value
		}
		return buf[:regen], hdr + 1, .None
	}

	regen, comp, hdr, four_streams, perr := parse_compressed_literal_header(
		block,
		b0,
		size_format,
	)
	if perr != .None {
		return nil, 0, perr
	}
	if regen < 0 || regen > MAX_LITERAL_SIZE || u64(regen) > block_max {
		return nil, 0, .Corrupt_Literals
	}
	if comp < 0 || hdr + comp > len(block) {
		return nil, 0, .Corrupt_Literals
	}

	tree_bytes := 0
	if lit_type == 2 {
		tsize, terr := huf_read_table(&d.huf, block[hdr:hdr + comp])
		if terr != .None {
			return nil, 0, terr
		}
		if tsize < 0 || tsize > comp {
			return nil, 0, .Corrupt_Huffman
		}
		d.huf_valid = true
		tree_bytes = tsize
	} else if !d.huf_valid {
		return nil, 0, .Corrupt_Huffman
	}

	stream_src := block[hdr + tree_bytes:hdr + comp]
	buf, lerr := ensure_literals(d, regen)
	if lerr != .None {
		return nil, 0, lerr
	}
	herr := huf_decode_section(&d.huf, stream_src, buf[:regen], four_streams)
	if herr != .None {
		return nil, 0, herr
	}
	return buf[:regen], hdr + comp, .None
}

@(require_results)
decode_sequence_table :: proc(
	d: ^Decoder,
	kind: FSE_Kind,
	mode: int,
	seq_src: []u8,
	pos: ^int,
	table: ^FSE_Table,
	valid: ^bool,
) -> Error {
	switch mode {
	case 0:
		berr := fse_build_predefined(table, kind)
		if berr != .None {
			return .Corrupt_FSE
		}
		valid^ = true
	case 1:
		if pos^ >= len(seq_src) {
			return .Corrupt_Sequences
		}
		sym := seq_src[pos^]
		pos^ += 1
		if int(sym) > fse_kind_max_symbol(kind) {
			return .Corrupt_Sequences
		}
		fse_build_rle(table, sym)
		valid^ = true
	case 2:
		if pos^ > len(seq_src) {
			return .Corrupt_FSE
		}
		consumed, ferr := fse_read_table_description(
			table,
			seq_src[pos^:],
			fse_kind_max_symbol(kind),
			fse_kind_max_accuracy(kind),
		)
		if ferr != .None {
			return ferr
		}
		if consumed <= 0 || consumed > len(seq_src) - pos^ {
			return .Corrupt_FSE
		}
		pos^ += consumed
		valid^ = true
	case 3:
		if !valid^ {
			return .Corrupt_Sequences
		}
	}
	return .None
}

@(require_results)
execute_sequence :: proc(
	out: ^Output_Target,
	literals: []u8,
	lit_pos: ^int,
	lit_len: u64,
	offset_value: u64,
	match_len: u64,
	rep: ^[3]u64,
) -> Error {
	if lit_len > 0 {
		werr := out_write_literals(out, literals, lit_pos, lit_len)
		if werr != .None {
			return werr
		}
	}
	offset: u64
	if offset_value > 3 {
		offset = offset_value - 3
		rep[2] = rep[1]
		rep[1] = rep[0]
		rep[0] = offset
	} else {
		if offset_value == 0 {
			return .Corrupt_Sequences
		}
		idx := int(offset_value) - 1
		if lit_len == 0 {
			idx += 1
		}
		if idx == 0 {
			offset = rep[0]
		} else {
			if idx < 3 {
				offset = rep[idx]
			} else {
				if rep[0] <= 1 {
					return .Corrupt_Sequences
				}
				offset = rep[0] - 1
			}
			if idx > 1 {
				rep[2] = rep[1]
			}
			rep[1] = rep[0]
			rep[0] = offset
		}
	}
	if offset == 0 {
		return .Corrupt_Sequences
	}
	return out_copy_match(out, offset, match_len)
}

// decode_sequence_header parses the sequence count, modes and FSE tables.
@(require_results)
decode_sequence_header :: proc(
	d: ^Decoder,
	seq_src: []u8,
) -> (num_sequences: int, pos: int, err: Error) {
	if len(seq_src) < 1 {
		return 0, 0, .Corrupt_Sequences
	}
	b0 := seq_src[0]
	if b0 < 128 {
		num_sequences = int(b0)
		pos = 1
	} else if b0 < 255 {
		if len(seq_src) < 2 {
			return 0, 0, .Corrupt_Sequences
		}
		num_sequences = (int(b0) - 128) << 8 | int(seq_src[1])
		pos = 2
	} else {
		if len(seq_src) < 3 {
			return 0, 0, .Corrupt_Sequences
		}
		num_sequences = int(seq_src[1]) + (int(seq_src[2]) << 8) + 0x7f00
		pos = 3
	}
	if num_sequences == 0 {
		if pos != len(seq_src) {
			return 0, 0, .Corrupt_Sequences
		}
		return 0, pos, .None
	}
	if pos >= len(seq_src) {
		return 0, 0, .Corrupt_Sequences
	}
	modes := seq_src[pos]
	pos += 1
	if (modes & 3) != 0 {
		return 0, 0, .Corrupt_Sequences
	}
	ll_mode := int((modes >> 6) & 3)
	of_mode := int((modes >> 4) & 3)
	ml_mode := int((modes >> 2) & 3)
	if terr := decode_sequence_table(d, .Literals_Length, ll_mode, seq_src, &pos, &d.ll, &d.ll_valid); terr != .None {
		return 0, 0, terr
	}
	if terr := decode_sequence_table(d, .Offset, of_mode, seq_src, &pos, &d.of, &d.of_valid); terr != .None {
		return 0, 0, terr
	}
	if terr := decode_sequence_table(d, .Match_Length, ml_mode, seq_src, &pos, &d.ml, &d.ml_valid); terr != .None {
		return 0, 0, terr
	}
	return num_sequences, pos, .None
}

// decode_sequences decodes one block's sequence section.
// #no_bounds_check safety: every seq_src read is preceded by an explicit length
// guard; table states from fse_init_state/fse_build_table stay below each
// table's 512-entry size (accuracy_log <= 9); ll/ml/of codes are checked
// against ll_base/ml_base before indexing the parallel extra/base arrays.
@(require_results)
decode_sequences :: proc(
	d: ^Decoder,
	seq_src: []u8,
	literals: []u8,
	out: ^Output_Target,
	rep: ^[3]u64,
) -> Error #no_bounds_check {
	num_sequences, pos, herr := decode_sequence_header(d, seq_src)
	if herr != .None {
		return herr
	}
	if num_sequences == 0 {
		lit_pos := 0
		return out_write_literals(out, literals, &lit_pos, u64(len(literals)))
	}
	if pos >= len(seq_src) {
		return .Corrupt_Sequences
	}
	bitstream := seq_src[pos:]
	br, ok := bbr_init(bitstream)
	if !ok {
		return .Corrupt_Sequences
	}
	bit_pos := br.bit_pos
	ll_state := u16(bbr_read_fast(bitstream, &bit_pos, int(d.ll.accuracy_log)))
	of_state := u16(bbr_read_fast(bitstream, &bit_pos, int(d.of.accuracy_log)))
	ml_state := u16(bbr_read_fast(bitstream, &bit_pos, int(d.ml.accuracy_log)))

	lit_pos := 0
	for i in 0..<num_sequences {
		ll_entry := d.ll.entries[ll_state]
		of_entry := d.of.entries[of_state]
		ml_entry := d.ml.entries[ml_state]
		ll_code := int(ll_entry.symbol)
		of_code := int(of_entry.symbol)
		ml_code := int(ml_entry.symbol)
		if ll_code >= len(ll_base) || ml_code >= len(ml_base) || of_code > 31 {
			return .Corrupt_Sequences
		}

		offset_value := (u64(1) << uint(of_code)) +
			bbr_read_fast(bitstream, &bit_pos, of_code)
		match_len := u64(ml_base[ml_code]) +
			bbr_read_fast(bitstream, &bit_pos, int(ml_extra[ml_code]))
		lit_len := u64(ll_base[ll_code]) +
			bbr_read_fast(bitstream, &bit_pos, int(ll_extra[ll_code]))

		serr := execute_sequence(out, literals, &lit_pos, lit_len, offset_value, match_len, rep)
		if serr != .None {
			return serr
		}
		if i != num_sequences - 1 {
			ll_state = ll_entry.baseline +
				u16(bbr_read_fast(bitstream, &bit_pos, int(ll_entry.nb_bits)))
			ml_state = ml_entry.baseline +
				u16(bbr_read_fast(bitstream, &bit_pos, int(ml_entry.nb_bits)))
			of_state = of_entry.baseline +
				u16(bbr_read_fast(bitstream, &bit_pos, int(of_entry.nb_bits)))
		}
	}
	if bit_pos != 0 {
		return .Corrupt_Sequences
	}
	if lit_pos > len(literals) {
		return .Corrupt_Sequences
	}
	return out_write_literals(out, literals, &lit_pos, u64(len(literals) - lit_pos))
}

@(require_results)
decode_compressed_block :: proc(
	d: ^Decoder,
	block: []u8,
	out: ^Output_Target,
	rep: ^[3]u64,
) -> Error {
	literals, lit_consumed, lerr := decode_literals(d, block, out.block_max)
	if lerr != .None {
		return lerr
	}
	if lit_consumed < 0 || lit_consumed > len(block) {
		return .Corrupt_Literals
	}
	seq_src := block[lit_consumed:]
	return decode_sequences(d, seq_src, literals, out, rep)
}
