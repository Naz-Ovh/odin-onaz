// Portable UAX 14 subset: break classes and pair rules.
//
// This is deliberately not full UAX 14. It covers Latin words and
// spaces, Bengali/Indic conjuncts (never break before a linker or
// spacing mark, never after a linker before a consonant), CJK
// ideographs (break between them), Hangul syllables (break between
// syllables, never inside a jamo sequence), regional-indicator pairs
// and emoji clusters (never break before Extend/ZWJ/modifiers).
// Clusters always win: no rule here may break inside a cluster, and
// the paragraph scanner only ever breaks between clusters.
package text

import "core:unicode"
import "core:unicode/utf8"

// Break_Class is the subset of UAX 14 line-break classes this package
// distinguishes. Other is both the default and the zero value.
Break_Class :: enum u8 {
	Other,
	Mandatory_Break,
	Space,
	No_Break_Glue,
	Extend,
	ZWJ,
	Ideographic,
	Hangul,
	Open_Punct,
	Close_Punct,
	Break_After,
	Regional_Indicator,
	Numeric,
}

// break_pair_bits[prev] has bit (1 << cur) set when a soft break is
// allowed between prev and cur classes. Defaults are deny: only the
// rows below grant breaks (after spaces, after break-after marks,
// around ideographs/Hangul, after closing punctuation). Scanner
// specials in can_break_between_clusters override Extend/ZWJ/Hangul
// jamo/Indic-linker and regional-indicator parity cases.
@(private)
break_pair_bits := [13]u16 {
	// Other: break before ideographs/Hangul only.
	1 << u16(Break_Class.Ideographic) | 1 << u16(Break_Class.Hangul),
	// Mandatory_Break: scanner handles hard breaks, never soft pairs.
	0,
	// Space: break after spaces before most content.
	1 << u16(Break_Class.Other) | 1 << u16(Break_Class.Ideographic) |
	1 << u16(Break_Class.Hangul) | 1 << u16(Break_Class.Open_Punct) |
	1 << u16(Break_Class.Numeric) | 1 << u16(Break_Class.Regional_Indicator) |
	1 << u16(Break_Class.Break_After),
	// No_Break_Glue: never.
	0,
	// Extend: break after a combining sequence before ideographs.
	1 << u16(Break_Class.Ideographic) | 1 << u16(Break_Class.Hangul),
	// ZWJ: never (emoji sequences stay whole).
	0,
	// Ideographic: break after, before letters/numbers/open punct.
	1 << u16(Break_Class.Other) | 1 << u16(Break_Class.Ideographic) |
	1 << u16(Break_Class.Hangul) | 1 << u16(Break_Class.Numeric) |
	1 << u16(Break_Class.Open_Punct) | 1 << u16(Break_Class.Regional_Indicator) |
	1 << u16(Break_Class.Break_After),
	// Hangul: same as Ideographic between syllables.
	1 << u16(Break_Class.Other) | 1 << u16(Break_Class.Ideographic) |
	1 << u16(Break_Class.Hangul) | 1 << u16(Break_Class.Numeric) |
	1 << u16(Break_Class.Open_Punct) | 1 << u16(Break_Class.Regional_Indicator) |
	1 << u16(Break_Class.Break_After),
	// Open_Punct: never break after.
	0,
	// Close_Punct: break after closing punctuation.
	1 << u16(Break_Class.Other) | 1 << u16(Break_Class.Ideographic) |
	1 << u16(Break_Class.Hangul) | 1 << u16(Break_Class.Numeric) |
	1 << u16(Break_Class.Open_Punct) | 1 << u16(Break_Class.Regional_Indicator) |
	1 << u16(Break_Class.Break_After),
	// Break_After: break after hyphen, ZWSP, slash, soft hyphen.
	1 << u16(Break_Class.Other) | 1 << u16(Break_Class.Ideographic) |
	1 << u16(Break_Class.Hangul) | 1 << u16(Break_Class.Numeric) |
	1 << u16(Break_Class.Open_Punct) | 1 << u16(Break_Class.Regional_Indicator),
	// Regional_Indicator: parity handled by the scanner; after a
	// pair, breaks follow the Ideographic row for other classes.
	1 << u16(Break_Class.Other) | 1 << u16(Break_Class.Ideographic) |
	1 << u16(Break_Class.Hangul) | 1 << u16(Break_Class.Numeric) |
	1 << u16(Break_Class.Open_Punct) | 1 << u16(Break_Class.Break_After),
	// Numeric: break after a number before ideographs only.
	1 << u16(Break_Class.Ideographic) | 1 << u16(Break_Class.Hangul) |
	1 << u16(Break_Class.Break_After),
}

