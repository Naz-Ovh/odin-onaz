// Portable Unicode Bidirectional Algorithm (UAX #9) resolver.
//
// core:unicode has no bidi class or script property, so classes come
// from the generated ranges in bidi_table.odin (Unicode 16.0.0,
// tools/gen_bidi). This file resolves one text (split into
// paragraphs at B-class runes, rule P1) through X1-X10: paragraph
// level (P2/P3, auto/LTR/RTL), explicit embeddings, isolates and
// overrides (X1-X8, including LRI/RLI/FSI/PDI and LRE/RLE/PDF/LRO/
// RLO), then isolating run sequences (BD13) with weak, bracket-pair
// (N0/BD16) and neutral resolution and implicit levels (W, N, I) in
// bidi_seq.odin. Rule L1 is not applied here; L2 visual ordering of
// a level array is bidi_visual_order, and paragraph layout applies
// L2 to runs per line. Characters removed by X9 (explicit format
// codes and BN) get the level of the preceding character (or the
// paragraph level at the start), matching the reference behaviour
// that keeps level runs unbroken.
package text

import "core:unicode/utf8"

// Bidi_Class is a Unicode Bidi_Class value. L is the zero value and
// the default for code points the generated table does not list.
Bidi_Class :: enum u8 {
	L,
	R,
	AL,
	EN,
	ES,
	ET,
	AN,
	CS,
	NSM,
	BN,
	B,
	S,
	WS,
	ON,
	LRE,
	LRO,
	RLE,
	RLO,
	PDF,
	LRI,
	RLI,
	FSI,
	PDI,
}

// Paragraph_Direction selects the paragraph embedding level.
// Auto (zero) applies P2/P3: first strong character, skipping
// isolate contents, defaulting to LTR.
Paragraph_Direction :: enum u8 {
	Auto,
	LTR,
	RTL,
}

// bidi_class returns the Bidi_Class of r from the generated table.
// Unlisted code points (including unassigned ones outside the
// RTL-script blocks whose defaults the table lists) are L.
bidi_class :: proc(r: rune) -> Bidi_Class {
	lo, hi := 0, len(bidi_ranges)
	for lo < hi {
		mid := (lo + hi) / 2
		if r < bidi_ranges[mid].lo {
			hi = mid
		} else if r > bidi_ranges[mid].hi {
			lo = mid + 1
		} else {
			return bidi_ranges[mid].class
		}
	}
	return .L
}

// mirrored_rune returns the mirrored glyph code point of r (from
// BidiMirroring.txt), or 0 when r has none. Callers rendering a run
// with an odd level substitute this glyph for mirrored brackets.
mirrored_rune :: proc(r: rune) -> rune {
	lo, hi := 0, len(mirror_entries)
	for lo < hi {
		mid := (lo + hi) / 2
		if r < mirror_entries[mid].r {
			hi = mid
		} else if r > mirror_entries[mid].r {
			lo = mid + 1
		} else {
			return mirror_entries[mid].mirror
		}
	}
	return 0
}

// bracket_entry returns the generated Bidi_Paired_Bracket entry of
// r (pair is its counterpart bracket), if r is a paired bracket.
@(private)
bracket_entry :: proc(r: rune) -> (entry: Bracket_Entry, ok: bool) {
	lo, hi := 0, len(bracket_entries)
	for lo < hi {
		mid := (lo + hi) / 2
		if r < bracket_entries[mid].r {
			hi = mid
		} else if r > bracket_entries[mid].r {
			lo = mid + 1
		} else {
			return bracket_entries[mid], true
		}
	}
	return {}, false
}

@(private)
is_removed_x9 :: proc(c: Bidi_Class) -> bool {
	switch c {
	case .LRE, .LRO, .RLE, .RLO, .PDF, .BN:
		return true
	case .L, .R, .AL, .EN, .ES, .ET, .AN, .CS, .NSM, .B, .S, .WS, .ON,
	     .LRI, .RLI, .FSI, .PDI:
		return false
	}
	return false
}

@(private)
is_isolate_initiator :: proc(c: Bidi_Class) -> bool {
	return c == .LRI || c == .RLI || c == .FSI
}

@(private)
type_for_level :: proc(level: u8) -> Bidi_Class {
	return .L if level % 2 == 0 else .R
}

