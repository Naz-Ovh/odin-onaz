// Checked-in UAX 14 subset tables for portable line breaking.
//
// core:unicode has no Line_Break property, so the ranges core cannot
// answer (ideographs, open/close punctuation) live here as data. All
// other classes are derived in break.odin from core:unicode helpers
// (combining marks, Indic linker/consonant, Hangul jamo/syllables,
// regional indicators, emoji modifiers). The table is small (<1 KB)
// and hand-audited, so no generator script under tools/ is needed;
// if it grows, generate it from Unicode LineBreak.txt instead.
package text

// Break_Range is an inclusive rune range sharing one break class.
Break_Range :: struct {
	lo, hi: rune,
}

// ideographic_ranges covers Han, kana, Hangul-compatible blocks,
// Tangut/Nushu and CJK extensions. Breaks are allowed before and
// after these (pair table in break.odin), never inside a cluster.
@(private)
ideographic_ranges := [23]Break_Range {
	{0x2E80, 0x303E},
	{0x3041, 0x33FF},
	{0x3400, 0x4DBF},
	{0x4E00, 0x9FFF},
	{0xA000, 0xA4CF},
	{0xF900, 0xFAFF},
	{0xFE30, 0xFE6F},
	{0xFF66, 0xFF9F},
	{0xFFE0, 0xFFE6},
	{0x16FE0, 0x16FE4},
	{0x17000, 0x187F7},
	{0x18800, 0x18CD5},
	{0x1B170, 0x1B2FB},
	{0x1F300, 0x1F64F},
	{0x1F680, 0x1F6FF},
	{0x1F900, 0x1F9FF},
	{0x1FA70, 0x1FAFF},
	{0x20000, 0x2A6DF},
	{0x2A700, 0x2B73F},
	{0x2B740, 0x2B81F},
	{0x2B820, 0x2CEAF},
	{0x2CEB0, 0x2EBEF},
	{0x30000, 0x3134F},
}

// open_punct_ranges: no break after these (LB14 subset).
@(private)
open_punct_ranges := [20]Break_Range {
	{'(', '('},
	{'[', '['},
	{'{', '{'},
	{0xFF08, 0xFF08},
	{0xFF3B, 0xFF3B},
	{0xFF5B, 0xFF5B},
	{0xFF62, 0xFF62},
	{0x3008, 0x3008},
	{0x300A, 0x300A},
	{0x300C, 0x300C},
	{0x300E, 0x300E},
	{0x3010, 0x3010},
	{0x3014, 0x3014},
	{0x3016, 0x3016},
	{0x3018, 0x3018},
	{0x301A, 0x301A},
	{0x00AB, 0x00AB},
	{0x2018, 0x2018},
	{0x201C, 0x201C},
	{0x201E, 0x201E},
}

// close_punct_ranges: no break before these (LB12/LB13 subset).
@(private)
close_punct_ranges := [31]Break_Range {
	{')', ')'},
	{']', ']'},
	{'}', '}'},
	{'!', '!'},
	{'?', '?'},
	{'.', '.'},
	{',', ','},
	{';', ';'},
	{':', ':'},
	{0x3001, 0x3003},
	{0x3005, 0x3005},
	{0x3009, 0x3009},
	{0x300B, 0x300B},
	{0x300D, 0x300D},
	{0x300F, 0x300F},
	{0x3011, 0x3011},
	{0x3015, 0x3015},
	{0x3017, 0x3017},
	{0x3019, 0x3019},
	{0x301B, 0x301B},
	{0xFF01, 0xFF01},
	{0xFF09, 0xFF09},
	{0xFF0C, 0xFF0C},
	{0xFF0E, 0xFF0E},
	{0xFF1A, 0xFF1A},
	{0xFF1B, 0xFF1B},
	{0xFF1F, 0xFF1F},
	{0xFF3D, 0xFF3D},
	{0xFF5D, 0xFF5D},
	{0xFF63, 0xFF63},
	{0x00BB, 0x00BB},
}

// in_break_ranges reports whether r falls in any range (linear scan;
// tables are tiny and break_class runs once per cluster edge).
@(private)
in_break_ranges :: proc(ranges: []Break_Range, r: rune) -> bool {
	for range in ranges {
		if range.lo <= r && r <= range.hi {
			return true
		}
	}
	return false
}
