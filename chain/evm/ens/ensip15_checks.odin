package ens

import "base:runtime"

// Per-label ENSIP-15 validity checks over normalized code points:
// fenced placement, script-group determination, non-spacing-mark
// limits and whole-script confusables. All procs return an
// Error_Detail whose code is .None on success; cp_index indexes the
// normalized label (output) except for the NSM checks, where it
// indexes the NFD form of the label text.

@(private)
GROUP_WORDS :: (ENSIP15_GROUP_COUNT + 63) / 64

@(private, require_results)
find_cp_index :: proc(cps: []rune, cp: rune) -> int {
	for c, i in cps {
		if c == cp {
			return i
		}
	}
	return -1
}

@(private)
bits_all :: proc(bits: ^[GROUP_WORDS]u64) {
	for word in 0 ..< GROUP_WORDS {
		bits[word] = ~u64(0)
	}
	if excess := GROUP_WORDS * 64 - ENSIP15_GROUP_COUNT; excess > 0 {
		bits[GROUP_WORDS - 1] &= ~u64(0) >> uint(excess)
	}
}

@(private, require_results)
bits_empty :: proc(bits: ^[GROUP_WORDS]u64) -> bool {
	for word in bits {
		if word != 0 {
			return false
		}
	}
	return true
}

@(private, require_results)
bits_first :: proc(bits: ^[GROUP_WORDS]u64) -> int {
	for word_idx in 0 ..< GROUP_WORDS {
		word := bits[word_idx]
		for bit in 0 ..< 64 {
			if word & (u64(1) << uint(bit)) != 0 {
				return word_idx * 64 + bit
			}
		}
	}
	return -1
}

@(private)
group_bits_of :: proc(cp: rune, bits: ^[GROUP_WORDS]u64) {
	for word in 0 ..< GROUP_WORDS {
		bits[word] = 0
	}
	for group_idx in 0 ..< ENSIP15_GROUP_COUNT {
		if group_has_cp(group_idx, cp) {
			bits[group_idx / 64] |= u64(1) << uint(group_idx % 64)
		}
	}
}

@(private, require_results)
group_count_of :: proc(cp: rune) -> int {
	count := 0
	for group_idx in 0 ..< ENSIP15_GROUP_COUNT {
		if group_has_cp(group_idx, cp) {
			count += 1
		}
	}
	return count
}

@(private, require_results)
is_fenced_cp :: proc(cp: rune) -> bool {
	for fenced in ENSIP15_FENCED {
		if fenced == cp {
			return true
		}
	}
	return false
}

// check_fenced enforces the ENSIP-15 fenced-character placement
// rules (apostrophe, fraction slash, middle dot may not lead, trail,
// or touch another fenced character).
@(private, require_results)
check_fenced :: proc(cps: []rune) -> Error_Detail {
	if len(cps) == 0 {
		return Error_Detail{code = .None, cp_index = -1}
	}
	if is_fenced_cp(cps[0]) {
		return Error_Detail{code = .Fenced_Leading, cp_index = 0, cp = cps[0]}
	}
	last_end := -1
	for i in 1 ..< len(cps) {
		if is_fenced_cp(cps[i]) {
			if last_end == i {
				return Error_Detail{code = .Fenced_Adjacent, cp_index = i, cp = cps[i]}
			}
			last_end = i + 1
		}
	}
	if last_end == len(cps) {
		return Error_Detail{code = .Fenced_Trailing, cp_index = len(cps) - 1, cp = cps[len(cps) - 1]}
	}
	return Error_Detail{code = .None, cp_index = -1}
}

// determine_group finds the first ENSIP-15 script group containing
// every unique text code point of the label.
@(private, require_results)
determine_group :: proc(chars: []rune, output: []rune, allocator: runtime.Allocator) -> (int, Error_Detail) {
	unique := make([dynamic]rune, 0, len(chars), allocator)
	defer delete(unique)
	for cp in chars {
		seen := false
		for existing in unique {
			if existing == cp {
				seen = true
				break
			}
		}
		if !seen {
			if _, aerr := append(&unique, cp); aerr != nil {
				return -1, Error_Detail{code = .Alloc_Failed, cp_index = -1}
			}
		}
	}
	candidates: [GROUP_WORDS]u64
	bits_all(&candidates)
	cp_bits: [GROUP_WORDS]u64
	for cp in unique {
		group_bits_of(cp, &cp_bits)
		next: [GROUP_WORDS]u64
		for word in 0 ..< GROUP_WORDS {
			next[word] = candidates[word] & cp_bits[word]
		}
		if bits_empty(&next) {
			pos := find_cp_index(output, cp)
			if bits_empty(&cp_bits) {
				return -1, Error_Detail{code = .Disallowed_Character, cp_index = pos, cp = cp}
			}
			return -1, Error_Detail{code = .Mixed_Script, cp_index = pos, cp = cp}
		}
		candidates = next
	}
	return bits_first(&candidates), Error_Detail{code = .None, cp_index = -1}
}

