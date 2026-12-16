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

bw_put :: proc(w: ^Bit_Writer, value: u64, nbits: int) {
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
		w.buf[w.out_len] = u8(w.acc)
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
	for i in 0..<len(out) {
		out[i] = 0xffff
	}
	for s in 0..<table_size {
		entry := table.entries[s]
		sym := int(entry.symbol)
		if sym < 0 || sym >= max_symbols {
			return false
		}
		span := 1 << uint(entry.nb_bits)
		base := int(entry.baseline)
		for k in 0..<span {
			next := base + k
			if next < 0 || next >= table_size {
				return false
			}
			idx := sym * table_size + next
			if idx < 0 || idx >= len(out) {
				return false
			}
			out[idx] = u16(s)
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
	for l in 0..<64 {
		code := 0
		for c in 0..<36 {
			base := ll_base[c]
			span := u32(1) << uint(ll_extra[c])
			if u32(l) >= base && u32(l) < base + span {
				code = c
				break
			}
		}
		e.ll_code_tab[l] = u8(code)
	}
	for l in 0..<128 {
		code := 0
		if l >= 3 {
			for c in 0..<53 {
				base := ml_base[c]
				span := u32(1) << uint(ml_extra[c])
				if u32(l) >= base && u32(l) < base + span {
					code = c
					break
				}
			}
		}
		e.ml_code_tab[l] = u8(code)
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
	for i := n - 1; i >= 0; i -= 1 {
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

Huf_Node :: struct {
	weight: u64,
	left:   int,
	right:  int,
	sym:    int,
}

huf_heap_push :: proc(heap: []int, heap_len: ^int, nodes: []Huf_Node, idx: int) {
	pos := heap_len^
	heap_len^ += 1
	for pos > 0 {
		parent := (pos - 1) >> 1
		if nodes[heap[parent]].weight <= nodes[idx].weight {
			break
		}
		heap[pos] = heap[parent]
		pos = parent
	}
	heap[pos] = idx
}

@(require_results)
huf_heap_pop :: proc(heap: []int, heap_len: ^int, nodes: []Huf_Node) -> int {
	top := heap[0]
	new_len := heap_len^ - 1
	heap_len^ = new_len
	if new_len > 0 {
		moved := heap[new_len]
		pos := 0
		for {
			child := pos * 2 + 1
			if child >= new_len {
				break
			}
			if child + 1 < new_len &&
				nodes[heap[child + 1]].weight < nodes[heap[child]].weight {
				child += 1
			}
			if nodes[moved].weight <= nodes[heap[child]].weight {
				break
			}
			heap[pos] = heap[child]
			pos = child
		}
		heap[pos] = moved
	}
	return top
}

@(require_results)
huf_assign_lengths :: proc(
	nodes: []Huf_Node,
	root: int,
	max_symbol: int,
	lengths: []u8,
) -> (int, bool) {
	for sym in 0..=max_symbol {
		lengths[sym] = 0
	}
	stack_node: [260]int
	stack_depth: [260]int
	sp := 1
	stack_node[0] = root
	stack_depth[0] = 0
	max_depth := 0
	for sp > 0 {
		sp -= 1
		node := stack_node[sp]
		depth := stack_depth[sp]
		if nodes[node].sym >= 0 {
			if depth < 1 {
				return 0, false
			}
			lengths[nodes[node].sym] = u8(depth)
			if depth > max_depth {
				max_depth = depth
			}
		} else {
			if sp + 2 > len(stack_node) {
				return 0, false
			}
			stack_node[sp] = nodes[node].left
			stack_depth[sp] = depth + 1
			sp += 1
			stack_node[sp] = nodes[node].right
			stack_depth[sp] = depth + 1
			sp += 1
		}
	}
	return max_depth, true
}

@(require_results)
huf_build_lengths :: proc(
	freq: []u32,
	max_symbol: int,
	max_bits: int,
	lengths: []u8,
) -> (int, bool) {
	weights: [129]u64
	for sym in 0..=max_symbol {
		weights[sym] = u64(freq[sym])
	}
	nodes: [260]Huf_Node
	heap: [260]int
	for _ in 0..<64 {
		node_count := 0
		heap_len := 0
		for sym in 0..=max_symbol {
			w := weights[sym]
			if w == 0 {
				continue
			}
			nodes[node_count] = Huf_Node{weight = w, left = -1, right = -1, sym = sym}
			huf_heap_push(heap[:], &heap_len, nodes[:], node_count)
			node_count += 1
		}
		if node_count < 2 {
			return 0, false
		}
		for heap_len > 1 {
			a := huf_heap_pop(heap[:], &heap_len, nodes[:])
			b := huf_heap_pop(heap[:], &heap_len, nodes[:])
			nodes[node_count] = Huf_Node{
				weight = nodes[a].weight + nodes[b].weight,
				left   = a,
				right  = b,
				sym    = -1,
			}
			huf_heap_push(heap[:], &heap_len, nodes[:], node_count)
			node_count += 1
		}
		max_depth, ok := huf_assign_lengths(nodes[:], heap[0], max_symbol, lengths)
		if !ok {
			return 0, false
		}
		if max_depth <= max_bits {
			return max_depth, true
		}
		changed := false
		for sym in 0..=max_symbol {
			w := weights[sym]
			if w > 1 {
				nw := w >> 1
				if nw < 1 {
					nw = 1
				}
				if nw != w {
					changed = true
				}
				weights[sym] = nw
			}
		}
		if !changed {
			return 0, false
		}
	}
	return 0, false
}

@(require_results)
huf_build_codes :: proc(lengths: []u8, max_bits: int, codes: []u32) -> bool {
	if max_bits < 1 || max_bits > HUF_MAX_BITS {
		return false
	}
	rank_count: [HUF_MAX_BITS + 1]int
	for sym in 0..<256 {
		b := int(lengths[sym])
		if b > 0 {
			rank_count[b] += 1
		}
	}
	if rank_count[max_bits] < 2 || (rank_count[max_bits] & 1) != 0 {
		return false
	}
	rank_idx: [HUF_MAX_BITS + 1]int
	rank_idx[max_bits] = 0
	for b := max_bits; b >= 1; b -= 1 {
		rank_idx[b - 1] = rank_idx[b] + rank_count[b] * (1 << uint(max_bits - b))
	}
	if rank_idx[0] != 1 << uint(max_bits) {
		return false
	}
	for sym in 0..<256 {
		b := int(lengths[sym])
		if b == 0 {
			continue
		}
		codes[sym] = u32(rank_idx[b] >> uint(max_bits - b))
		rank_idx[b] += 1 << uint(max_bits - b)
	}
	return true
}

@(require_results)
huf_write_tree :: proc(
	subset: []u8,
	lengths: []u8,
	max_symbol: int,
	max_bits: int,
) -> (int, bool) {
	num_weights := max_symbol
	tree_bytes := 1 + (num_weights + 1) / 2
	if tree_bytes > len(subset) {
		return 0, false
	}
	subset[0] = u8(127 + num_weights)
	for i in 1..<tree_bytes {
		subset[i] = 0
	}
	for i in 0..<num_weights {
		w: u8 = 0
		b := int(lengths[i])
		if b > 0 {
			w = u8(max_bits + 1 - b)
		}
		if (i & 1) == 0 {
			subset[1 + i / 2] |= w << 4
		} else {
			subset[1 + i / 2] |= w
		}
	}
	return tree_bytes, true
}

@(require_results)
huf_encode_stream :: proc(
	lits: []u8,
	codes: []u32,
	lengths: []u8,
	dst: []u8,
) -> (int, bool) {
	if len(lits) == 0 || len(dst) == 0 {
		return 0, false
	}
	w := bw_init(dst)
	i := len(lits)
	for i > 0 {
		i -= 1
		sym := lits[i]
		nb := int(lengths[sym])
		if nb <= 0 {
			return 0, false
		}
		bw_put(&w, u64(codes[sym]), nb)
		if !w.ok {
			return 0, false
		}
	}
	return bw_finish(&w)
}

@(require_results)
huf_emit_single :: proc(
	dst: []u8,
	subset: []u8,
	tree_bytes: int,
	lits: []u8,
	codes: []u32,
	lengths: []u8,
	raw_size: int,
) -> (int, bool) {
	stream_len, sok := huf_encode_stream(lits, codes, lengths, subset[tree_bytes:])
	if !sok {
		return 0, false
	}
	comp := tree_bytes + stream_len
	if comp > 1023 {
		return 0, false
	}
	total := 3 + comp
	if total >= raw_size {
		return 0, false
	}
	for i in 0..<comp {
		dst[3 + i] = dst[5 + i]
	}
	hval := u64(comp) << 14 | u64(len(lits)) << 4 | u64(2)
	dst[0] = u8(hval)
	dst[1] = u8(hval >> 8)
	dst[2] = u8(hval >> 16)
	return total, true
}

@(require_results)
huf_emit_four :: proc(
	dst: []u8,
	subset: []u8,
	tree_bytes: int,
	lits: []u8,
	codes: []u32,
	lengths: []u8,
	raw_size: int,
) -> (int, bool) {
	n := len(lits)
	seg := (n + 3) / 4
	if seg * 3 >= n || tree_bytes + 6 >= len(subset) {
		return 0, false
	}
	sizes: [4]int
	pos := tree_bytes + 6
	for s in 0..<4 {
		start := s * seg
		length := seg
		if s == 3 {
			length = n - seg * 3
		}
		if start + length > n || pos >= len(subset) {
			return 0, false
		}
		stream_len, sok := huf_encode_stream(
			lits[start:start + length],
			codes,
			lengths,
			subset[pos:],
		)
		if !sok || stream_len > 0xffff {
			return 0, false
		}
		sizes[s] = stream_len
		pos += stream_len
	}
	comp := pos
	if comp > 0x3ffff {
		return 0, false
	}
	for s in 0..<3 {
		subset[tree_bytes + s * 2] = u8(sizes[s])
		subset[tree_bytes + s * 2 + 1] = u8(sizes[s] >> 8)
	}
	sf: u8 = 2
	hdr_len := 4
	if n > 0x3fff || comp > 0x3fff {
		sf = 3
		hdr_len = 5
	}
	total := hdr_len + comp
	if total >= raw_size {
		return 0, false
	}
	for i in 0..<comp {
		dst[hdr_len + i] = dst[5 + i]
	}
	hval: u64
	if sf == 2 {
		hval = u64(comp) << 18 | u64(n) << 4 | u64(sf) << 2 | u64(2)
	} else {
		hval = u64(comp) << 22 | u64(n) << 4 | u64(sf) << 2 | u64(2)
	}
	for i in 0..<hdr_len {
		dst[i] = u8(hval >> uint(i * 8))
	}
	return total, true
}

@(require_results)
encode_huffman_section :: proc(
	lits: []u8,
	freq: []u32,
	max_symbol: int,
	dst: []u8,
	raw_size: int,
) -> (int, bool) {
	n := len(lits)
	if n < 8 || max_symbol < 1 || max_symbol > 128 || raw_size <= 5 {
		return 0, false
	}
	lengths: [256]u8
	max_bits, ok := huf_build_lengths(freq, max_symbol, HUF_MAX_BITS, lengths[:])
	if !ok || max_bits < 1 || max_bits > HUF_MAX_BITS {
		return 0, false
	}
	codes: [256]u32
	if !huf_build_codes(lengths[:], max_bits, codes[:]) {
		return 0, false
	}
	subset := dst[5:raw_size]
	tree_bytes, tok := huf_write_tree(subset, lengths[:], max_symbol, max_bits)
	if !tok {
		return 0, false
	}
	if n <= 1023 {
		return huf_emit_single(dst, subset, tree_bytes, lits, codes[:], lengths[:], raw_size)
	}
	return huf_emit_four(dst, subset, tree_bytes, lits, codes[:], lengths[:], raw_size)
}

@(require_results)
encode_literals :: proc(e: ^Encoder, dst: []u8) -> (int, bool) {
	lits := e.literals[:e.literals_len]
	n := len(lits)
	if n == 0 {
		dst[0] = 0
		return 1, true
	}
	same := true
	first := lits[0]
	for i in 1..<n {
		if lits[i] != first {
			same = false
			break
		}
	}
	if same && n >= 2 {
		hdr_len := write_raw_literal_header(dst, n, 1)
		dst[hdr_len] = first
		return hdr_len + 1, true
	}
	raw_size := raw_literal_header_len(n) + n
	freq: [256]u32
	max_sym := 0
	for b in lits {
		freq[b] += 1
		if int(b) > max_sym {
			max_sym = int(b)
		}
	}
	if max_sym <= 128 {
		huf_size, hok := encode_huffman_section(lits, freq[:], max_sym, dst, raw_size)
		if hok {
			return huf_size, true
		}
	}
	hdr_len := write_raw_literal_header(dst, n, 0)
	copy(dst[hdr_len:hdr_len + n], lits)
	return hdr_len + n, true
}