// Bidi_Work is the resolver scratch. Every slice is sized to the
// rune count of one resolve call; see make_bidi_work.
@(private)
Bidi_Work :: struct {
	runes:            []rune,
	initial:          []Bidi_Class,
	types:            []Bidi_Class,
	seq_types:        []Bidi_Class,
	levels:           []u8,
	matching_pdi:     []i32,
	matching_isolate: []i32,
	run_for_char:     []i32,
	run_starts:       []i32,
	run_ends:         []i32,
	run_levels:       []u8,
	seq_indexes:      []i32,
	bracket_stack:    []i32,
	pair_open:        []i32,
	pair_close:       []i32,
}

// BIDI_STACK_RUNES is the rune count up to which resolve_bidi_into
// keeps its scratch in fixed stack arrays (no allocation at all).
BIDI_STACK_RUNES :: 256

@(private)
make_bidi_work :: proc(n: int, allocator := context.temp_allocator) -> (w: Bidi_Work, ok: bool) {
	w.runes, _ = make([]rune, n, allocator)
	if w.runes == nil && n > 0 {
		return {}, false
	}
	w.initial, _ = make([]Bidi_Class, n, allocator)
	w.types, _ = make([]Bidi_Class, n, allocator)
	w.seq_types, _ = make([]Bidi_Class, n, allocator)
	w.levels, _ = make([]u8, n, allocator)
	w.matching_pdi, _ = make([]i32, n, allocator)
	w.matching_isolate, _ = make([]i32, n, allocator)
	w.run_for_char, _ = make([]i32, n, allocator)
	w.run_starts, _ = make([]i32, n, allocator)
	w.run_ends, _ = make([]i32, n, allocator)
	w.run_levels, _ = make([]u8, n, allocator)
	w.seq_indexes, _ = make([]i32, n, allocator)
	w.bracket_stack, _ = make([]i32, n, allocator)
	w.pair_open, _ = make([]i32, n, allocator)
	w.pair_close, _ = make([]i32, n, allocator)
	if w.initial == nil && n > 0 {
		delete_bidi_work(&w, allocator)
		return {}, false
	}
	return w, true
}

@(private)
delete_bidi_work :: proc(w: ^Bidi_Work, allocator := context.temp_allocator) {
	delete(w.runes, allocator)
	delete(w.initial, allocator)
	delete(w.types, allocator)
	delete(w.seq_types, allocator)
	delete(w.levels, allocator)
	delete(w.matching_pdi, allocator)
	delete(w.matching_isolate, allocator)
	delete(w.run_for_char, allocator)
	delete(w.run_starts, allocator)
	delete(w.run_ends, allocator)
	delete(w.run_levels, allocator)
	delete(w.seq_indexes, allocator)
	delete(w.bracket_stack, allocator)
	delete(w.pair_open, allocator)
	delete(w.pair_close, allocator)
	w^ = {}
}

