package zstd

Bit_Writer :: struct {
	buf:      []u8,
	acc:      u64,
	acc_bits: int,
	out_len:  int,
	ok:       bool,
}

bw_init :: proc(buf: []u8) -> Bit_Writer {
	return Bit_Writer{buf = buf, ok = true}
}

bw_put :: #force_inline proc(w: ^Bit_Writer, value: u64, nbits: int) {
	if nbits <= 0 || !w.ok {
		return
	}
	if nbits > 32 {
		w.ok = false
		return
	}
	mask := (u64(1) << uint(nbits)) - 1
	w.acc |= (value & mask) << uint(w.acc_bits)
	w.acc_bits += nbits
	for w.acc_bits >= 8 {
		if w.out_len >= len(w.buf) {
			w.ok = false
			return
		}
		// In bounds: out_len starts at 0, only grows, and was checked against len(buf) above.
		#no_bounds_check {
			w.buf[w.out_len] = u8(w.acc)
		}
		w.out_len += 1
		w.acc >>= 8
		w.acc_bits -= 8
	}
}

bw_finish :: proc(w: ^Bit_Writer) -> (int, bool) {
	if !w.ok {
		return 0, false
	}
	w.acc |= u64(1) << uint(w.acc_bits)
	w.acc_bits += 1
	for w.acc_bits >= 8 {
		if w.out_len >= len(w.buf) {
			w.ok = false
			return 0, false
		}
		w.buf[w.out_len] = u8(w.acc)
		w.out_len += 1
		w.acc >>= 8
		w.acc_bits -= 8
	}
	if w.acc_bits > 0 {
		if w.out_len >= len(w.buf) {
			w.ok = false
			return 0, false
		}
		w.buf[w.out_len] = u8(w.acc)
		w.out_len += 1
		w.acc = 0
		w.acc_bits = 0
	}
	if !w.ok || w.out_len <= 0 {
		return 0, false
	}
	return w.out_len, true
}

@(require_results)
fill_fse_encode_table :: proc(table: ^FSE_Table, out: []u16, max_symbols, table_size: int) -> bool {
	for &slot in out {
		slot = 0xffff
	}
	for s in 0..<table_size {
		entry := table.entries[s]
		sym := int(entry.symbol)
		if sym < 0 || sym >= max_symbols {
			return false
		}
		span := 1 << uint(entry.nb_bits)
		base := int(entry.baseline)
		first := sym * table_size + base
		if base < 0 || base + span > table_size || first + span > len(out) {
			return false
		}
		for &slot in out[first:first + span] {
			slot = u16(s)
		}
	}
	return true
}

@(require_results)
build_encoder_tables :: proc(e: ^Encoder) -> bool {
	ll_size := 1 << uint(e.fse_ll.accuracy_log)
	of_size := 1 << uint(e.fse_of.accuracy_log)
	ml_size := 1 << uint(e.fse_ml.accuracy_log)
	if !fill_fse_encode_table(&e.fse_ll, e.enc_ll[:], 36, ll_size) ||
		!fill_fse_encode_table(&e.fse_of, e.enc_of[:], 29, of_size) ||
		!fill_fse_encode_table(&e.fse_ml, e.enc_ml[:], 53, ml_size) {
		return false
	}
	// Each code covers [base, base + 2^extra); lengths below the first base keep code 0.
	e.ll_code_tab = {}
	for c in 0..<36 {
		low := min(int(ll_base[c]), len(e.ll_code_tab))
		high := min(low + 1 << uint(ll_extra[c]), len(e.ll_code_tab))
		for &code in e.ll_code_tab[low:high] {
			code = u8(c)
		}
	}
	e.ml_code_tab = {}
	for c in 0..<53 {
		low := min(int(ml_base[c]), len(e.ml_code_tab))
		high := min(low + 1 << uint(ml_extra[c]), len(e.ml_code_tab))
		for &code in e.ml_code_tab[low:high] {
			code = u8(c)
		}
	}
	return true
}

