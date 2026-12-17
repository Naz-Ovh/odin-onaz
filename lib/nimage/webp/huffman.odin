// VP8L little-endian bit reader and flat 2-level canonical Huffman LUT.
package webp

import "base:runtime"

MAX_HUFF_BITS :: 15
HUFF_ROOT_BITS :: 8
HUFF_ROOT_SIZE :: 1 << HUFF_ROOT_BITS
MAX_HUFF_ALPHABET :: 2328

// Huff_Entry is one flat LUT slot: bits is code length (0 for a single leaf);
// value is the symbol, or for root subtable pointers the subtable start index.
Huff_Entry :: struct {
	bits:  u8,
	value: u16,
}

// Huff_Table owns one canonical decode table: root [256] + secondary tables in
// one flat contiguous allocation.
Huff_Table :: struct {
	entries:   []Huff_Entry,
	allocator: runtime.Allocator,
}

// huff_destroy releases entries and resets t to its valid zero value.
@(private)
huff_destroy :: proc(t: ^Huff_Table) {
	if t == nil {
		return
	}
	if t.entries != nil {
		delete(t.entries, t.allocator)
	}
	t^ = {}
}

// reverse_bits reverses the n least significant bits of x (table build only).
@(private, require_results)
reverse_bits :: proc(x: u32, n: int) -> u32 {
	r: u32
	for i in 0 ..< n {
		r = (r << 1) | ((x >> uint(i)) & 1)
	}
	return r
}

// next_huff_key advances the reversed canonical code key of length len.
@(private, require_results)
next_huff_key :: proc(key: u32, len: int) -> u32 {
	step := u32(1) << uint(len - 1)
	for (key & step) != 0 {
		step >>= 1
	}
	if step == 0 {
		return key
	}
	return (key & (step - 1)) + step
}

// next_table_bit_size computes the width of a secondary LUT for codes longer
// than root_bits, mirroring libwebp's huffman_utils.c.
@(private, require_results)
next_table_bit_size :: proc(count: []int, len_in, root_bits: int) -> int {
	left := 1 << uint(len_in - root_bits)
	l := len_in
	for l < MAX_HUFF_BITS {
		left -= count[l]
		if left <= 0 {
			break
		}
		l += 1
		left <<= 1
	}
	return l - root_bits
}

// replicate fills entries[base + j] for j = end-step, end-2*step, ..., 0.
// Bounds: base < step and base + end <= len(entries) in both call sites.
@(private)
replicate :: proc(entries: []Huff_Entry, base, step, end: int, code: Huff_Entry) #no_bounds_check {
	for j := end - step; j >= 0; j -= step {
		entries[base + j] = code
	}
}

// huff_sort fills sorted with symbols by increasing code length and symbol.
@(private, require_results)
huff_sort :: proc(lengths: []u8, alphabet: int, sorted: []u16, count: ^[16]int) -> (n: int, ok: bool) {
	for i in 0 ..< 16 {
		count[i] = 0
	}
	for s in 0 ..< alphabet {
		l := int(lengths[s])
		if l > MAX_HUFF_BITS {
			return 0, false
		}
		count[l] += 1
	}
	if count[0] == alphabet {
		return 0, false
	}
	offset: [16]int
	offset[1] = 0
	for l in 1 ..< MAX_HUFF_BITS {
		if count[l] > (1 << uint(l)) {
			return 0, false
		}
		offset[l + 1] = offset[l] + count[l]
	}
	if count[MAX_HUFF_BITS] > (1 << uint(MAX_HUFF_BITS)) {
		return 0, false
	}
	next := offset
	for s in 0 ..< alphabet {
		l := int(lengths[s])
		if l > 0 {
			if next[l] >= len(sorted) {
				return 0, false
			}
			sorted[next[l]] = u16(s)
			next[l] += 1
			n += 1
		}
	}
	return n, true
}

