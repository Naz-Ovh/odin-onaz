// Low-level Unicode normalisation building blocks: combining classes,
// decomposition, primary composition, and the two-level table lookups over
// the generated UCD tables. Hangul syllables and Jamo composition are
// computed algorithmically and are never stored in the tables.
package unicode_norm

// Hangul constant names and values from UAX #15 / Unicode chapter 3.
HANGUL_SBASE :: 0xAC00
HANGUL_SCOUNT :: 11172
HANGUL_LBASE :: 0x1100
HANGUL_VBASE :: 0x1161
HANGUL_TBASE :: 0x11A7
HANGUL_LCOUNT :: 19
HANGUL_VCOUNT :: 21
HANGUL_TCOUNT :: 28
HANGUL_NCOUNT :: 588

@(private)
CODE_POINT_LIMIT :: 0x110000

@(private, require_results)
valid_code_point :: proc(r: rune) -> bool {
	return r >= 0 && r < rune(CODE_POINT_LIMIT)
}

@(private, require_results)
lookup_u8 :: proc(top: []u16, pages: []u8, cp: u32) -> u8 {
	page := int(top[cp >> 8])
	return pages[page * PAGE_SIZE + int(cp & 0xFF)]
}

@(private, require_results)
lookup_u16 :: proc(top: []u16, pages: []u16, cp: u32) -> u16 {
	page := int(top[cp >> 8])
	return pages[page * PAGE_SIZE + int(cp & 0xFF)]
}

@(private, require_results)
decomposition_entry :: proc(r: rune) -> (raw: u32, found: bool) {
	if !valid_code_point(r) {
		return 0, false
	}
	entry := lookup_u16(DECOMP_TOP[:], DECOMP_PAGES[:], u32(r))
	if entry == 0 {
		return 0, false
	}
	return DECOMP_ENTRIES[int(entry) - 1], true
}

// combining_class returns the canonical combining class (0..254) of r, or 0
// for unassigned code points and values outside the Unicode scalar range.
@(require_results)
combining_class :: proc(r: rune) -> u8 {
	if r < 0x80 || !valid_code_point(r) {
		return 0
	}
	return lookup_u8(CCC_TOP[:], CCC_PAGES[:], u32(r))
}

@(private, require_results)
push_rune :: proc(buf: []rune, pos: ^int, r: rune) -> bool {
	if pos^ >= len(buf) {
		return false
	}
	buf[pos^] = r
	pos^ += 1
	return true
}

@(private)
decompose_rune_into :: proc(r: rune, compat: bool, buf: []rune, pos: ^int) {
	if pos^ >= len(buf) {
		return
	}
	if valid_code_point(r) {
		if r >= HANGUL_SBASE && r < HANGUL_SBASE + HANGUL_SCOUNT {
			index := int(r - HANGUL_SBASE)
			lead := rune(HANGUL_LBASE + index / HANGUL_NCOUNT)
			vowel := rune(HANGUL_VBASE + (index % HANGUL_NCOUNT) / HANGUL_TCOUNT)
			trail := HANGUL_TBASE + index % HANGUL_TCOUNT
			if !push_rune(buf, pos, lead) || !push_rune(buf, pos, vowel) {
				return
			}
			if trail != HANGUL_TBASE {
				_ = push_rune(buf, pos, rune(trail))
			}
			return
		}
		raw, found := decomposition_entry(r)
		if found {
			compat_only := raw & (u32(1) << 24) != 0
			if compat || !compat_only {
				offset := int(raw & 0xFFFF)
				length := int((raw >> 16) & 0x1F)
				for i in 0 ..< length {
					child := rune(DECOMP_POOL[offset + i])
					decompose_rune_into(child, compat, buf, pos)
					if pos^ >= len(buf) {
						return
					}
				}
				return
			}
		}
	}
	_ = push_rune(buf, pos, r)
}

// decompose_rune writes the full recursive decomposition of r into buf and
// returns the number of runes written. compat selects NFKD/NFKC rather than
// NFD/NFC decomposition, and Hangul syllables are decomposed algorithmically.
// buf should hold at least MAX_DECOMPOSITION_RUNES runes; a shorter buffer
// truncates the result and returns len(buf).
@(require_results)
decompose_rune :: proc(r: rune, compat: bool, buf: []rune) -> int {
	if len(buf) == 0 {
		return 0
	}
	pos := 0
	decompose_rune_into(r, compat, buf, &pos)
	return pos
}

// compose_pair returns the primary composite of a starter a and character b,
// including algorithmic Hangul L+V and LV+T composition, or (0, false) when
// the pair does not compose. Full composition exclusions are already applied
// in the generated table.
@(require_results)
compose_pair :: proc(a, b: rune) -> (rune, bool) {
	if !valid_code_point(a) || !valid_code_point(b) {
		return 0, false
	}
	if a >= HANGUL_LBASE && a < HANGUL_LBASE + HANGUL_LCOUNT &&
	   b >= HANGUL_VBASE && b < HANGUL_VBASE + HANGUL_VCOUNT {
		lead := int(a - HANGUL_LBASE)
		vowel := int(b - HANGUL_VBASE)
		return rune(HANGUL_SBASE + (lead * HANGUL_VCOUNT + vowel) * HANGUL_TCOUNT), true
	}
	if a >= HANGUL_SBASE && a < HANGUL_SBASE + HANGUL_SCOUNT &&
	   int(a - HANGUL_SBASE) % HANGUL_TCOUNT == 0 &&
	   b > HANGUL_TBASE && b < HANGUL_TBASE + HANGUL_TCOUNT {
		return rune(a + (b - HANGUL_TBASE)), true
	}

	a32 := u32(a)
	b32 := u32(b)
	lo := 0
	hi := len(COMPOSE_FIRST) - 1
	for lo <= hi {
		mid := lo + (hi - lo) / 2
		first := COMPOSE_FIRST[mid]
		second := COMPOSE_SECOND[mid]
		if a32 < first || (a32 == first && b32 < second) {
			hi = mid - 1
		} else if a32 > first || (a32 == first && b32 > second) {
			lo = mid + 1
		} else {
			return rune(COMPOSE_RESULT[mid]), true
		}
	}
	return 0, false
}

@(private, require_results)
quick_check_flags :: proc(r: rune) -> u8 {
	if !valid_code_point(r) {
		return 0
	}
	return lookup_u8(QC_TOP[:], QC_PAGES[:], u32(r))
}
