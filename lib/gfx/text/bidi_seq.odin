// Isolating run sequences for the UAX #9 resolver (see bidi.odin):
// weak types (W1-W7), paired brackets (N0/BD16), neutrals (N1-N2)
// and implicit levels (I1-I2), applied one BD13 sequence at a time.
package text

// process_sequences walks the level runs of [s,e) in order, builds
// each isolating run sequence (a level run chained through matching
// isolate initiator -> PDI runs) into w.seq_indexes, and resolves
// it. Runs starting with a matched PDI are continuations and are
// skipped as sequence starts.
@(private)
process_sequences :: proc(w: ^Bidi_Work, s, e: int, para: u8, run_count: int, out_levels: []u8) {
	for ridx in 0 ..< run_count {
		first := int(w.run_starts[ridx])
		if w.initial[first] == .PDI && w.matching_isolate[first] >= 0 {
			continue
		}
		seq_len := 0
		cur := ridx
		for {
			for idx := int(w.run_starts[cur]); idx < int(w.run_ends[cur]); idx += 1 {
				if !is_removed_x9(w.initial[idx]) {
					w.seq_indexes[seq_len] = i32(idx)
					seq_len += 1
				}
			}
			if seq_len == 0 {
				break
			}
			last := int(w.seq_indexes[seq_len - 1])
			if !is_isolate_initiator(w.initial[last]) || int(w.matching_pdi[last]) >= e {
				break
			}
			next_run := int(w.run_for_char[int(w.matching_pdi[last])])
			if next_run < 0 || next_run == cur {
				break
			}
			cur = next_run
		}
		if seq_len > 0 {
			process_one_sequence(w, s, e, para, seq_len, out_levels)
		}
	}
}

// process_one_sequence resolves w.seq_indexes[:seq_len] in place:
// copies result types, runs W/N0/N/I, writes final levels to
// out_levels and resolved types back to w.types.
@(private)
process_one_sequence :: proc(w: ^Bidi_Work, s, e: int, para: u8, seq_len: int, out_levels: []u8) {
	seq := w.seq_indexes[:seq_len]
	level := w.levels[int(seq[0])]
	prev := int(seq[0]) - 1
	for prev >= s && is_removed_x9(w.initial[prev]) {
		prev -= 1
	}
	prev_level := para
	if prev >= s {
		prev_level = w.levels[prev]
	}
	succ_level := para
	last_idx := int(seq[seq_len - 1])
	if !is_isolate_initiator(w.types[last_idx]) {
		limit := last_idx + 1
		for limit < e && is_removed_x9(w.initial[limit]) {
			limit += 1
		}
		if limit < e {
			succ_level = w.levels[limit]
		}
	}
	sos := type_for_level(max(prev_level, level))
	eos := type_for_level(max(succ_level, level))
	types := w.seq_types[:seq_len]
	for k in 0 ..< seq_len {
		types[k] = w.types[int(seq[k])]
	}
	resolve_weak(types, sos, eos)
	resolve_brackets(w, seq, types, sos, level)
	resolve_neutrals(types, sos, eos, level)
	for k in 0 ..< seq_len {
		idx := int(seq[k])
		w.types[idx] = types[k]
		out_levels[idx] = implicit_level(types[k], level)
	}
}

@(private)
implicit_level :: proc(t: Bidi_Class, level: u8) -> u8 {
	if level % 2 == 0 {
		switch t {
		case .R:
			return level + 1
		case .EN, .AN:
			return level + 2
		case .L:
			return level
		case .AL, .ES, .ET, .CS, .NSM, .BN, .B, .S, .WS, .ON, .LRE, .LRO,
		     .RLE, .RLO, .PDF, .LRI, .RLI, .FSI, .PDI:
			return level
		}
	}
	switch t {
	case .R:
		return level
	case .L, .EN, .AN:
		return level + 1
	case .AL, .ES, .ET, .CS, .NSM, .BN, .B, .S, .WS, .ON, .LRE, .LRO, .RLE,
	     .RLO, .PDF, .LRI, .RLI, .FSI, .PDI:
		return level
	}
	return level
}

// resolve_weak applies W1-W7 to one sequence's types in place.
@(private)
resolve_weak :: proc(types: []Bidi_Class, sos, eos: Bidi_Class) {
	// W1: NSM takes the preceding type (sos at the start).
	prev_t := sos
	for i in 0 ..< len(types) {
		if types[i] == .NSM {
			types[i] = prev_t
		} else {
			prev_t = types[i]
		}
	}
	// W2: EN after AL becomes AN.
	for i in 0 ..< len(types) {
		if types[i] != .EN {
			continue
		}
		for j := i - 1; j >= 0; j -= 1 {
			if types[j] == .AL {
				types[i] = .AN
				break
			}
			if types[j] == .L || types[j] == .R {
				break
			}
		}
	}
	// W3: AL becomes R.
	for i in 0 ..< len(types) {
		if types[i] == .AL {
			types[i] = .R
		}
	}
	// W4: a single separator between matching number types joins them.
	for i := 1; i + 1 < len(types); i += 1 {
		if types[i] == .ES && types[i - 1] == .EN && types[i + 1] == .EN {
			types[i] = .EN
		} else if types[i] == .CS && types[i - 1] == .AN && types[i + 1] == .AN {
			types[i] = .AN
		} else if types[i] == .CS && types[i - 1] == .EN && types[i + 1] == .EN {
			types[i] = .EN
		}
	}
	// W5: an ET run adjacent to EN becomes EN.
	for i := 0; i < len(types); {
		if types[i] != .ET {
			i += 1
			continue
		}
		j := i + 1
		for j < len(types) && types[j] == .ET {
			j += 1
		}
		near := sos
		if i > 0 {
			near = types[i - 1]
		}
		if near != .EN {
			near = eos
			if j < len(types) {
				near = types[j]
			}
		}
		if near == .EN {
			for k := i; k < j; k += 1 {
				types[k] = .EN
			}
		}
		i = j
	}
	// W6: remaining separators/terminators become ON.
	for i in 0 ..< len(types) {
		if types[i] == .ES || types[i] == .ET || types[i] == .CS {
			types[i] = .ON
		}
	}
	// W7: EN after L (or at sos L) becomes L.
	for i in 0 ..< len(types) {
		if types[i] != .EN {
			continue
		}
		strong := sos
		for j := i - 1; j >= 0; j -= 1 {
			if types[j] == .L || types[j] == .R {
				strong = types[j]
				break
			}
		}
		if strong == .L {
			types[i] = .L
		}
	}
}