// huff_core builds or sizes the flat table. fill=false computes the total size
// only; fill=true writes root and secondary tables into entries.
@(private, require_results)
huff_core :: proc(lengths: []u8, alphabet: int, sorted: []u16, entries: []Huff_Entry, fill: bool) -> (total: int, ok: bool) {
	count: [16]int
	n_syms, sort_ok := huff_sort(lengths, alphabet, sorted, &count)
	if !sort_ok {
		return 0, false
	}
	if n_syms == 1 {
		if fill {
			for i in 0 ..< HUFF_ROOT_SIZE {
				entries[i] = Huff_Entry{bits = 0, value = sorted[0]}
			}
		}
		return HUFF_ROOT_SIZE, true
	}
	// counts are mutated while walking lengths; rebuild from sorted symbols.
	for i in 0 ..< 16 {
		count[i] = 0
	}
	for s in 0 ..< alphabet {
		l := int(lengths[s])
		if l > 0 {
			count[l] += 1
		}
	}
	key: u32 = 0
	low: u32 = 0xffffffff
	symbol := 0
	num_nodes := 1
	num_open := 1
	table_start := 0
	table_size := HUFF_ROOT_SIZE
	total = HUFF_ROOT_SIZE
	step := 2
	for l in 1 ..= HUFF_ROOT_BITS {
		num_open <<= 1
		num_nodes += num_open
		num_open -= count[l]
		if num_open < 0 {
			return 0, false
		}
		for count[l] > 0 {
			code := Huff_Entry{bits = u8(l), value = sorted[symbol]}
			symbol += 1
			if fill {
				replicate(entries, int(key), step, HUFF_ROOT_SIZE, code)
			}
			key = next_huff_key(key, l)
			count[l] -= 1
		}
		step <<= 1
	}
	for l in HUFF_ROOT_BITS + 1 ..= MAX_HUFF_BITS {
		num_open <<= 1
		num_nodes += num_open
		num_open -= count[l]
		if num_open < 0 {
			return 0, false
		}
		step = 1 << uint(l - HUFF_ROOT_BITS)
		for count[l] > 0 {
			if (key & 0xff) != low {
				table_start += table_size
				table_bits := next_table_bit_size(count[:], l, HUFF_ROOT_BITS)
				table_size = 1 << uint(table_bits)
				total += table_size
				if total > 0xffff {
					return 0, false
				}
				low = key & 0xff
				if fill {
					entries[int(low)] = Huff_Entry{
						bits = u8(table_bits + HUFF_ROOT_BITS),
						value = u16(table_start),
					}
				}
			}
			code := Huff_Entry{bits = u8(l - HUFF_ROOT_BITS), value = sorted[symbol]}
			symbol += 1
			if fill {
				base := table_start + int(key >> uint(HUFF_ROOT_BITS))
				replicate(entries, base, step, table_size, code)
			}
			key = next_huff_key(key, l)
			count[l] -= 1
		}
	}
	if num_nodes != 2*n_syms - 1 {
		return 0, false
	}
	return total, true
}

// huff_build validates the lengths and constructs a flat LUT table.
@(private, require_results)
huff_build :: proc(lengths: []u8, alphabet: int, allocator: runtime.Allocator) -> (t: Huff_Table, err: Error) {
	sorted: [MAX_HUFF_ALPHABET]u16
	total, ok := huff_core(lengths, alphabet, sorted[:], nil, false)
	if !ok {
		return {}, .Corrupt_Bitstream
	}
	entries, merr := make([]Huff_Entry, total, allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	_, ok2 := huff_core(lengths, alphabet, sorted[:], entries, true)
	if !ok2 {
		delete(entries, allocator)
		return {}, .Corrupt_Bitstream
	}
	return Huff_Table{entries = entries, allocator = allocator}, .None
}

// huff_decode consumes one canonical code from the bit reader.
@(private, require_results)
huff_decode :: #force_inline proc (r: ^Bit_Reader, t: ^Huff_Table) -> u16 {
	e := t.entries[int(br_peek_bits(r, HUFF_ROOT_BITS)) & (HUFF_ROOT_SIZE - 1)]
	if e.bits > HUFF_ROOT_BITS {
		br_consume(r, HUFF_ROOT_BITS)
		sub_bits := u32(e.bits) - HUFF_ROOT_BITS
		extra := br_peek_bits(r, sub_bits)
		e = t.entries[int(e.value) + int(extra)]
		br_consume(r, u32(e.bits))
		return e.value
	}
	br_consume(r, u32(e.bits))
	return e.value
}

