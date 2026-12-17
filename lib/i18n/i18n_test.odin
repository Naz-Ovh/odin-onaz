// Miniature non-FDM catalog: two invented languages ('aa', 'bb')
// and two keys, packed in the same blob+span layout the generator
// emits for real catalogs. Nothing here depends on any app's texts.
package onaz_i18n

import "core:testing"

// blob layout: codes "aa"+"bb" (0,2), natives "Alpha" (4,5) and
// "Beta" (9,4), texts aa: "hello" (13,5), "red" (18,3); bb: ""
// (21,0), "bleu" (21,4).
mini_blob := "aabbAlphaBetahelloredbleu"
mini_code_offsets := [2]u32{0, 2}
mini_code_lens := [2]u16{2, 2}
mini_native_offsets := [2]u32{4, 9}
mini_native_lens := [2]u16{5, 4}
mini_rtl := [2]bool{false, true}
mini_text_offsets := [4]u32{13, 18, 21, 21}
mini_text_lens := [4]u16{5, 3, 0, 4}

mini_catalog :: proc(default_language: int = 0) -> Catalog {
	return Catalog{
		blob = mini_blob,
		language_count = 2,
		key_count = 2,
		default_language = default_language,
		lang_code_offsets = mini_code_offsets[:],
		lang_code_lens = mini_code_lens[:],
		lang_native_offsets = mini_native_offsets[:],
		lang_native_lens = mini_native_lens[:],
		lang_rtl = mini_rtl[:],
		text_offsets = mini_text_offsets[:],
		text_lens = mini_text_lens[:],
	}
}

@(test)
test_mini_lookup_fallback_and_metadata :: proc(t: ^testing.T) {
	catalog := mini_catalog()
	testing.expect_value(t, get(catalog, 0, 0), "hello")
	testing.expect_value(t, get(catalog, 0, 1), "red")
	testing.expect_value(t, get(catalog, 1, 1), "bleu")
	// bb key 0 is empty: falls back to the default language (aa).
	testing.expect_value(t, get(catalog, 1, 0), "hello")
	testing.expect_value(t, text_at(catalog, 1, 0), "")
	info := lang_info(catalog, 1)
	testing.expect_value(t, info.code, "bb")
	testing.expect_value(t, info.native_name, "Beta")
	testing.expect(t, info.rtl, "bb is rtl in the miniature catalog")
	testing.expect_value(t, lang_info(catalog, 0).code, "aa")
	// A catalog whose default is bb: the empty fallback stays empty.
	testing.expect_value(t, get(mini_catalog(1), 1, 0), "")
	testing.expect_value(t, get(mini_catalog(-1), 1, 0), "hello")
	testing.expect_value(t, get(mini_catalog(2), 1, 0), "hello")
}

@(test)
test_mini_locale_matching :: proc(t: ^testing.T) {
	catalog := mini_catalog()
	cases := [7]struct {
		tag:  string,
		want: int,
		ok:   bool,
	}{
		{"aa", 0, true},
		{"BB", 1, true},
		{"bb-YY", 1, true},
		{"AA_cc", 0, true},
		{"aa.UTF-8", 0, true},
		{"zz", 0, false},
		{"", 0, false},
	}
	for c in cases {
		got, ok := lang_from_code(catalog, c.tag)
		testing.expect_value(t, ok, c.ok)
		testing.expect_value(t, got, c.want)
	}
	idx, found := find_code(catalog, "bB")
	testing.expect(t, found && idx == 1, "find_code is case-insensitive")
	got_default, ok_default := lang_from_code(mini_catalog(1), "zz")
	testing.expect(t, !ok_default && got_default == 1, "miss returns the caller default")
}

