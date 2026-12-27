package ono

import "core:mem"
import vmem "core:mem/virtual"

// The DFA of a rule is a table of u16 entries, one row per state and one column per byte class.
// An entry is the next state times the number of classes, so a step is one add and one load.
// State 0 is dead (no match is possible any more) and also the value of every missing move.
// States that accept are numbered last, so the end check is one compare.

// MAX_RULE_DFA is the most DFA states a rule may need, the dead one included.
@(private)
MAX_RULE_DFA :: 1024

// Rule_Dfa is the compiled form of one rule.
@(private)
Rule_Dfa :: struct {
	trans:       []u16, // States times classes entries.
	classes:     [256]u8, // The class of each byte.
	ncls:        u16,
	start:       u16, // Entry value of the first state.
	accept_from: u16, // A final entry at or above this value accepts.
}

// Router_Rule_Def is a rule of a router as registered: its source and its DFA.
@(private)
Router_Rule_Def :: struct {
	src: string,
	dfa: Rule_Dfa,
}

// dfa_match tells whether the n bytes at p are a whole match. The caller proves that trans has
// start, accept_from and every entry inside a table of whole rows, and that classes[b] < ncls.
// The segment is read once from front to back; the time is linear in n.
@(private)
dfa_match :: #force_inline proc "contextless" (trans: [^]u16, classes: [^]u8, start: int, accept_from: int, p: [^]u8, n: int) -> bool {
	s := start
	for i in 0 ..< n {
		s = int(trans[s + int(classes[p[i]])])
		if s == 0 {
			return false
		}
	}
	return s >= accept_from
}

// rule_match runs rule of the compiled tables on the n bytes at p. tables_check proved that the
// start, the accept limit, every entry and every class of the rule are inside its own table.
@(private)
rule_match :: #force_inline proc "contextless" (t: ^Router_Tables, rule: u32, p: [^]u8, n: int) -> bool {
	r := &t.rules[rule]
	return dfa_match(raw_data(t.rule_trans)[r.trans:], raw_data(t.rule_cls)[r.classes:], int(r.start), int(r.accept_from), p, n)
}

// rule_matches runs a compiled rule on text, for the callers that hold the rule itself.
@(private)
rule_matches :: proc "contextless" (d: ^Rule_Dfa, text: string) -> bool {
	return dfa_match(raw_data(d.trans), raw_data(d.classes[:]), int(d.start), int(d.accept_from), raw_data(text), len(text))
}

// split_classes gives every byte a class number so that two bytes with one class are in the same
// sets, and returns how many classes there are. reps gets the first byte of each class.
@(private)
split_classes :: proc(sets: []Byte_Set, classes: ^[256]u8, reps: ^[256]u8) -> int {
	count := 1
	for &set in sets {
		remap: [512]int
		for &x in remap[:2 * count] {
			x = -1
		}
		next := 0
		for b in 0 ..< 256 {
			key := int(classes[b]) * 2
			if set_has(&set, u8(b)) {
				key += 1
			}
			if remap[key] < 0 {
				remap[key] = next
				next += 1
			}
			classes[b] = u8(remap[key])
		}
		count = next
	}
	seen: [256]bool
	for b in 0 ..< 256 {
		if c := classes[b]; !seen[c] {
			seen[c] = true
			reps[c] = u8(b)
		}
	}
	return count
}

// Dfa_Builder holds the sets of NFA states that the DFA states stand for, `words` u64 for each.
@(private)
Dfa_Builder :: struct {
	nfa:   ^Nfa,
	words: int,
	sets:  [dynamic]u64, // State i is sets[i * words:][:words]. State 0 is the empty set: dead.
	trans: [dynamic]int, // States times classes, filled as states are found.
	ncls:  int,
	stack: [dynamic]int,
}

// closure_add adds NFA state s and everything that it reaches without a byte to bits.
@(private)
closure_add :: proc(b: ^Dfa_Builder, bits: []u64, s: int) -> bool {
	if _, err := append(&b.stack, s); err != nil {
		return false
	}
	for len(b.stack) > 0 {
		cur := pop(&b.stack)
		if bits[cur >> 6] & (u64(1) << u64(cur & 63)) != 0 {
			continue
		}
		bits[cur >> 6] |= u64(1) << u64(cur & 63)
		if st := b.nfa.states[cur]; st.kind == .Split {
			if _, err := append(&b.stack, st.out, st.out2); err != nil {
				return false
			}
		}
	}
	return true
}

