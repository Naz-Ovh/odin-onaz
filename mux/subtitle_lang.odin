// Language tags (BCP 47: en, en-US, pt-BR, zh-Hans, YouTube's iw) to
// the three-letter ISO 639-2 codes the containers store: MP4 mdhd
// takes the terminology form (deu), Matroska Language the
// bibliographic form (ger); they differ for twenty languages.
// Tables are generated from crates/fdm-subs/src/lang.rs (184 + 20 + 4
// entries, kept sorted for binary search) — edit there first in Rust
// parity terms, then regenerate this file.

package mux

// subs_lang_t_table is ISO 639-1 to ISO 639-2/T, sorted by code.
subs_lang_t_table :: proc() -> [184][2]string {
	return [184][2]string{
		{"aa", "aar"}, {"ab", "abk"}, {"ae", "ave"}, {"af", "afr"},
		{"ak", "aka"}, {"am", "amh"}, {"an", "arg"}, {"ar", "ara"},
		{"as", "asm"}, {"av", "ava"}, {"ay", "aym"}, {"az", "aze"},
		{"ba", "bak"}, {"be", "bel"}, {"bg", "bul"}, {"bh", "bih"},
		{"bi", "bis"}, {"bm", "bam"}, {"bn", "ben"}, {"bo", "bod"},
		{"br", "bre"}, {"bs", "bos"}, {"ca", "cat"}, {"ce", "che"},
		{"ch", "cha"}, {"co", "cos"}, {"cr", "cre"}, {"cs", "ces"},
		{"cu", "chu"}, {"cv", "chv"}, {"cy", "cym"}, {"da", "dan"},
		{"de", "deu"}, {"dv", "div"}, {"dz", "dzo"}, {"ee", "ewe"},
		{"el", "ell"}, {"en", "eng"}, {"eo", "epo"}, {"es", "spa"},
		{"et", "est"}, {"eu", "eus"}, {"fa", "fas"}, {"ff", "ful"},
		{"fi", "fin"}, {"fj", "fij"}, {"fo", "fao"}, {"fr", "fra"},
		{"fy", "fry"}, {"ga", "gle"}, {"gd", "gla"}, {"gl", "glg"},
		{"gn", "grn"}, {"gu", "guj"}, {"gv", "glv"}, {"ha", "hau"},
		{"he", "heb"}, {"hi", "hin"}, {"ho", "hmo"}, {"hr", "hrv"},
		{"ht", "hat"}, {"hu", "hun"}, {"hy", "hye"}, {"hz", "her"},
		{"ia", "ina"}, {"id", "ind"}, {"ie", "ile"}, {"ig", "ibo"},
		{"ii", "iii"}, {"ik", "ipk"}, {"io", "ido"}, {"is", "isl"},
		{"it", "ita"}, {"iu", "iku"}, {"ja", "jpn"}, {"jv", "jav"},
		{"ka", "kat"}, {"kg", "kon"}, {"ki", "kik"}, {"kj", "kua"},
		{"kk", "kaz"}, {"kl", "kal"}, {"km", "khm"}, {"kn", "kan"},
		{"ko", "kor"}, {"kr", "kau"}, {"ks", "kas"}, {"ku", "kur"},
		{"kv", "kom"}, {"kw", "cor"}, {"ky", "kir"}, {"la", "lat"},
		{"lb", "ltz"}, {"lg", "lug"}, {"li", "lim"}, {"ln", "lin"},
		{"lo", "lao"}, {"lt", "lit"}, {"lu", "lub"}, {"lv", "lav"},
		{"mg", "mlg"}, {"mh", "mah"}, {"mi", "mri"}, {"mk", "mkd"},
		{"ml", "mal"}, {"mn", "mon"}, {"mr", "mar"}, {"ms", "msa"},
		{"mt", "mlt"}, {"my", "mya"}, {"na", "nau"}, {"nb", "nob"},
		{"nd", "nde"}, {"ne", "nep"}, {"ng", "ndo"}, {"nl", "nld"},
		{"nn", "nno"}, {"no", "nor"}, {"nr", "nbl"}, {"nv", "nav"},
		{"ny", "nya"}, {"oc", "oci"}, {"oj", "oji"}, {"om", "orm"},
		{"or", "ori"}, {"os", "oss"}, {"pa", "pan"}, {"pi", "pli"},
		{"pl", "pol"}, {"ps", "pus"}, {"pt", "por"}, {"qu", "que"},
		{"rm", "roh"}, {"rn", "run"}, {"ro", "ron"}, {"ru", "rus"},
		{"rw", "kin"}, {"sa", "san"}, {"sc", "srd"}, {"sd", "snd"},
		{"se", "sme"}, {"sg", "sag"}, {"si", "sin"}, {"sk", "slk"},
		{"sl", "slv"}, {"sm", "smo"}, {"sn", "sna"}, {"so", "som"},
		{"sq", "sqi"}, {"sr", "srp"}, {"ss", "ssw"}, {"st", "sot"},
		{"su", "sun"}, {"sv", "swe"}, {"sw", "swa"}, {"ta", "tam"},
		{"te", "tel"}, {"tg", "tgk"}, {"th", "tha"}, {"ti", "tir"},
		{"tk", "tuk"}, {"tl", "tgl"}, {"tn", "tsn"}, {"to", "ton"},
		{"tr", "tur"}, {"ts", "tso"}, {"tt", "tat"}, {"tw", "twi"},
		{"ty", "tah"}, {"ug", "uig"}, {"uk", "ukr"}, {"ur", "urd"},
		{"uz", "uzb"}, {"ve", "ven"}, {"vi", "vie"}, {"vo", "vol"},
		{"wa", "wln"}, {"wo", "wol"}, {"xh", "xho"}, {"yi", "yid"},
		{"yo", "yor"}, {"za", "zha"}, {"zh", "zho"}, {"zu", "zul"},
	}
}

