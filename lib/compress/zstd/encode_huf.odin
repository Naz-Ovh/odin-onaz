package zstd

Huf_Node :: struct {
	weight: u64,
	left:   int,
	right:  int,
	sym:    int,
}

Huf_Tree_State :: struct {
	valid:    bool,
	max_bits: u8,
	lengths:  [HUF_MAX_SYMBOLS]u8,
	codes:    [HUF_MAX_SYMBOLS]u32,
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
	stack_node: [520]int
	stack_depth: [520]int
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
	if max_symbol < 1 || max_symbol >= HUF_MAX_SYMBOLS {
		return 0, false
	}
	weights: [HUF_MAX_SYMBOLS]u64
	for sym in 0..=max_symbol {
		weights[sym] = u64(freq[sym])
	}
	nodes: [520]Huf_Node
	heap: [520]int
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
	for sym in 0..<HUF_MAX_SYMBOLS {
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
	for sym in 0..<HUF_MAX_SYMBOLS {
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
huf_write_tree_direct :: proc(
	subset: []u8,
	lengths: []u8,
	max_symbol: int,
	max_bits: int,
) -> (int, bool) {
	num_weights := max_symbol
	if num_weights < 1 || num_weights > 128 {
		return 0, false
	}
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
huf_write_tree_fse :: proc(
	subset: []u8,
	lengths: []u8,
	max_symbol: int,
	max_bits: int,
) -> (int, bool) {
	if max_symbol < 2 || max_symbol > HUF_MAX_SYMBOLS - 1 || max_bits < 1 || max_bits > HUF_MAX_BITS {
		return 0, false
	}
	weights: [HUF_MAX_SYMBOLS - 1]u8
	for i in 0..<max_symbol {
		b := int(lengths[i])
		if b < 0 || b > max_bits {
			return 0, false
		}
		if b > 0 {
			weights[i] = u8(max_bits + 1 - b)
		}
	}
	return write_weight_fse_section(subset, weights[:max_symbol])
}

@(require_results)
huf_write_tree :: proc(
	subset: []u8,
	lengths: []u8,
	max_symbol: int,
	max_bits: int,
) -> (int, bool) {
	if max_symbol <= 128 {
		return huf_write_tree_direct(subset, lengths, max_symbol, max_bits)
	}
	return huf_write_tree_fse(subset, lengths, max_symbol, max_bits)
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
	acc: u64
	bits := 0
	pos := 0
	i := len(lits)
	for i > 0 {
		i -= 1
		sym := lits[i]
		nb := int(lengths[sym])
		if nb <= 0 || nb > 32 {
			return 0, false
		}
		acc |= u64(codes[sym]) << uint(bits)
		bits += nb
		if bits >= 32 {
			if pos + 4 > len(dst) {
				return 0, false
			}
			store_u32le(dst, pos, u32(acc))
			pos += 4
			acc >>= 32
			bits -= 32
		}
	}
	acc |= u64(1) << uint(bits)
	bits += 1
	for bits >= 8 {
		if pos >= len(dst) {
			return 0, false
		}
		dst[pos] = u8(acc)
		pos += 1
		acc >>= 8
		bits -= 8
	}
	if bits > 0 {
		if pos >= len(dst) {
			return 0, false
		}
		dst[pos] = u8(acc)
		pos += 1
	}
	if pos == 0 {
		return 0, false
	}
	return pos, true
}

@(require_results)
huf_stream_bytes :: proc(lits: []u8, lengths: []u8) -> (int, bool) {
	bits := 0
	for b in lits {
		nb := int(lengths[b])
		if nb <= 0 || nb > HUF_MAX_BITS {
			return 0, false
		}
		bits += nb
	}
	return (bits + 8) / 8, true
}

@(require_results)
huf_literal_layout :: proc(
	lits: []u8,
	lengths: []u8,
	tree_bytes: int,
	raw_size: int,
) -> (comp: int, hdr_len: int, four: bool, ok: bool) {
	n := len(lits)
	if n == 0 || tree_bytes < 0 {
		return 0, 0, false, false
	}
	if n <= 1023 {
		sb, bok := huf_stream_bytes(lits, lengths)
		if !bok {
			return 0, 0, false, false
		}
		comp = tree_bytes + sb
		if comp > 1023 {
			return 0, 0, false, false
		}
		if 3 + comp >= raw_size {
			return 0, 0, false, false
		}
		return comp, 3, false, true
	}
	seg := (n + 3) / 4
	if seg * 3 >= n {
		return 0, 0, false, false
	}
	total_streams := 0
	for s in 0..<4 {
		start := s * seg
		length := seg
		if s == 3 {
			length = n - seg * 3
		}
		if length <= 0 || start + length > n {
			return 0, 0, false, false
		}
		sb, bok := huf_stream_bytes(lits[start:start + length], lengths)
		if !bok || sb > 0xffff {
			return 0, 0, false, false
		}
		total_streams += sb
	}
	comp = tree_bytes + 6 + total_streams
	if comp > 0x3ffff {
		return 0, 0, false, false
	}
	hdr_len = 4
	if n > 0x3fff || comp > 0x3fff {
		hdr_len = 5
	}
	if hdr_len + comp >= raw_size {
		return 0, 0, false, false
	}
	return comp, hdr_len, true, true
}

huf_store_header :: proc(dst: []u8, hval: u64, nbytes: int) {
	for i in 0..<nbytes {
		dst[i] = u8(hval >> uint(i * 8))
	}
}

@(require_results)
huf_emit_compressed :: proc(
	dst: []u8,
	tree_bytes: int,
	lit_type: u8,
	lits: []u8,
	codes: []u32,
	lengths: []u8,
	raw_size: int,
) -> (int, bool) {
	comp, hdr_len, four, ok := huf_literal_layout(lits, lengths, tree_bytes, raw_size)
	if !ok || 5 + comp > len(dst) {
		return 0, false
	}
	subset := dst[5:]
	n := len(lits)
	hval: u64
	if !four {
		stream_len, sok := huf_encode_stream(lits, codes, lengths, subset[tree_bytes:])
		if !sok || tree_bytes + stream_len != comp {
			return 0, false
		}
		hval = u64(comp) << 14 | u64(n) << 4 | u64(lit_type)
	} else {
		seg := (n + 3) / 4
		sizes: [4]int
		pos := tree_bytes + 6
		for s in 0..<4 {
			start := s * seg
			length := seg
			if s == 3 {
				length = n - seg * 3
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
		if pos != comp {
			return 0, false
		}
		for s in 0..<3 {
			subset[tree_bytes + s * 2] = u8(sizes[s])
			subset[tree_bytes + s * 2 + 1] = u8(sizes[s] >> 8)
		}
		sf: u8 = 2
		if hdr_len == 5 {
			sf = 3
			hval = u64(comp) << 22 | u64(n) << 4 | u64(sf) << 2 | u64(lit_type)
		} else {
			hval = u64(comp) << 18 | u64(n) << 4 | u64(sf) << 2 | u64(lit_type)
		}
	}
	for i in 0..<comp {
		dst[hdr_len + i] = dst[5 + i]
	}
	huf_store_header(dst, hval, hdr_len)
	return hdr_len + comp, true
}

@(require_results)
huf_tree_covered :: proc(state: ^Huf_Tree_State, freq: []u32, max_symbol: int) -> bool {
	if !state.valid {
		return false
	}
	for s in 0..=max_symbol {
		if freq[s] > 0 && state.lengths[s] == 0 {
			return false
		}
	}
	return true
}

@(require_results)
huf_build_new_candidate :: proc(
	lits: []u8,
	freq: []u32,
	max_symbol: int,
	dst: []u8,
	raw_size: int,
	lengths: []u8,
	codes: []u32,
) -> (tree_bytes: int, total: int, max_bits: int, ok: bool) {
	if len(lits) < 8 || max_symbol < 1 || raw_size <= 5 {
		return 0, 0, 0, false
	}
	mb, bok := huf_build_lengths(freq, max_symbol, HUF_MAX_BITS, lengths)
	if !bok || mb < 1 || mb > HUF_MAX_BITS {
		return 0, 0, 0, false
	}
	_, _, _, bare_ok := huf_literal_layout(lits, lengths, 0, raw_size)
	if !bare_ok {
		return 0, 0, 0, false
	}
	if !huf_build_codes(lengths, mb, codes) {
		return 0, 0, 0, false
	}
	tb, tok := huf_write_tree(dst[5:], lengths, max_symbol, mb)
	if !tok {
		return 0, 0, 0, false
	}
	max_bits = mb
	tree_bytes = tb
	comp, hdr_len, _, lok := huf_literal_layout(lits, lengths, tree_bytes, raw_size)
	if !lok {
		return 0, 0, 0, false
	}
	total = hdr_len + comp
	return tree_bytes, total, max_bits, true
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
	freq: [HUF_MAX_SYMBOLS]u32
	max_sym := 0
	for b in lits {
		freq[b] += 1
		if int(b) > max_sym {
			max_sym = int(b)
		}
	}
	lengths: [HUF_MAX_SYMBOLS]u8
	codes: [HUF_MAX_SYMBOLS]u32
	new_tree_bytes, new_total, new_max_bits, has_new := huf_build_new_candidate(
		lits,
		freq[:],
		max_sym,
		dst,
		raw_size,
		lengths[:],
		codes[:],
	)
	prev_ok := huf_tree_covered(&e.huf_prev, freq[:], max_sym)
	prev_total := 0
	if prev_ok {
		comp, hdr_len, _, lok := huf_literal_layout(
			lits,
			e.huf_prev.lengths[:],
			0,
			raw_size,
		)
		if lok {
			prev_total = hdr_len + comp
		} else {
			prev_ok = false
		}
	}
	if prev_ok && (!has_new || prev_total <= new_total) {
		written, wok := huf_emit_compressed(
			dst,
			0,
			3,
			lits,
			e.huf_prev.codes[:],
			e.huf_prev.lengths[:],
			raw_size,
		)
		if wok {
			return written, true
		}
	}
	if has_new {
		written, wok := huf_emit_compressed(
			dst,
			new_tree_bytes,
			2,
			lits,
			codes[:],
			lengths[:],
			raw_size,
		)
		if wok {
			e.huf_prev.valid = true
			e.huf_prev.max_bits = u8(new_max_bits)
			e.huf_prev.lengths = lengths
			e.huf_prev.codes = codes
			return written, true
		}
	}
	hdr_len := write_raw_literal_header(dst, n, 0)
	copy(dst[hdr_len:hdr_len + n], lits)
	return hdr_len + n, true
}