// break_class maps one rune to its subset class. core:unicode answers
// the mark/Hangul/Indic/emoji questions; break_table.odin covers the
// ideograph and punctuation ranges core has no property for.
break_class :: proc(r: rune) -> Break_Class {
	switch r {
	case '\n', '\r', 0x2028, 0x2029:
		return .Mandatory_Break
	case '\t':
		return .Space
	case 0x200D:
		return .ZWJ
	case 0x200B, 0x00AD, '-', '/':
		return .Break_After
	case 0x00A0, 0x2007, 0x202F, 0x2060, 0xFEFF:
		return .No_Break_Glue
	case ' ', 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005,
	     0x2006, 0x2008, 0x2009, 0x200A, 0x205F, 0x3000:
		return .Space
	case 0x200C:
		return .Extend
	}
	if unicode.is_prepended_concatenation_mark(r) {
		return .No_Break_Glue
	}
	if unicode.is_grapheme_extend(r) ||
	   unicode.is_spacing_mark(r) ||
	   unicode.is_nonspacing_mark(r) ||
	   unicode.is_enclosing_mark(r) ||
	   unicode.is_emoji_modifier(r) ||
	   unicode.is_indic_conjunct_break_linker(r) ||
	   unicode.is_indic_conjunct_break_extend(r) {
		return .Extend
	}
	if unicode.is_regional_indicator(r) {
		return .Regional_Indicator
	}
	if unicode.is_hangul_syllable_lv(r) ||
	   unicode.is_hangul_syllable_lvt(r) ||
	   unicode.is_hangul_syllable_leading(r) ||
	   unicode.is_hangul_syllable_vowel(r) ||
	   unicode.is_hangul_syllable_trailing(r) {
		return .Hangul
	}
	if unicode.is_emoji_extended_pictographic(r) ||
	   in_break_ranges(ideographic_ranges[:], r) {
		return .Ideographic
	}
	if in_break_ranges(open_punct_ranges[:], r) {
		return .Open_Punct
	}
	if in_break_ranges(close_punct_ranges[:], r) {
		return .Close_Punct
	}
	if unicode.is_decimal(r) {
		return .Numeric
	}
	return .Other
}

@(private)
break_pair :: proc(prev, cur: Break_Class) -> bool {
	return break_pair_bits[int(prev)] & (1 << u16(cur)) != 0
}

@(private)
is_hangul_jamo :: proc(r: rune) -> bool {
	return unicode.is_hangul_syllable_leading(r) ||
		unicode.is_hangul_syllable_vowel(r) ||
		unicode.is_hangul_syllable_trailing(r)
}

// can_break_between_clusters reports a soft break opportunity between
// clusters i and i+1, using the last rune of i and first rune of
// i+1 plus scanner-level sequence rules the pair table cannot state.
@(private)
can_break_between_clusters :: proc(text: string, clusters: []Cluster, i: int) -> bool {
	prev_c := clusters[i]
	cur_c := clusters[i + 1]
	prev_r, _ := utf8.decode_last_rune_in_string(text[prev_c.start:prev_c.end])
	cur_r, _ := utf8.decode_rune_in_string(text[cur_c.start:cur_c.end])
	pc := break_class(prev_r)
	cc := break_class(cur_r)
	if cc == .Extend || cc == .ZWJ || pc == .ZWJ {
		return false
	}
	if pc == .No_Break_Glue || cc == .No_Break_Glue {
		return false
	}
	if unicode.is_indic_conjunct_break_linker(prev_r) &&
	   unicode.is_indic_conjunct_break_consonant(cur_r) {
		return false
	}
	if is_hangul_jamo(prev_r) || is_hangul_jamo(cur_r) {
		return false
	}
	if pc == .Regional_Indicator && cc == .Regional_Indicator {
		// Break only between pairs: odd RI run ending at prev_r
		// means cur_r completes a pair and must not split.
		count := 0
		for j := i; j >= 0; j -= 1 {
			s := text[clusters[j].start:clusters[j].end]
			all_ri := true
			for pos := len(s); pos > 0; {
				r, size := utf8.decode_last_rune_in_string(s[:pos])
				if !unicode.is_regional_indicator(r) {
					all_ri = false
					break
				}
				count += 1
				pos -= size
			}
			if !all_ri {
				break
			}
		}
		return count % 2 == 0
	}
	return break_pair(pc, cc)
}

// cluster_is_space reports every rune of the cluster is Space class
// (tabs included; mandatory breaks are not spaces).
@(private)
cluster_is_space :: proc(text: string, c: Cluster) -> bool {
	s := text[c.start:c.end]
	for len(s) > 0 {
		r, size := utf8.decode_rune_in_string(s)
		if break_class(r) != .Space {
			return false
		}
		s = s[size:]
	}
	return len(text[c.start:c.end]) > 0
}

// cluster_is_hard_break reports every rune is a mandatory break, so
// a CRLF grapheme cluster counts as one hard break.
@(private)
cluster_is_hard_break :: proc(text: string, c: Cluster) -> bool {
	s := text[c.start:c.end]
	if len(s) == 0 {
		return false
	}
	for len(s) > 0 {
		r, size := utf8.decode_rune_in_string(s)
		if break_class(r) != .Mandatory_Break {
			return false
		}
		s = s[size:]
	}
	return true
}