Huff_Enc :: struct {
	lengths:  [MAX_ENC_ALPHA]u8,
	codes:    [MAX_ENC_ALPHA]u32,
	active:   int,
	simple:   bool,
	nsyms:    int,
	syms:     [2]u16,
}

// build_lengths builds canonical Huffman lengths from frequencies, capped at
// max_bits with a balanced fallback when skew exceeds the limit.
@(private)
build_lengths :: proc(freq: []u32, lengths: []u8, alphabet: int, max_bits: int) -> (active: int, ok: bool) {
	for i in 0 ..< alphabet { lengths[i] = 0 }
	act: [MAX_ENC_ALPHA]int
	af: [MAX_ENC_ALPHA]u64
	for s in 0 ..< alphabet {
		if freq[s] > 0 {
			act[active] = s
			af[active] = u64(freq[s])
			active += 1
		}
	}
	if active == 0 {
		lengths[0] = 1
		return 0, true
	}
	if active == 1 {
		lengths[act[0]] = 1
		return 1, true
	}
	if active == 2 {
		lengths[act[0]] = 1
		lengths[act[1]] = 1
		return 2, true
	}
	parent: [2 * MAX_ENC_ALPHA]i16
	nfreq: [2 * MAX_ENC_ALPHA]u64
	for i in 0 ..< 2 * MAX_ENC_ALPHA {
		parent[i] = -1
		nfreq[i] = 0
	}
	for i in 0 ..< active {
		nfreq[i] = af[i]
	}
	node_count := active
	for node_count < 2*active - 1 {
		m1, m2 := -1, -1
		for i in 0 ..< node_count {
			if parent[i] >= 0 { continue }
			if m1 < 0 || nfreq[i] < nfreq[m1] || (nfreq[i] == nfreq[m1] && i < m1) {
				m2 = m1
				m1 = i
			} else if m2 < 0 || nfreq[i] < nfreq[m2] {
				m2 = i
			}
		}
		if m1 < 0 || m2 < 0 { return 0, false }
		nfreq[node_count] = nfreq[m1] + nfreq[m2]
		parent[m1] = i16(node_count)
		parent[m2] = i16(node_count)
		parent[node_count] = -1
		node_count += 1
	}
	max_depth := 0
	for i in 0 ..< active {
		d := 0
		p := int(parent[i])
		for p >= 0 {
			d += 1
			p = int(parent[p])
		}
		if d > max_depth { max_depth = d }
		lengths[act[i]] = u8(d)
	}
	if max_depth > max_bits {
		// Balanced fallback: ceil(log2(n)) tree with shorter codes for heavy
		// symbols. Order active leaves by descending frequency.
		order: [MAX_ENC_ALPHA]int
		for i in 0 ..< active { order[i] = i }
		for i in 1 ..< active {
			v := order[i]
			j := i - 1
			for j >= 0 && (af[order[j]] < af[v] || (af[order[j]] == af[v] && act[order[j]] > act[v])) {
				order[j + 1] = order[j]
				j -= 1
			}
			order[j + 1] = v
		}
		k := 1
		for (1 << uint(k)) < active { k += 1 }
		short := (1 << uint(k)) - active
		for i in 0 ..< active {
			lengths[act[order[i]]] = u8(i < short ? k - 1 : k)
		}
	}
	return active, true
}

// enc_huff_build fills a Huff_Enc code table and canonical reversed codes.
@(private)
enc_huff_build :: proc(freq: []u32, alphabet: int, h: ^Huff_Enc) {
	h^ = {}
	h.active, _ = build_lengths(freq, h.lengths[:alphabet], alphabet, 15)
	if h.active == 0 {
		h.nsyms = 1
		h.syms[0] = 0
		h.simple = true
		return
	}
	if h.active == 1 {
		for s in 0 ..< alphabet {
			if h.lengths[s] > 0 {
				h.nsyms = 1
				h.syms[0] = u16(s)
				h.simple = s < 256
				break
			}
		}
	} else if h.active == 2 {
		n := 0
		ok := true
		for s in 0 ..< alphabet {
			if h.lengths[s] > 0 {
				if n < 2 { h.syms[n] = u16(s) }
				if s >= 256 { ok = false }
				n += 1
			}
		}
		h.nsyms = 2
		h.simple = ok
	}
	count: [16]int
	for s in 0 ..< alphabet { count[h.lengths[s]] += 1 }
	next: [16]u32
	next[1] = 0
	for l in 2 ..< 16 { next[l] = (next[l - 1] + u32(count[l - 1])) << 1 }
	for s in 0 ..< alphabet {
		l := int(h.lengths[s])
		if l > 0 {
			h.codes[s] = reverse_bits(next[l], l)
			next[l] += 1
		}
	}
}