@(private)
is_neutral_type :: proc(c: Bidi_Class) -> bool {
	switch c {
	case .WS, .ON, .B, .S, .LRI, .RLI, .FSI, .PDI:
		return true
	case .L, .R, .AL, .EN, .ES, .ET, .AN, .CS, .NSM, .BN, .LRE, .LRO, .RLE,
	     .RLO, .PDF:
		return false
	}
	return false
}

// resolve_neutrals applies N1/N2 to one sequence's types in place.
@(private)
resolve_neutrals :: proc(types: []Bidi_Class, sos, eos: Bidi_Class, level: u8) {
	for i := 0; i < len(types); {
		if !is_neutral_type(types[i]) {
			i += 1
			continue
		}
		j := i + 1
		for j < len(types) && is_neutral_type(types[j]) {
			j += 1
		}
		lead := sos
		if i > 0 {
			lead = types[i - 1]
			if lead == .EN || lead == .AN {
				lead = .R
			}
		}
		trail := eos
		if j < len(types) {
			trail = types[j]
			if trail == .EN || trail == .AN {
				trail = .R
			}
		}
		resolved := lead if lead == trail else type_for_level(level)
		for k := i; k < j; k += 1 {
			types[k] = resolved
		}
		i = j
	}
}

@(private)
canon_bracket :: proc(r: rune) -> rune {
	switch r {
	case 0x2329:
		return 0x3008
	case 0x232A:
		return 0x3009
	}
	return r
}

@(private)
strong_n0 :: proc(c: Bidi_Class) -> Bidi_Class {
	switch c {
	case .EN, .AN, .AL, .R:
		return .R
	case .L:
		return .L
	case .ES, .ET, .CS, .NSM, .BN, .B, .S, .WS, .ON, .LRE, .LRO, .RLE, .RLO,
	     .PDF, .LRI, .RLI, .FSI, .PDI:
		return .ON
	}
	return .ON
}

// resolve_brackets applies N0/BD16: locate bracket pairs in the
// sequence (ON brackets only, stack depth 63, canonical 2329/232A
// equivalence), then resolve pairs in opening order.
@(private)
resolve_brackets :: proc(w: ^Bidi_Work, seq: []i32, types: []Bidi_Class, sos: Bidi_Class, level: u8) {
	depth := 0
	pairs := 0
	for k in 0 ..< len(seq) {
		if types[k] != .ON {
			continue
		}
		entry, ok := bracket_entry(w.runes[int(seq[k])])
		if !ok {
			continue
		}
		if entry.is_open {
			if depth == 63 {
				depth = 0
				break
			}
			w.bracket_stack[depth] = i32(k)
			depth += 1
			continue
		}
		matched := -1
		for d := depth - 1; d >= 0; d -= 1 {
			opener_k := int(w.bracket_stack[d])
			if canon_bracket(entry.pair) == canon_bracket(w.runes[int(seq[opener_k])]) {
				matched = d
				break
			}
		}
		if matched >= 0 {
			w.pair_open[pairs] = w.bracket_stack[matched]
			w.pair_close[pairs] = i32(k)
			pairs += 1
			depth = matched
		}
	}
	// Insertion sort pairs by opening position (pairs are few).
	for i := 1; i < pairs; i += 1 {
		for j := i; j > 0 && w.pair_open[j - 1] > w.pair_open[j]; j -= 1 {
			w.pair_open[j - 1], w.pair_open[j] = w.pair_open[j], w.pair_open[j - 1]
			w.pair_close[j - 1], w.pair_close[j] = w.pair_close[j], w.pair_close[j - 1]
		}
	}
	dir_embed := type_for_level(level)
	for p in 0 ..< pairs {
		opener := int(w.pair_open[p])
		closer := int(w.pair_close[p])
		content: Bidi_Class = .ON
		for k := opener + 1; k < closer; k += 1 {
			st := strong_n0(types[k])
			if st == .ON {
				continue
			}
			if st == dir_embed {
				content = dir_embed
				break
			}
			content = st
		}
		if content == .ON {
			continue
		}
		dir_pair := content
		if content != dir_embed {
			before := sos
			for k := opener - 1; k >= 0; k -= 1 {
				if st := strong_n0(types[k]); st != .ON {
					before = st
					break
				}
			}
			dir_pair = dir_embed if before == dir_embed || before == .ON else before
		}
		types[opener] = dir_pair
		types[closer] = dir_pair
		for k := opener + 1; k < len(seq) && w.initial[int(seq[k])] == .NSM; k += 1 {
			types[k] = dir_pair
		}
		for k := closer + 1; k < len(seq) && w.initial[int(seq[k])] == .NSM; k += 1 {
			types[k] = dir_pair
		}
	}
}