@(require_results)
ll_code_for :: #force_inline proc(e: ^Encoder, lit_len: u32) -> int {
	if lit_len < 64 {
		return int(e.ll_code_tab[lit_len])
	}
	return high_bit_u32(lit_len) + 19
}

@(require_results)
ml_code_for :: #force_inline proc(e: ^Encoder, match_len: u32) -> int {
	if match_len < 128 {
		return int(e.ml_code_tab[match_len])
	}
	return high_bit_u32(match_len - 3) + 36
}

@(require_results)
encode_sequences :: proc(
	e: ^Encoder,
	seqs: []Sequence,
	dst: []u8,
	limit: int,
) -> (int, bool) {
	max_len := min(len(dst), limit)
	n := len(seqs)
	needed := 1
	if n >= 0x7f00 {
		needed = 3
	} else if n >= 128 {
		needed = 2
	}
	if max_len < needed {
		return 0, false
	}
	pos := 0
	if n < 128 {
		dst[pos] = u8(n)
		pos += 1
	} else if n < 0x7f00 {
		dst[pos] = u8((n >> 8) + 128)
		dst[pos + 1] = u8(n)
		pos += 2
	} else {
		v := n - 0x7f00
		dst[pos] = 255
		dst[pos + 1] = u8(v)
		dst[pos + 2] = u8(v >> 8)
		pos += 3
	}
	if n == 0 {
		return pos, true
	}
	if pos + 1 > max_len {
		return 0, false
	}
	dst[pos] = 0 // predefined FSE tables for LL, OF and ML
	pos += 1
	w := bw_init(dst[pos:max_len])
	next_ll: u16 = 0
	next_ml: u16 = 0
	next_of: u16 = 0
	// No index in this loop can leave its array: 0 <= i < len(seqs), the three codes are range
	// checked before use, each next_* is 0 or a state below its table size (all that
	// fill_fse_encode_table stores, the rest being 0xffff and rejected), and bw_put checks its buffer.
	#no_bounds_check for i := n - 1; i >= 0; i -= 1 {
		seq := seqs[i]
		ll_c := ll_code_for(e, seq.lit_len)
		ml_c := ml_code_for(e, seq.match_len)
		of_c := high_bit_u32(seq.offset_value)
		if ll_c < 0 || ll_c >= 36 || ml_c < 0 || ml_c >= 53 || of_c < 0 || of_c >= 29 {
			return 0, false
		}
		s_ll := e.enc_ll[ll_c * 64 + int(next_ll)]
		s_ml := e.enc_ml[ml_c * 64 + int(next_ml)]
		s_of := e.enc_of[of_c * 32 + int(next_of)]
		if s_ll == 0xffff || s_ml == 0xffff || s_of == 0xffff {
			return 0, false
		}
		if i != n - 1 {
			ent_of := e.fse_of.entries[s_of]
			ent_ml := e.fse_ml.entries[s_ml]
			ent_ll := e.fse_ll.entries[s_ll]
			bw_put(&w, u64(next_of) - u64(ent_of.baseline), int(ent_of.nb_bits))
			bw_put(&w, u64(next_ml) - u64(ent_ml.baseline), int(ent_ml.nb_bits))
			bw_put(&w, u64(next_ll) - u64(ent_ll.baseline), int(ent_ll.nb_bits))
		}
		ll_ex := int(ll_extra[ll_c])
		if ll_ex > 0 {
			bw_put(&w, u64(seq.lit_len) - u64(ll_base[ll_c]), ll_ex)
		}
		ml_ex := int(ml_extra[ml_c])
		if ml_ex > 0 {
			bw_put(&w, u64(seq.match_len) - u64(ml_base[ml_c]), ml_ex)
		}
		if of_c > 0 {
			bw_put(&w, u64(seq.offset_value) - (u64(1) << uint(of_c)), of_c)
		}
		if !w.ok {
			return 0, false
		}
		next_ll = s_ll
		next_ml = s_ml
		next_of = s_of
	}
	bw_put(&w, u64(next_ml), int(e.fse_ml.accuracy_log))
	bw_put(&w, u64(next_of), int(e.fse_of.accuracy_log))
	bw_put(&w, u64(next_ll), int(e.fse_ll.accuracy_log))
	stream_len, ok := bw_finish(&w)
	if !ok {
		return 0, false
	}
	return pos + stream_len, true
}

