package ens

// Low-level ENSIP-15 building blocks over the generated tables:
// code point classification, emoji longest-match, script-group
// membership and literal tokenization of one label. The high-level
// normalize/beautify procs in ensip15.odin are composed from these.

// Script_Group is one ENSIP-15 script group: a primary set, a
// secondary set (shared characters such as ASCII), whether the
// non-spacing-mark rules apply, and whether the group is restricted.
Script_Group :: struct {
	name:       string,
	primary:    []u32,
	secondary:  []u32,
	check_nsm:  bool,
	restricted: bool,
}

// Token_Kind classifies one token of a label.
Token_Kind :: enum {
	Valid,
	Mapped,
	Ignored,
	Emoji,
	Disallowed,
}

// Token is one token of tokenize_label. cps borrows the caller's input
// for Valid/Disallowed tokens and the generated tables for Mapped
// (replacement code points) and Emoji (the canonical emoji sequence)
// tokens; it is empty for Ignored tokens.
Token :: struct {
	kind:        Token_Kind,
	input_start: int,
	input_len:   int,
	cps:         []rune,
}

@(private, require_results)
in_ranges :: proc(ranges: []u32, cp: rune) -> bool {
	if cp < 0 {
		return false
	}
	target := u32(cp)
	lo := 0
	hi := len(ranges) / 2
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if target < ranges[mid * 2] {
			hi = mid
		} else if target > ranges[mid * 2 + 1] {
			lo = mid + 1
		} else {
			return true
		}
	}
	return false
}

// is_valid_cp reports whether cp is tokenized as itself by ENSIP-15
// (in some script group, or in the canonical decomposition closure of
// a group member).
@(require_results)
is_valid_cp :: proc(cp: rune) -> bool {
	return in_ranges(ENSIP15_VALID_RANGES[:], cp)
}

// is_ignored_cp reports whether cp is silently dropped by ENSIP-15.
@(require_results)
is_ignored_cp :: proc(cp: rune) -> bool {
	return in_ranges(ENSIP15_IGNORED_RANGES[:], cp)
}

// is_combining_mark reports whether cp is a Unicode combining mark
// (General_Category=Mark) in the ENSIP-15 cm set.
@(require_results)
is_combining_mark :: proc(cp: rune) -> bool {
	return in_ranges(ENSIP15_CM_RANGES[:], cp)
}

// is_nsm_cp reports whether cp is a non-spacing mark in the ENSIP-15
// nsm set used by the NSM placement rules.
@(require_results)
is_nsm_cp :: proc(cp: rune) -> bool {
	return in_ranges(ENSIP15_NSM_RANGES[:], cp)
}

// mapped_cps returns the ENSIP-15 replacement sequence for cp, which
// borrows the generated table pool, or false when cp is not mapped.
@(require_results)
mapped_cps :: proc(cp: rune) -> ([]rune, bool) {
	srcs := ENSIP15_MAPPED_SRC[:]
	lo := 0
	hi := len(srcs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if cp < srcs[mid] {
			hi = mid
		} else if cp > srcs[mid] {
			lo = mid + 1
		} else {
			start := int(ENSIP15_MAPPED_OFF[mid])
			end := int(ENSIP15_MAPPED_OFF[mid + 1])
			return ENSIP15_MAPPED_POOL[start:end], true
		}
	}
	return nil, false
}

// script_group_count returns the number of ENSIP-15 script groups.
@(require_results)
script_group_count :: proc() -> int {
	return len(ENSIP15_GROUP_NAME)
}

@(private, require_results)
group_set_ranges :: proc(set_idx: int) -> []u32 {
	start := int(ENSIP15_GROUP_SET_OFF[set_idx])
	end := int(ENSIP15_GROUP_SET_OFF[set_idx + 1])
	return ENSIP15_GROUP_SET_POOL[start:end]
}

// script_group returns the ENSIP-15 script group at idx (spec order)
// as a value whose slices borrow the generated tables.
@(require_results)
script_group :: proc(idx: int) -> (Script_Group, bool) {
	if idx < 0 || idx >= len(ENSIP15_GROUP_NAME) {
		return Script_Group{}, false
	}
	return Script_Group{
		name = ENSIP15_GROUP_NAME[idx],
		primary = group_set_ranges(int(ENSIP15_GROUP_PRIMARY_SET[idx])),
		secondary = group_set_ranges(int(ENSIP15_GROUP_SECONDARY_SET[idx])),
		check_nsm = ENSIP15_GROUP_CHECK_NSM[idx],
		restricted = ENSIP15_GROUP_RESTRICTED[idx],
	}, true
}

// group_has_cp reports whether cp is in group group_idx (primary or
// secondary). Out-of-range indexes return false.
@(require_results)
group_has_cp :: proc(group_idx: int, cp: rune) -> bool {
	if group_idx < 0 || group_idx >= len(ENSIP15_GROUP_NAME) {
		return false
	}
	primary := group_set_ranges(int(ENSIP15_GROUP_PRIMARY_SET[group_idx]))
	secondary := group_set_ranges(int(ENSIP15_GROUP_SECONDARY_SET[group_idx]))
	return in_ranges(primary, cp) || in_ranges(secondary, cp)
}