// resolve_bidi_into resolves embedding levels per rune of text:
// out_levels[i] is the level of rune i (pre-L1). out_para_levels,
// when non-nil, receives the paragraph embedding level of each
// rune's paragraph. Both outs are caller-owned; a short out returns
// the rune count with Buffer_Too_Small and is untouched. Scratch
// lives in stack arrays up to BIDI_STACK_RUNES runes and in
// temp-allocator slices (freed before return) above that, so for
// longer texts the caller must free the temp allocator per batch
// as everywhere in this package. Invalid UTF-8 is Invalid_Utf8.
@(require_results)
resolve_bidi_into :: proc(
	text: string,
	dir: Paragraph_Direction,
	out_levels: []u8,
	out_para_levels: []u8,
) -> (count: int, err: Text_Error) {
	if !utf8.valid_string(text) {
		return 0, .Invalid_Utf8
	}
	n := 0
	for pos := 0; pos < len(text); {
		_, size := utf8.decode_rune_in_string(text[pos:])
		pos += size
		n += 1
	}
	if n > len(out_levels) || (out_para_levels != nil && n > len(out_para_levels)) {
		return n, .Buffer_Too_Small
	}
	stack_runes: [BIDI_STACK_RUNES]rune
	stack_initial: [BIDI_STACK_RUNES]Bidi_Class
	stack_types: [BIDI_STACK_RUNES]Bidi_Class
	stack_seq_types: [BIDI_STACK_RUNES]Bidi_Class
	stack_levels: [BIDI_STACK_RUNES]u8
	stack_matching_pdi: [BIDI_STACK_RUNES]i32
	stack_matching_isolate: [BIDI_STACK_RUNES]i32
	stack_run_for_char: [BIDI_STACK_RUNES]i32
	stack_run_starts: [BIDI_STACK_RUNES]i32
	stack_run_ends: [BIDI_STACK_RUNES]i32
	stack_run_levels: [BIDI_STACK_RUNES]u8
	stack_seq_indexes: [BIDI_STACK_RUNES]i32
	stack_bracket_stack: [BIDI_STACK_RUNES]i32
	stack_pair_open: [BIDI_STACK_RUNES]i32
	stack_pair_close: [BIDI_STACK_RUNES]i32
	w: Bidi_Work
	if n <= BIDI_STACK_RUNES {
		w.runes = stack_runes[:n]
		w.initial = stack_initial[:n]
		w.types = stack_types[:n]
		w.seq_types = stack_seq_types[:n]
		w.levels = stack_levels[:n]
		w.matching_pdi = stack_matching_pdi[:n]
		w.matching_isolate = stack_matching_isolate[:n]
		w.run_for_char = stack_run_for_char[:n]
		w.run_starts = stack_run_starts[:n]
		w.run_ends = stack_run_ends[:n]
		w.run_levels = stack_run_levels[:n]
		w.seq_indexes = stack_seq_indexes[:n]
		w.bracket_stack = stack_bracket_stack[:n]
		w.pair_open = stack_pair_open[:n]
		w.pair_close = stack_pair_close[:n]
	}
	heap_work := false
	if n > BIDI_STACK_RUNES {
		wk, ok := make_bidi_work(n, context.temp_allocator)
		if !ok {
			return n, .Buffer_Too_Small
		}
		w = wk
		heap_work = true
	}
	ri := 0
	for pos := 0; pos < len(text); {
		r, size := utf8.decode_rune_in_string(text[pos:])
		w.runes[ri] = r
		w.initial[ri] = bidi_class(r)
		ri += 1
		pos += size
	}
	seg_start := 0
	for {
		seg_end := seg_start
		for seg_end < n && w.initial[seg_end] != .B {
			seg_end += 1
		}
		para := resolve_bidi_segment(&w, seg_start, seg_end, dir, out_levels)
		for i := seg_start; i < seg_end; i += 1 {
			if out_para_levels != nil {
				out_para_levels[i] = para
			}
		}
		if seg_end >= n {
			break
		}
		out_levels[seg_end] = para
		if out_para_levels != nil {
			out_para_levels[seg_end] = para
		}
		seg_start = seg_end + 1
	}
	if heap_work {
		delete_bidi_work(&w, context.temp_allocator)
	}
	return n, nil
}

// bidi_levels is the allocating convenience over resolve_bidi_into:
// levels are allocated with allocator (delete with the same one).
// Scratch follows resolve_bidi_into's temp-allocator rule.
@(require_results)
bidi_levels :: proc(
	text: string,
	dir: Paragraph_Direction,
	allocator := context.allocator,
) -> (levels: []u8, err: Error) {
	if !utf8.valid_string(text) {
		return nil, Text_Error.Invalid_Utf8
	}
	n := utf8.rune_count_in_string(text)
	out, merr := make([]u8, n, allocator)
	if merr != nil {
		return nil, merr
	}
	count, terr := resolve_bidi_into(text, dir, out, nil)
	if terr != nil {
		delete(out, allocator)
		return nil, terr
	}
	return out[:count], nil
}

// compute_matching fills matching_pdi / matching_isolate (BD9) for
// the paragraph segment [s,e). Unmatched initiators point at e.
@(private)
compute_matching :: proc(w: ^Bidi_Work, s, e: int) {
	for i := s; i < e; i += 1 {
		w.matching_pdi[i] = -1
		w.matching_isolate[i] = -1
	}
	for i := s; i < e; i += 1 {
		if !is_isolate_initiator(w.initial[i]) {
			continue
		}
		depth := 1
		w.matching_pdi[i] = i32(e)
		for j := i + 1; j < e; j += 1 {
			if is_isolate_initiator(w.initial[j]) {
				depth += 1
			} else if w.initial[j] == .PDI {
				depth -= 1
				if depth == 0 {
					w.matching_pdi[i] = i32(j)
					w.matching_isolate[j] = i32(i)
					break
				}
			}
		}
	}
}