@(require_results)
raw_literal_header_len :: proc(regen: int) -> int {
	if regen < 32 {
		return 1
	}
	if regen < 4096 {
		return 2
	}
	return 3
}

write_raw_literal_header :: proc(dst: []u8, regen: int, lit_type: u8) -> int {
	if regen < 32 {
		dst[0] = u8(regen << 3) | lit_type
		return 1
	}
	if regen < 4096 {
		dst[0] = u8((regen & 0xf) << 4) | u8(1 << 2) | lit_type
		dst[1] = u8(regen >> 4)
		return 2
	}
	dst[0] = u8((regen & 0xf) << 4) | u8(3 << 2) | lit_type
	dst[1] = u8(regen >> 4)
	dst[2] = u8(regen >> 12)
	return 3
}


FSE_Chunk :: struct {
	value: u32,
	nbits: u8,
}

WEIGHT_SYMBOLS :: HUF_MAX_BITS + 1
WEIGHT_ACCURACY_LOG :: 6
WEIGHT_TABLE_SIZE :: 1 << uint(WEIGHT_ACCURACY_LOG)

Weight_Bit_Writer :: struct {
	buf:     []u8,
	bit_pos: int,
	ok:      bool,
}

wbits_init :: proc(buf: []u8) -> Weight_Bit_Writer {
	for i in 0..<len(buf) {
		buf[i] = 0
	}
	return Weight_Bit_Writer{buf = buf, ok = true}
}

wbits_put :: proc(w: ^Weight_Bit_Writer, value: u32, nbits: int) {
	if nbits <= 0 || !w.ok {
		return
	}
	if nbits > 32 {
		w.ok = false
		return
	}
	for i in 0..<nbits {
		if w.bit_pos >= len(w.buf) * 8 {
			w.ok = false
			return
		}
		if ((value >> uint(i)) & 1) != 0 {
			w.buf[w.bit_pos >> 3] |= u8(1) << uint(w.bit_pos & 7)
		}
		w.bit_pos += 1
	}
}

wbits_finish :: proc(w: ^Weight_Bit_Writer) -> (int, bool) {
	if !w.ok {
		return 0, false
	}
	return (w.bit_pos + 7) >> 3, true
}

@(require_results)
fse_write_ncount :: proc(
	out: []u8,
	norm: []i16,
	max_symbol: int,
	accuracy_log: int,
) -> (int, bool) {
	if accuracy_log < 5 || accuracy_log > 6 || max_symbol < 0 || max_symbol >= FSE_MAX_SYMBOLS {
		return 0, false
	}
	w := wbits_init(out)
	wbits_put(&w, u32(accuracy_log - 5), 4)
	remaining := 1 << uint(accuracy_log)
	s := 0
	for remaining > 0 {
		if s > max_symbol || s >= len(norm) {
			return 0, false
		}
		p := int(norm[s])
		if p < -1 {
			return 0, false
		}
		v := p + 1
		bits := high_bit_u32(u32(remaining + 1)) + 1
		threshold := (1 << uint(bits)) - 1 - (remaining + 1)
		lower_mask := (1 << uint(bits - 1)) - 1
		if v < threshold {
			wbits_put(&w, u32(v), bits - 1)
		} else if v <= lower_mask {
			wbits_put(&w, u32(v), bits)
		} else {
			wbits_put(&w, u32(v + threshold), bits)
		}
		if p < 0 {
			remaining -= 1
		} else {
			remaining -= p
		}
		if remaining < 0 || !w.ok {
			return 0, false
		}
		if p == 0 {
			z := 0
			if remaining > 0 {
				idx := s + 1
				for idx <= max_symbol && norm[idx] == 0 {
					z += 1
					idx += 1
				}
			}
			rem := z
			for rem >= 3 {
				wbits_put(&w, 3, 2)
				rem -= 3
			}
			wbits_put(&w, u32(rem), 2)
			s += 1 + z
		} else {
			s += 1
		}
		if !w.ok {
			return 0, false
		}
	}
	return wbits_finish(&w)
}