// dfa_state returns the number of the DFA state for bits, which it adds when it is new, or -1.
@(private)
dfa_state :: proc(b: ^Dfa_Builder, bits: []u64) -> int {
	n := len(b.sets) / b.words
	for i in 0 ..< n {
		if mem.compare(mem.slice_to_bytes(b.sets[i * b.words:][:b.words]), mem.slice_to_bytes(bits)) == 0 {
			return i
		}
	}
	if n >= MAX_RULE_DFA {
		return -1
	}
	if _, err := append(&b.sets, ..bits); err != nil {
		return -1
	}
	for _ in 0 ..< b.ncls {
		if _, err := append(&b.trans, 0); err != nil {
			return -1
		}
	}
	return n
}

// dfa_step fills the moves of state d: for each class, the state that the NFA states of d reach.
@(private)
dfa_step :: proc(b: ^Dfa_Builder, d: int, reps: ^[256]u8, tmp: []u64) -> bool {
	for c in 0 ..< b.ncls {
		for &x in tmp {
			x = 0
		}
		rep := reps[c]
		cur := b.sets[d * b.words:][:b.words]
		for s in 0 ..< len(b.nfa.states) {
			if cur[s >> 6] & (u64(1) << u64(s & 63)) == 0 {
				continue
			}
			st := b.nfa.states[s]
			if st.kind == .Char && set_has(&b.nfa.sets[st.set], rep) && !closure_add(b, tmp, st.out) {
				return false
			}
		}
		target := 0
		for x in tmp {
			if x != 0 {
				target = dfa_state(b, tmp)
				break
			}
		}
		if target < 0 {
			return false
		}
		b.trans[d * b.ncls + c] = target
	}
	return true
}

// rule_compile parses a rule and builds its DFA. The table of the result is allocated in allocator.
@(private)
rule_compile :: proc(src: string, allocator: mem.Allocator) -> (dfa: Rule_Dfa, err: Pattern_Error) {
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != .None {
		return {}, .Out_Of_Memory
	}
	defer vmem.arena_destroy(&arena)
	scratch := vmem.arena_allocator(&arena)

	nfa := rule_parse(src, scratch) or_return
	reps: [256]u8
	ncls := split_classes(nfa.sets[:], &dfa.classes, &reps)
	b := Dfa_Builder{nfa = &nfa, words = (len(nfa.states) + 63) / 64, ncls = ncls}
	b.sets = make([dynamic]u64, 0, 64, scratch)
	b.trans = make([dynamic]int, 0, 64, scratch)
	b.stack = make([dynamic]int, 0, 16, scratch)
	tmp := make([]u64, b.words, scratch)
	_ = dfa_state(&b, tmp) // State 0: dead.
	if !closure_add(&b, tmp, nfa.start) {
		return {}, .Out_Of_Memory
	}
	if dfa_state(&b, tmp) != 1 {
		return {}, .Rule_Too_Complex
	}
	for d := 1; d < len(b.sets) / b.words; d += 1 {
		if !dfa_step(&b, d, &reps, tmp) {
			return {}, .Rule_Too_Complex
		}
	}
	nstates := len(b.sets) / b.words
	if nstates * ncls > int(max(u16)) {
		return {}, .Rule_Too_Complex
	}
	// Renumber: dead, then the states that do not accept, then the ones that do (NFA state 0 is the match).
	renum := make([]int, nstates, scratch)
	next := 1
	for pass in 0 ..< 2 {
		for d in 1 ..< nstates {
			accepts := b.sets[d * b.words] & 1 != 0
			if accepts == (pass == 1) {
				renum[d] = next
				next += 1
				if pass == 1 && dfa.accept_from == 0 {
					dfa.accept_from = u16(renum[d] * ncls)
				}
			}
		}
	}
	if dfa.accept_from == 0 {
		dfa.accept_from = u16(nstates * ncls) // No state accepts, so nothing matches.
	}
	trans, terr := make([]u16, nstates * ncls, allocator)
	if terr != nil {
		return {}, .Out_Of_Memory
	}
	for d in 1 ..< nstates {
		for c in 0 ..< ncls {
			trans[renum[d] * ncls + c] = u16(renum[b.trans[d * ncls + c]] * ncls)
		}
	}
	dfa.trans = trans
	dfa.ncls = u16(ncls)
	dfa.start = u16(renum[1] * ncls)
	return dfa, .None
}