// para_level_of applies P2/P3 to [s,e) using initial types and the
// matching isolates of this segment.
@(private)
para_level_of :: proc(w: ^Bidi_Work, s, e: int) -> u8 {
	for i := s; i < e; i += 1 {
		c := w.initial[i]
		if c == .L {
			return 0
		}
		if c == .R || c == .AL {
			return 1
		}
		if is_isolate_initiator(c) {
			i = int(w.matching_pdi[i]) - 1
			if i < s - 1 {
				i = s - 1
			}
		}
	}
	return 0
}

@(private)
segment_para_level :: proc(w: ^Bidi_Work, s, e: int, dir: Paragraph_Direction) -> u8 {
	switch dir {
	case .Auto:
		return para_level_of(w, s, e)
	case .LTR:
		return 0
	case .RTL:
		return 1
	}
	return 0
}

// explicit_levels applies X1-X8 over [s,e): w.levels gets explicit
// levels, w.types gets override-applied types (reset from initial).
@(private)
explicit_levels :: proc(w: ^Bidi_Work, s, e: int, para: u8) {
	stack_level: [126]u8
	stack_override: [126]Bidi_Class
	stack_isolate: [126]bool
	depth := 1
	stack_level[0] = para
	stack_override[0] = .ON
	overflow_isolate, overflow_embedding, valid_isolate := 0, 0, 0
	for i := s; i < e; i += 1 {
		w.levels[i] = para
		w.types[i] = w.initial[i]
	}
	for i := s; i < e; i += 1 {
		t := w.initial[i]
		top := depth - 1
		switch t {
		case .RLE, .LRE, .RLO, .LRO, .RLI, .LRI, .FSI:
			is_iso := is_isolate_initiator(t)
			is_rtl := t == .RLE || t == .RLO || t == .RLI
			if t == .FSI {
				is_rtl = para_level_of(w, i + 1, int(w.matching_pdi[i])) == 1
			}
			if is_iso {
				w.levels[i] = stack_level[top]
				if stack_override[top] != .ON {
					w.types[i] = stack_override[top]
				}
			}
			new_level := (stack_level[top] + 2) &~ 1 if !is_rtl else (stack_level[top] + 1) | 1
			if new_level <= 125 && overflow_isolate == 0 && overflow_embedding == 0 {
				if is_iso {
					valid_isolate += 1
				}
				override: Bidi_Class = .L if t == .LRO else .R if t == .RLO else .ON
				stack_level[depth] = new_level
				stack_override[depth] = override
				stack_isolate[depth] = is_iso
				depth += 1
				if !is_iso {
					w.levels[i] = new_level
				}
			} else if is_iso {
				overflow_isolate += 1
			} else if overflow_isolate == 0 {
				overflow_embedding += 1
			}
		case .PDI:
			if overflow_isolate > 0 {
				overflow_isolate -= 1
			} else if valid_isolate > 0 {
				overflow_embedding = 0
				for !stack_isolate[depth - 1] {
					depth -= 1
				}
				depth -= 1
				valid_isolate -= 1
			}
			w.levels[i] = stack_level[depth - 1]
		case .PDF:
			w.levels[i] = stack_level[top]
			if overflow_isolate > 0 {
			} else if overflow_embedding > 0 {
				overflow_embedding -= 1
			} else if !stack_isolate[top] && depth >= 2 {
				depth -= 1
			}
		case .B:
			depth = 1
			stack_level[0] = para
			stack_override[0] = .ON
			stack_isolate[0] = false
			overflow_isolate = 0
			overflow_embedding = 0
			valid_isolate = 0
			w.levels[i] = para
		case .L, .R, .AL, .EN, .ES, .ET, .AN, .CS, .NSM, .BN, .S, .WS, .ON:
			w.levels[i] = stack_level[top]
			if stack_override[top] != .ON {
				w.types[i] = stack_override[top]
			}
		}
	}
}