@(require_results)
build_weight_distribution :: proc(
	weights: []u8,
) -> (norm: [WEIGHT_SYMBOLS]i16, max_symbol: int, ok: bool) {
	if len(weights) == 0 {
		return norm, 0, false
	}
	freq: [WEIGHT_SYMBOLS]int
	for w in weights {
		if int(w) >= WEIGHT_SYMBOLS {
			return norm, 0, false
		}
		freq[w] += 1
	}
	used := 0
	first_used := -1
	max_w := 0
	for s in 0..<WEIGHT_SYMBOLS {
		if freq[s] > 0 {
			used += 1
			max_w = s
			if first_used < 0 {
				first_used = s
			}
		}
	}
	if used == 0 {
		return norm, 0, false
	}
	if used == 1 {
		if first_used <= 0 {
			return norm, 0, false
		}
		norm[first_used] = WEIGHT_TABLE_SIZE - 1
		norm[0] = 1
		return norm, first_used, true
	}
	table_size := int(WEIGHT_TABLE_SIZE)
	rem := table_size - used
	total := len(weights)
	allocated := 0
	best_s := first_used
	best_freq := freq[first_used]
	for s in 0..<WEIGHT_SYMBOLS {
		if freq[s] <= 0 {
			continue
		}
		add := (freq[s] * rem) / total
		norm[s] = i16(1 + add)
		allocated += add
		if freq[s] > best_freq {
			best_freq = freq[s]
			best_s = s
		}
	}
	norm[best_s] += i16(rem - allocated)
	return norm, max_w, true
}

@(require_results)
fse_build_weight_encode_table :: proc(table: ^FSE_Table, enc: []u16) -> bool {
	size := 1 << uint(table.accuracy_log)
	if size <= 0 || size > WEIGHT_TABLE_SIZE || len(enc) < WEIGHT_SYMBOLS * int(WEIGHT_TABLE_SIZE) {
		return false
	}
	for i in 0..<len(enc) {
		enc[i] = 0xffff
	}
	for i in 0..<size {
		ent := table.entries[i]
		sym := int(ent.symbol)
		if sym < 0 || sym >= WEIGHT_SYMBOLS {
			return false
		}
		span := 1 << uint(ent.nb_bits)
		base := int(ent.baseline)
		for k in 0..<span {
			target := base + k
			if target < 0 || target >= size {
				return false
			}
			idx := sym * int(WEIGHT_TABLE_SIZE) + target
			if enc[idx] != 0xffff {
				return false
			}
			enc[idx] = u16(i)
		}
	}
	return true
}

@(require_results)
find_weight_state :: proc(table: ^FSE_Table, symbol: u8, need_nb: bool) -> (u16, bool) {
	size := 1 << uint(table.accuracy_log)
	for i in 0..<size {
		ent := table.entries[i]
		if ent.symbol == symbol && (!need_nb || ent.nb_bits > 0) {
			return u16(i), true
		}
	}
	return 0, false
}

@(require_results)
build_weight_chain :: proc(
	weights: []u8,
	start, count: int,
	dummy: bool,
	table: ^FSE_Table,
	enc: []u16,
	states: []u16,
) -> bool {
	if count <= 0 {
		return false
	}
	size := int(WEIGHT_TABLE_SIZE)
	last := count - 1
	sym := weights[start + 2 * last]
	if int(sym) >= WEIGHT_SYMBOLS {
		return false
	}
	st, ok := find_weight_state(table, sym, dummy)
	if !ok {
		return false
	}
	states[last] = st
	for idx := last - 1; idx >= 0; idx -= 1 {
		s := int(weights[start + 2 * idx])
		if s < 0 || s >= WEIGHT_SYMBOLS {
			return false
		}
		target := int(states[idx + 1])
		prev := enc[s * size + target]
		if prev == 0xffff {
			return false
		}
		states[idx] = prev
	}
	return true
}