// group_index_of returns the first group (in spec order) containing
// cp, or -1 when no group contains it.
@(require_results)
group_index_of :: proc(cp: rune) -> int {
	for group_idx in 0 ..< len(ENSIP15_GROUP_NAME) {
		if group_has_cp(group_idx, cp) {
			return group_idx
		}
	}
	return -1
}

// whole_of_confused returns the whole-script-confusable entry index
// for a confused code point, or false when cp is not a confused
// member of any whole.
@(require_results)
whole_of_confused :: proc(cp: rune) -> (int, bool) {
	confused := ENSIP15_WHOLE_CONFUSED[:]
	lo := 0
	hi := len(confused)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if cp < confused[mid] {
			hi = mid
		} else if cp > confused[mid] {
			lo = mid + 1
		} else {
			return int(ENSIP15_WHOLE_CONFUSED_WHOLE[mid]), true
		}
	}
	return 0, false
}

// whole_members returns every code point (valid and confused) of a
// whole-script-confusable entry, borrowing the generated pool.
@(require_results)
whole_members :: proc(whole_idx: int) -> []rune {
	if whole_idx < 0 || whole_idx + 1 >= len(ENSIP15_WHOLE_OFF) {
		return nil
	}
	start := int(ENSIP15_WHOLE_OFF[whole_idx])
	end := int(ENSIP15_WHOLE_OFF[whole_idx + 1])
	return ENSIP15_WHOLE_POOL[start:end]
}

// emoji_canonical returns the canonical (fully-qualified) emoji
// sequence at canon_idx, borrowing the generated pool.
@(require_results)
emoji_canonical :: proc(canon_idx: int) -> []rune {
	if canon_idx < 0 || canon_idx + 1 >= len(ENSIP15_EMOJI_CANON_OFF) {
		return nil
	}
	start := int(ENSIP15_EMOJI_CANON_OFF[canon_idx])
	end := int(ENSIP15_EMOJI_CANON_OFF[canon_idx + 1])
	return ENSIP15_EMOJI_CANON_POOL[start:end]
}

// consume_emoji returns the length in code points of the longest
// emoji sequence starting cps, and that sequence's canonical form.
// Emoji matching expands FE0F-optional variants of the spec
// sequences, so a FE0F may be present or omitted wherever the
// canonical sequence has one. ok is false when no emoji matches.
@(require_results)
consume_emoji :: proc(cps: []rune) -> (consumed: int, canonical: []rune, ok: bool) {
	node := 0
	best_len := 0
	best_canon := -1
	for i in 0 ..< len(cps) {
		child := emoji_child(node, cps[i])
		if child < 0 {
			break
		}
		node = child
		if term := ENSIP15_EMOJI_NODE_TERM[node]; term >= 0 {
			best_len = i + 1
			best_canon = int(term)
		}
	}
	if best_len == 0 {
		return 0, nil, false
	}
	return best_len, emoji_canonical(best_canon), true
}

@(private, require_results)
emoji_child :: proc(node: int, cp: rune) -> int {
	lo := int(ENSIP15_EMOJI_NODE_FIRST[node])
	hi := int(ENSIP15_EMOJI_NODE_FIRST[node + 1])
	for lo < hi {
		mid := lo + (hi - lo) / 2
		edge := ENSIP15_EMOJI_EDGE_CP[mid]
		if cp < edge {
			hi = mid
		} else if cp > edge {
			lo = mid + 1
		} else {
			return int(ENSIP15_EMOJI_EDGE_CHILD[mid])
		}
	}
	return -1
}

// tokenize_label splits one label's code points into ENSIP-15 tokens:
// the longest emoji match at each position wins, then valid, mapped
// and ignored code points, and anything else is a Disallowed token.
// The returned slice is owned by the caller (delete it with
// allocator); Token.cps slices borrow cps or the generated tables.
@(require_results)
tokenize_label :: proc(cps: []rune, allocator := context.allocator) -> ([]Token, Error) {
	tokens := make([dynamic]Token, 0, len(cps), allocator)
	i := 0
	for i < len(cps) {
		if consumed, canonical, is_emoji := consume_emoji(cps[i:]); is_emoji {
			_, aerr := append(&tokens, Token{kind = .Emoji, input_start = i, input_len = consumed, cps = canonical})
			if aerr != nil {
				delete(tokens)
				return nil, .Alloc_Failed
			}
			i += consumed
			continue
		}
		cp := cps[i]
		mapped, is_mapped := mapped_cps(cp)
		kind: Token_Kind
		token_cps: []rune
		switch {
		case is_valid_cp(cp):
			kind = .Valid
			token_cps = cps[i:i + 1]
		case is_mapped:
			kind = .Mapped
			token_cps = mapped
		case is_ignored_cp(cp):
			kind = .Ignored
		case:
			kind = .Disallowed
			token_cps = cps[i:i + 1]
		}
		_, aerr := append(&tokens, Token{kind = kind, input_start = i, input_len = 1, cps = token_cps})
		if aerr != nil {
			delete(tokens)
			return nil, .Alloc_Failed
		}
		i += 1
	}
	return tokens[:], .None
}
