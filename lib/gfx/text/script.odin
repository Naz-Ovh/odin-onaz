// Portable script itemization data: Text_Script is the subset of
// Unicode Script values this package distinguishes (script_table.odin,
// generated). It is also the value the Linux HarfBuzz backend stores
// in Cluster.script (cast to Script_Id), so script ids are stable
// across backends for the scripts listed here. Scripts outside the
// whitelist resolve to Unknown; backends fall back to their engine
// guessing for those runs.
package text

// Text_Script identifies a script for itemization. Unknown is the
// zero value (script not in the whitelist, or unresolved common
// text). Member order matches the generator whitelist in
// tools/gen_bidi/main.odin; do not reorder without regenerating.
Text_Script :: enum u8 {
	Unknown,
	Latin,
	Arabic,
	Hebrew,
	Bengali,
	Devanagari,
	Cyrillic,
	Greek,
	Armenian,
	Georgian,
	Han,
	Hiragana,
	Katakana,
	Hangul,
	Thai,
	Ethiopic,
	Khmer,
	Lao,
	Myanmar,
	Sinhala,
	Malayalam,
	Telugu,
	Kannada,
	Gujarati,
	Gurmukhi,
	Oriya,
	Tamil,
	Syriac,
	Thaana,
	Nko,
	Adlam,
	Mongolian,
	Tibetan,
	Cherokee,
	Common,
	Inherited,
}

// script_of returns the whitelisted script of r, or Unknown when r
// belongs to a script outside the whitelist. Binary search over the
// generated ranges; unlisted code points are Unknown.
script_of :: proc(r: rune) -> Text_Script {
	lo, hi := 0, len(script_ranges)
	for lo < hi {
		mid := (lo + hi) / 2
		if r < script_ranges[mid].lo {
			hi = mid
		} else if r > script_ranges[mid].hi {
			lo = mid + 1
		} else {
			return script_ranges[mid].script
		}
	}
	return .Unknown
}

// script_tag returns the ISO 15924 four-character tag of s packed as
// a big-endian u32 ('Arab' -> 0x41726162), the form HarfBuzz script
// tags take. Unknown returns 0 (HB_SCRIPT_INVALID / inherit).
script_tag :: proc(s: Text_Script) -> u32 {
	tag := "Zyyy"
	switch s {
	case .Unknown:
		return 0
	case .Latin:
		tag = "Latn"
	case .Arabic:
		tag = "Arab"
	case .Hebrew:
		tag = "Hebr"
	case .Bengali:
		tag = "Beng"
	case .Devanagari:
		tag = "Deva"
	case .Cyrillic:
		tag = "Cyrl"
	case .Greek:
		tag = "Grek"
	case .Armenian:
		tag = "Armn"
	case .Georgian:
		tag = "Geor"
	case .Han:
		tag = "Hani"
	case .Hiragana:
		tag = "Hira"
	case .Katakana:
		tag = "Kana"
	case .Hangul:
		tag = "Hang"
	case .Thai:
		tag = "Thai"
	case .Ethiopic:
		tag = "Ethi"
	case .Khmer:
		tag = "Khmr"
	case .Lao:
		tag = "Laoo"
	case .Myanmar:
		tag = "Mymr"
	case .Sinhala:
		tag = "Sinh"
	case .Malayalam:
		tag = "Mlym"
	case .Telugu:
		tag = "Telu"
	case .Kannada:
		tag = "Knda"
	case .Gujarati:
		tag = "Gujr"
	case .Gurmukhi:
		tag = "Guru"
	case .Oriya:
		tag = "Orya"
	case .Tamil:
		tag = "Taml"
	case .Syriac:
		tag = "Syrc"
	case .Thaana:
		tag = "Thaa"
	case .Nko:
		tag = "Nkoo"
	case .Adlam:
		tag = "Adlm"
	case .Mongolian:
		tag = "Mong"
	case .Tibetan:
		tag = "Tibt"
	case .Cherokee:
		tag = "Cher"
	case .Common:
		tag = "Zyyy"
	case .Inherited:
		tag = "Zinh"
	}
	return u32(tag[0]) << 24 | u32(tag[1]) << 16 | u32(tag[2]) << 8 | u32(tag[3])
}

// is_common_script reports whether s carries no shaping script of
// its own (punctuation, digits, spaces, combining marks), so
// itemization inherits a neighbour's script for it.
is_common_script :: proc(s: Text_Script) -> bool {
	return s == .Unknown || s == .Common || s == .Inherited
}