@(require_results)
encode_weight_stream :: proc(
	dst: []u8,
	weights: []u8,
	table: ^FSE_Table,
	enc: []u16,
) -> (int, bool) {
	n := len(weights)
	if n < 2 {
		return 0, false
	}
	acc_log := int(table.accuracy_log)
	ma := (n + 1) / 2
	mb := n / 2
	a_states: [130]u16
	b_states: [130]u16
	dummy_a := (n & 1) == 0
	if !build_weight_chain(weights, 0, ma, dummy_a, table, enc, a_states[:ma]) ||
		!build_weight_chain(weights, 1, mb, !dummy_a, table, enc, b_states[:mb]) {
		return 0, false
	}
	chunks: [520]FSE_Chunk
	chunk_n := 0
	chunks[chunk_n] = FSE_Chunk{value = u32(a_states[0]), nbits = u8(acc_log)}
	chunk_n += 1
	chunks[chunk_n] = FSE_Chunk{value = u32(b_states[0]), nbits = u8(acc_log)}
	chunk_n += 1
	for k in 0..<ma {
		if k + 1 < ma {
			st := a_states[k]
			ent := table.entries[st]
			val := int(a_states[k + 1]) - int(ent.baseline)
			if val < 0 || ent.nb_bits >= 32 {
				return 0, false
			}
			chunks[chunk_n] = FSE_Chunk{value = u32(val), nbits = ent.nb_bits}
			chunk_n += 1
		}
		if k + 1 < mb {
			st := b_states[k]
			ent := table.entries[st]
			val := int(b_states[k + 1]) - int(ent.baseline)
			if val < 0 || ent.nb_bits >= 32 {
				return 0, false
			}
			chunks[chunk_n] = FSE_Chunk{value = u32(val), nbits = ent.nb_bits}
			chunk_n += 1
		}
	}
	w := bw_init(dst)
	for i := chunk_n - 1; i >= 0; i -= 1 {
		bw_put(&w, u64(chunks[i].value), int(chunks[i].nbits))
		if !w.ok {
			return 0, false
		}
	}
	return bw_finish(&w)
}

@(require_results)
write_weight_fse_section :: proc(
	subset: []u8,
	weights: []u8,
) -> (int, bool) {
	if len(weights) < 2 || len(subset) < 2 {
		return 0, false
	}
	norm, max_symbol, nok := build_weight_distribution(weights)
	if !nok {
		return 0, false
	}
	table: FSE_Table
	if fse_build_table(&table, norm[:max_symbol + 1], WEIGHT_ACCURACY_LOG) != .None {
		return 0, false
	}
	enc: [WEIGHT_SYMBOLS * WEIGHT_TABLE_SIZE]u16
	if !fse_build_weight_encode_table(&table, enc[:]) {
		return 0, false
	}
	desc: [32]u8
	desc_len, dok := fse_write_ncount(desc[:], norm[:max_symbol + 1], max_symbol, WEIGHT_ACCURACY_LOG)
	if !dok || desc_len <= 0 || 1 + desc_len >= len(subset) {
		return 0, false
	}
	copy(subset[1:1 + desc_len], desc[:desc_len])
	stream_len, sok := encode_weight_stream(
		subset[1 + desc_len:],
		weights,
		&table,
		enc[:],
	)
	if !sok {
		return 0, false
	}
	section_len := desc_len + stream_len
	if section_len >= 128 || 1 + section_len > len(subset) {
		return 0, false
	}
	subset[0] = u8(section_len)
	return 1 + section_len, true
}