// subs_lang_b_table is ISO 639-2/T to /B where they differ.
subs_lang_b_table :: proc() -> [20][2]string {
	return [20][2]string{
		{"bod", "tib"}, {"ces", "cze"}, {"cym", "wel"}, {"deu", "ger"},
		{"ell", "gre"}, {"eus", "baq"}, {"fas", "per"}, {"fra", "fre"},
		{"hye", "arm"}, {"isl", "ice"}, {"kat", "geo"}, {"mkd", "mac"},
		{"mri", "mao"}, {"msa", "may"}, {"mya", "bur"}, {"nld", "dut"},
		{"ron", "rum"}, {"slk", "slo"}, {"sqi", "alb"}, {"zho", "chi"},
	}
}

// subs_lang_old_table is two-letter codes that were renamed.
subs_lang_old_table :: proc() -> [4][2]string {
	return [4][2]string{
		{"in", "id"}, {"iw", "he"}, {"ji", "yi"}, {"jw", "jv"},
	}
}

// subs_iso639_2t returns the terminology code for a BCP 47 tag
// (en-US -> eng, de -> deu), und when unknown; an unknown three-letter
// lowercase code is kept. The result is an owned string.
subs_iso639_2t :: proc(tag: string, allocator := context.allocator) -> (code: string, err: Error) {
	lowered_copy := subs_primary_subtag(tag)
	effective := lowered_copy
	old_table := subs_lang_old_table()
	for old_entry in old_table {
		if old_entry[0] == effective {
			effective = old_entry[1]
		}
	}
	known: string
	if len(effective) == 2 {
		table := subs_lang_t_table()
		lo := 0
		hi := len(table)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			if table[mid][0] < effective {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if lo < len(table) && table[lo][0] == effective {
			known = table[lo][1]
		}
	} else if len(effective) == 3 {
		b_table := subs_lang_b_table()
		for b_entry in b_table {
			if b_entry[1] == effective {
				known = b_entry[0]
			}
		}
	}
	result_text: string
	result_err: Error
	if len(known) > 0 {
		result_text, result_err = strings_clone_view(known, allocator)
	} else if len(effective) == 3 && subs_is_ascii_lower(effective) {
		result_text, result_err = strings_clone_view(effective, allocator)
	} else {
		result_text, result_err = strings_clone_view("und", allocator)
	}
	if len(lowered_copy) > 0 {
		delete(lowered_copy, allocator)
	}
	return result_text, result_err
}

// subs_iso639_2b returns the bibliographic code Matroska stores
// (de -> ger). The result is an owned string.
subs_iso639_2b :: proc(tag: string, allocator := context.allocator) -> (code: string, err: Error) {
	term_code, terr := subs_iso639_2t(tag, allocator)
	if terr != nil {
		return "", terr
	}
	defer if len(term_code) > 0 {
		delete(term_code, allocator)
	}
	b_table := subs_lang_b_table()
	for b_entry in b_table {
		if b_entry[0] == term_code {
			return strings_clone_view(b_entry[1], allocator)
		}
	}
	return strings_clone_view(term_code, allocator)
}

subs_primary_subtag :: proc(tag: string) -> string {
	end := len(tag)
	for i in 0 ..< len(tag) {
		if tag[i] == '-' || tag[i] == '_' {
			end = i
			break
		}
	}
	lowered, lerr := strings_to_lower_copy(tag[:end])
	if lerr != nil {
		return ""
	}
	return lowered
}

strings_to_lower_copy :: proc(text: string, allocator := context.allocator) -> (lowered: string, err: Error) {
	out_values, aerr := make([]byte, len(text), allocator)
	if aerr != nil {
		return "", aerr
	}
	for i in 0 ..< len(text) {
		c := text[i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		out_values[i] = c
	}
	return string(out_values), nil
}

subs_is_ascii_lower :: proc(text: string) -> bool {
	for i in 0 ..< len(text) {
		if text[i] < 'a' || text[i] > 'z' {
			return false
		}
	}
	return len(text) > 0
}

// subs_packed_language packs the ISO 639-2/T code into 15 bits for
// MP4 mdhd (five bits per letter above '`') using 0x60 offsets.
subs_packed_language :: proc(tag: string, allocator := context.allocator) -> (packed: u16, err: Error) {
	code_text, cerr := subs_iso639_2t(tag, allocator)
	if cerr != nil {
		return 0, cerr
	}
	defer if len(code_text) > 0 {
		delete(code_text, allocator)
	}
	packed_value: u16 = 0
	for i in 0 ..< len(code_text) {
		letter := code_text[i]
		subtracted: u16 = 0
		if letter > 0x60 {
			subtracted = u16(letter - 0x60)
		}
		packed_value = (packed_value << 5) | (subtracted & 0x1f)
	}
	return packed_value, nil
}