// check_nsm enforces the ENSIP-15 non-spacing-mark rules on the NFD
// form of the label text: no repeated NSM within a run, and no run
// longer than ENSIP15_NSM_MAX.
@(private, require_results)
check_nsm :: proc(chars: []rune, allocator: runtime.Allocator) -> Error_Detail {
	decomposed, err := nfd_runes(chars, allocator)
	if err != .None {
		return Error_Detail{code = err, cp_index = -1}
	}
	defer delete(decomposed, allocator)
	i := 1
	for i < len(decomposed) {
		if !is_nsm_cp(decomposed[i]) {
			i += 1
			continue
		}
		j := i + 1
		for j < len(decomposed) && is_nsm_cp(decomposed[j]) {
			for k in i ..< j {
				if decomposed[k] == decomposed[j] {
					return Error_Detail{code = .Duplicate_NSM, cp_index = j, cp = decomposed[j]}
				}
			}
			j += 1
		}
		if j - i > ENSIP15_NSM_MAX {
			return Error_Detail{code = .Excessive_NSM, cp_index = i, cp = decomposed[i]}
		}
		// The reference loop increments past the starter at j.
		i = j + 1
	}
	return Error_Detail{code = .None, cp_index = -1}
}

// check_group verifies every text code point belongs to the
// determined group and, for groups without a combining-mark
// whitelist, applies the NSM rules.
@(private, require_results)
check_group :: proc(group_idx: int, chars: []rune, output: []rune, allocator: runtime.Allocator) -> Error_Detail {
	for cp in chars {
		if !group_has_cp(group_idx, cp) {
			return Error_Detail{code = .Mixed_Script, cp_index = find_cp_index(output, cp), cp = cp}
		}
	}
	if group_idx >= 0 && ENSIP15_GROUP_CHECK_NSM[group_idx] {
		return check_nsm(chars, allocator)
	}
	return Error_Detail{code = .None, cp_index = -1}
}

// whole_complement computes the set of groups that could form the
// whole-script look-alike of cp through its whole entry: every group
// appearing in the entry except the connected component of cp.
@(private, require_results)
whole_complement :: proc(cp: rune, whole_idx: int, allocator: runtime.Allocator, out: ^[GROUP_WORDS]u64) -> Error {
	members := whole_members(whole_idx)
	for word in 0 ..< GROUP_WORDS {
		out[word] = 0
	}
	if len(members) == 0 {
		return .None
	}
	member_bits := make([][GROUP_WORDS]u64, len(members), allocator)
	defer delete(member_bits, allocator)
	self := -1
	for member, i in members {
		group_bits_of(member, &member_bits[i])
		for word in 0 ..< GROUP_WORDS {
			out[word] |= member_bits[i][word]
		}
		if member == cp {
			self = i
		}
	}
	if self < 0 {
		return .None
	}
	included := make([]bool, len(members), allocator)
	defer delete(included, allocator)
	included[self] = true
	changed := true
	for changed {
		changed = false
		for i in 0 ..< len(members) {
			if included[i] {
				continue
			}
			for j in 0 ..< len(members) {
				if !included[j] {
					continue
				}
				shared_group := false
				for word in 0 ..< GROUP_WORDS {
					if member_bits[i][word] & member_bits[j][word] != 0 {
						shared_group = true
						break
					}
				}
				if shared_group {
					included[i] = true
					changed = true
					break
				}
			}
		}
	}
	for i in 0 ..< len(members) {
		if included[i] {
			for word in 0 ..< GROUP_WORDS {
				out[word] &= ~member_bits[i][word]
			}
		}
	}
	return .None
}

// check_whole enforces the ENSIP-15 whole-script confusable rule: a
// label is rejected when every character could belong to one other
// script through the confusable entries, unless some character is
// unique to a single group and not confusable.
@(private, require_results)
check_whole :: proc(chars: []rune, output: []rune, allocator: runtime.Allocator) -> Error_Detail {
	unique := make([dynamic]rune, 0, len(chars), allocator)
	defer delete(unique)
	for cp in chars {
		seen := false
		for existing in unique {
			if existing == cp {
				seen = true
				break
			}
		}
		if !seen {
			if _, aerr := append(&unique, cp); aerr != nil {
				return Error_Detail{code = .Alloc_Failed, cp_index = -1}
			}
		}
	}
	shared := make([dynamic]rune, 0, len(unique), allocator)
	defer delete(shared)
	maker: [GROUP_WORDS]u64
	maker_exists := false
	first_confused: rune
	first_pos := -1
	complement: [GROUP_WORDS]u64
	for cp in unique {
		whole_idx, is_confused := whole_of_confused(cp)
		if !is_confused {
			if group_count_of(cp) == 1 {
				return Error_Detail{code = .None, cp_index = -1}
			}
			if _, aerr := append(&shared, cp); aerr != nil {
				return Error_Detail{code = .Alloc_Failed, cp_index = -1}
			}
			continue
		}
		if first_pos < 0 {
			first_confused = cp
			first_pos = find_cp_index(output, cp)
		}
		if err := whole_complement(cp, whole_idx, allocator, &complement); err != .None {
			return Error_Detail{code = err, cp_index = -1}
		}
		if !maker_exists {
			maker = complement
			maker_exists = true
		} else {
			for word in 0 ..< GROUP_WORDS {
				maker[word] &= complement[word]
			}
		}
		if bits_empty(&maker) {
			return Error_Detail{code = .None, cp_index = -1}
		}
	}
	if maker_exists {
		for group_idx in 0 ..< ENSIP15_GROUP_COUNT {
			if maker[group_idx / 64] & (u64(1) << uint(group_idx % 64)) == 0 {
				continue
			}
			all_shared := true
			for cp in shared {
				if !group_has_cp(group_idx, cp) {
					all_shared = false
					break
				}
			}
			if all_shared {
				return Error_Detail{code = .Whole_Script_Confusable, cp_index = first_pos, cp = first_confused}
			}
		}
	}
	return Error_Detail{code = .None, cp_index = -1}
}