// build_level_runs groups non-X9 chars of [s,e) by explicit level
// into w.run_starts/run_ends/run_levels and sets run_for_char.
// Returns the run count. Run ranges may span removed chars; member
// scans skip them.
@(private)
build_level_runs :: proc(w: ^Bidi_Work, s, e: int) -> int {
	count := 0
	cur_level: u8
	cur_start := -1
	last_included := -1
	for i := s; i < e; i += 1 {
		w.run_for_char[i] = -1
		if is_removed_x9(w.initial[i]) {
			continue
		}
		lev := w.levels[i]
		if cur_start < 0 || lev != cur_level {
			if cur_start >= 0 {
				w.run_starts[count] = i32(cur_start)
				w.run_ends[count] = i32(last_included + 1)
				w.run_levels[count] = cur_level
				count += 1
			}
			cur_start = i
			cur_level = lev
		}
		w.run_for_char[i] = i32(count)
		last_included = i
	}
	if cur_start >= 0 {
		w.run_starts[count] = i32(cur_start)
		w.run_ends[count] = i32(last_included + 1)
		w.run_levels[count] = cur_level
		count += 1
	}
	return count
}

// resolve_bidi_segment resolves one paragraph [s,e) (no B inside)
// and returns its paragraph level. out_levels receives finals.
@(private)
resolve_bidi_segment :: proc(w: ^Bidi_Work, s, e: int, dir: Paragraph_Direction, out_levels: []u8) -> u8 {
	compute_matching(w, s, e)
	para := segment_para_level(w, s, e, dir)
	if s >= e {
		return para
	}
	explicit_levels(w, s, e, para)
	run_count := build_level_runs(w, s, e)
	process_sequences(w, s, e, para, run_count, out_levels)
	last := para
	for i := s; i < e; i += 1 {
		if is_removed_x9(w.initial[i]) {
			out_levels[i] = last
		} else {
			last = out_levels[i]
		}
	}
	return para
}

// bidi_visual_order applies rule L2 to a level array: out receives
// the logical indexes in visual (left-to-right) order. A short out
// returns the required count with Buffer_Too_Small, untouched.
@(require_results)
bidi_visual_order :: proc(levels: []u8, out: []int) -> (count: int, err: Text_Error) {
	if len(levels) > len(out) {
		return len(levels), .Buffer_Too_Small
	}
	for i in 0 ..< len(levels) {
		out[i] = i
	}
	max_level, lowest_odd := 0, 0
	for lev in levels {
		if int(lev) > max_level {
			max_level = int(lev)
		}
		if lev % 2 == 1 && (lowest_odd == 0 || int(lev) < lowest_odd) {
			lowest_odd = int(lev)
		}
	}
	if lowest_odd == 0 {
		return len(levels), nil
	}
	for lvl := max_level; lvl >= lowest_odd; lvl -= 1 {
		i := 0
		for i < len(levels) {
			if int(levels[out[i]]) < lvl {
				i += 1
				continue
			}
			j := i + 1
			for j < len(levels) && int(levels[out[j]]) >= lvl {
				j += 1
			}
			for a, b := i, j - 1; a < b; a, b = a + 1, b - 1 {
				out[a], out[b] = out[b], out[a]
			}
			i = j
		}
	}
	return len(levels), nil
}

// cluster_bidi_from_runes maps per-rune levels onto clusters: a
// cluster takes the level of its first rune whose class is not BN
// (all-BN clusters take their first rune), and the paragraph level
// of its first rune. out_levels/out_para are per cluster.
@(private)
cluster_bidi_from_runes :: proc(
	text: string,
	clusters: []Cluster,
	rune_levels: []u8,
	rune_para: []u8,
	out_levels: []u8,
	out_para: []u8,
) {
	ri := 0
	for c, ci in clusters {
		first_ri := ri
		chosen := rune_levels[ri]
		found := false
		for pos := c.start; pos < c.end; {
			r, size := utf8.decode_rune_in_string(text[pos:])
			if !found && bidi_class(r) != .BN {
				chosen = rune_levels[ri]
				found = true
			}
			ri += 1
			pos += size
		}
		out_levels[ci] = chosen
		if out_para != nil && first_ri < len(rune_para) {
			out_para[ci] = rune_para[first_ri]
		}
	}
}