@(private)
enc_code_len :: #force_inline proc (h: ^Huff_Enc, sym: int) -> u32 {
	if h.active <= 1 { return 0 }
	return u32(h.lengths[sym])
}

@(private)
enc_write_symbol :: proc(w: ^Bit_Writer, h: ^Huff_Enc, sym: int) {
	n := enc_code_len(h, sym)
	if n > 0 { bw_write(w, h.codes[sym], n) }
}

CL_Token :: struct {
	sym:   u8,
	extra: u8,
	ebits: u8,
}

// write_huff_header emits simple or normal VP8L prefix-code description.
@(private)
write_huff_header :: proc(w: ^Bit_Writer, h: ^Huff_Enc, alphabet: int) {
	if h.simple {
		bw_write(w, 1, 1)
		bw_write(w, u32(h.nsyms - 1), 1)
		s0 := u32(h.syms[0])
		if s0 <= 1 {
			bw_write(w, 0, 1)
			bw_write(w, s0, 1)
		} else {
			bw_write(w, 1, 1)
			bw_write(w, s0, 8)
		}
		if h.nsyms == 2 { bw_write(w, u32(h.syms[1]), 8) }
		return
	}
	// Run-length encode zero runs with codes 17 (3..10) and 18 (11..138).
	tokens: [MAX_ENC_ALPHA]CL_Token
	nt := 0
	i := 0
	for i < alphabet {
		if h.lengths[i] == 0 {
			run := 0
			for i < alphabet && h.lengths[i] == 0 { run += 1; i += 1 }
			for run > 0 {
				if run >= 11 {
					take := min(run, 138)
					tokens[nt] = CL_Token{sym = 18, extra = u8(take - 11), ebits = 7}
					nt += 1
					run -= take
				} else if run >= 3 {
					take := min(run, 10)
					tokens[nt] = CL_Token{sym = 17, extra = u8(take - 3), ebits = 3}
					nt += 1
					run -= take
				} else {
					tokens[nt] = CL_Token{sym = 0}
					nt += 1
					run -= 1
				}
			}
		} else {
			tokens[nt] = CL_Token{sym = h.lengths[i]}
			nt += 1
			i += 1
		}
	}
	cl_freq: [19]u32
	for k in 0 ..< nt { cl_freq[tokens[k].sym] += 1 }
	cl_active := 0
	cl_only := 0
	for s in 0 ..< 19 {
		if cl_freq[s] > 0 { cl_active += 1; cl_only = s }
	}
	if cl_active < 2 {
		dummy := 1 if cl_only == 0 else 0
		cl_freq[dummy] += 1
	}
	cl_lengths: [19]u8
	build_lengths(cl_freq[:], cl_lengths[:], 19, 7)
	cl_codes: [19]u32
	cl_count: [8]int
	for s in 0 ..< 19 { cl_count[cl_lengths[s]] += 1 }
	cl_next: [8]u32
	cl_next[1] = 0
	for l in 2 ..< 8 { cl_next[l] = (cl_next[l - 1] + u32(cl_count[l - 1])) << 1 }
	for s in 0 ..< 19 {
		l := int(cl_lengths[s])
		if l > 0 {
			cl_codes[s] = reverse_bits(cl_next[l], l)
			cl_next[l] += 1
		}
	}
	bw_write(w, 0, 1) // normal code lengths
	bw_write(w, 15, 4) // 4 + 15 = 19 code-length code lengths
	for k in 0 ..< 19 {
		bw_write(w, u32(cl_lengths[VP8L_CODE_LEN_ORDER[k]]), 3)
	}
	bw_write(w, 0, 1) // max_symbol = alphabet
	for k in 0 ..< nt {
		t := tokens[k]
		bw_write(w, cl_codes[t.sym], u32(cl_lengths[t.sym]))
		if t.ebits > 0 { bw_write(w, u32(t.extra), u32(t.ebits)) }
	}
}