@(test)
test_invalid_boundaries_are_safe :: proc(t: ^testing.T) {
	catalog := mini_catalog()
	testing.expect_value(t, get(catalog, -1, 0), "hello") // out of range lang -> default
	testing.expect_value(t, get(catalog, 0, -1), "")
	testing.expect_value(t, get(catalog, 99, 99), "")
	testing.expect_value(t, text_at(catalog, -2, -3), "")
	testing.expect_value(t, lang_info(catalog, -1).code, "")
	testing.expect_value(t, lang_info(catalog, 99).code, "")
	// Empty catalog: every entry point fails safe.
	empty := mini_catalog()
	empty.blob = ""
	empty.language_count = 0
	empty.key_count = 0
	empty.lang_code_offsets = nil
	empty.text_offsets = nil
	testing.expect_value(t, get(empty, 0, 0), "")
	testing.expect_value(t, lang_info(empty, 0).code, "")
	_, found := find_code(empty, "aa")
	testing.expect(t, !found, "empty catalog has no codes")
	// Corrupt spans: offsets past the blob and a span whose
	// start+length would overflow a naive addition.
	bad_offsets := [1]u32{0xffffffff}
	bad_lens := [1]u16{0xffff}
	bad_rtl := [1]bool{true}
	bad := Catalog{
		blob = "x",
		language_count = 1,
		key_count = 1,
		lang_code_offsets = bad_offsets[:],
		lang_code_lens = bad_lens[:],
		lang_native_offsets = bad_offsets[:],
		lang_native_lens = bad_lens[:],
		lang_rtl = bad_rtl[:],
		text_offsets = bad_offsets[:],
		text_lens = bad_lens[:],
	}
	testing.expect_value(t, text_at(bad, 0, 0), "")
	testing.expect_value(t, lang_info(bad, 0).code, "")
	_, blank_match := find_code(bad, "")
	testing.expect(t, !blank_match, "an invalid code span cannot match an empty tag")
	// u32-max spans, metadata and text separately: on a 32-bit
	// target int(u32 max) would wrap negative before any int
	// bounds check, so the wide-domain check must reject both.
	max_offsets := [1]u32{0xffffffff}
	one_offsets := [1]u32{0}
	one_lens := [1]u16{1}
	bad_max_lens := [1]u16{0xffff}
	meta_bad := Catalog{
		blob = "x",
		language_count = 1,
		key_count = 1,
		lang_code_offsets = max_offsets[:],
		lang_code_lens = one_lens[:],
		lang_native_offsets = one_offsets[:],
		lang_native_lens = one_lens[:],
		lang_rtl = bad_rtl[:],
		text_offsets = one_offsets[:],
		text_lens = one_lens[:],
	}
	meta_info := lang_info(meta_bad, 0)
	text_bad := mini_catalog()
	text_bad.text_offsets = max_offsets[:]
	text_bad.text_lens = one_lens[:]
	// Length alone overrunning the blob is rejected wide-domain too.
	len_bad := mini_catalog()
	len_bad.text_lens = bad_max_lens[:]
	// Zero value: Catalog{} is a valid empty catalog everywhere.
	zero := Catalog{}
	testing.expect_value(t, meta_info.code, "")
	testing.expect_value(t, meta_info.native_name, "x")
	testing.expect_value(t, text_at(text_bad, 0, 0), "")
	testing.expect_value(t, get(text_bad, 0, 0), "")
	testing.expect_value(t, text_at(len_bad, 0, 0), "")
	testing.expect_value(t, valid_languages(zero), 0)
	testing.expect_value(t, fallback_index(zero), 0)
	testing.expect_value(t, get(zero, 0, 0), "")
	testing.expect_value(t, text_at(zero, 0, 0), "")
	testing.expect_value(t, lang_info(zero, 0).code, "")
	testing.expect_value(t, detect_os_lang(zero), 0)
	zidx, zfound := find_code(zero, "aa")
	testing.expect(t, !zfound && zidx == 0, "zero catalog has no codes")
	zlidx, zlfound := lang_from_code(zero, "aa")
	testing.expect(t, !zlfound && zlidx == 0, "zero catalog matches nothing")
	// Huge counts over short tables must not overflow the index math.
	huge := mini_catalog()
	huge.language_count = 1 << 30
	huge.key_count = 1 << 30
	testing.expect_value(t, text_at(huge, (1 << 30) - 1, (1 << 30) - 1), "")
	testing.expect_value(t, get(huge, 0, 0), "hello")
	// Out-of-range default: fallback index clamps to 0.
	idx, ok := lang_from_code(mini_catalog(9999), "zz")
	testing.expect(t, !ok && idx == 0, "invalid default clamps to 0")
}
