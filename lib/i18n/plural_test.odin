// CLDR plural category tables (boundary counts 0,1,2,3,5,11,21,
// 22,101 per language), code-form handling, and get_plural over
// the optional plural tables. Expectations are the CLDR 48
// cardinal integer rules (supplemental/plurals.xml).
package onaz_i18n

import "core:strings"
import "core:testing"

// append_test_span interns one text of the packed test catalog.
append_test_span :: proc(b: ^strings.Builder, blob_len: ^int, s: string, offs: ^[dynamic]u32, lens: ^[dynamic]u16) {
	append(offs, u32(blob_len^))
	append(lens, u16(len(s)))
	_, _ = strings.write_string(b, s)
	blob_len^ += len(s)
}

// packed_test_catalog builds a Catalog in the generated layout
// (codes, natives, plain texts and optional plural forms packed
// into one blob) on the temp allocator. plain is language-major
// (len == len(codes)*key_count) or nil for all-empty texts;
// plural is language*key*PLURAL_CATEGORY_COUNT, or nil when the
// catalog has no plural tables. Native names reuse the codes.
packed_test_catalog :: proc(codes: []string, key_count: int, plain: []string, plural: []string, default_language: int = 0) -> Catalog {
	b := strings.builder_make(context.temp_allocator)
	blob_len := 0
	code_offs := make([dynamic]u32, context.temp_allocator)
	code_lens := make([dynamic]u16, context.temp_allocator)
	native_offs := make([dynamic]u32, context.temp_allocator)
	native_lens := make([dynamic]u16, context.temp_allocator)
	text_offs := make([dynamic]u32, context.temp_allocator)
	text_lens := make([dynamic]u16, context.temp_allocator)
	for code in codes {
		append_test_span(&b, &blob_len, code, &code_offs, &code_lens)
		append_test_span(&b, &blob_len, code, &native_offs, &native_lens)
	}
	for i in 0 ..< len(codes) * key_count {
		text := "" if plain == nil else plain[i]
		append_test_span(&b, &blob_len, text, &text_offs, &text_lens)
	}
	plural_offs := make([dynamic]u32, context.temp_allocator)
	plural_lens := make([dynamic]u16, context.temp_allocator)
	if plural != nil {
		for text in plural {
			append_test_span(&b, &blob_len, text, &plural_offs, &plural_lens)
		}
	}
	return Catalog{
		blob = strings.to_string(b),
		language_count = len(codes),
		key_count = key_count,
		default_language = default_language,
		lang_code_offsets = code_offs[:],
		lang_code_lens = code_lens[:],
		lang_native_offsets = native_offs[:],
		lang_native_lens = native_lens[:],
		lang_rtl = make([]bool, len(codes), context.temp_allocator),
		text_offsets = text_offs[:],
		text_lens = text_lens[:],
		plural_text_offsets = plural_offs[:],
		plural_text_lens = plural_lens[:],
	}
}

Plural_Row :: struct {
	code: string,
	want: [9]Plural_Category,
}

@(test)
test_plural_boundary_table :: proc(t: ^testing.T) {
	O :: Plural_Category.Other
	numbers := [9]i64{0, 1, 2, 3, 5, 11, 21, 22, 101}
	rows := [42]Plural_Row{
		{"en", {O, .One, O, O, O, O, O, O, O}},
		{"de", {O, .One, O, O, O, O, O, O, O}},
		{"es", {O, .One, O, O, O, O, O, O, O}},
		{"it", {O, .One, O, O, O, O, O, O, O}},
		{"fr", {.One, .One, O, O, O, O, O, O, O}},
		{"pt", {.One, .One, O, O, O, O, O, O, O}},
		{"pt-BR", {.One, .One, O, O, O, O, O, O, O}},
		{"pt-PT", {O, .One, O, O, O, O, O, O, O}},
		{"ar", {.Zero, .One, .Two, .Few, .Few, .Many, .Many, .Many, O}},
		{"ru", {.Many, .One, .Few, .Few, .Many, .Many, .One, .Few, .One}},
		{"pl", {.Many, .One, .Few, .Few, .Many, .Many, .Many, .Few, .Many}},
		{"cs", {O, .One, .Few, .Few, O, O, O, O, O}},
		{"sk", {O, .One, .Few, .Few, O, O, O, O, O}},
		{"ro", {.Few, .One, .Few, .Few, .Few, .Few, O, O, .Few}},
		{"he", {O, .One, .Two, O, O, O, O, O, O}},
		{"bs", {O, .One, .Few, .Few, O, O, .One, .Few, .One}},
		{"sr", {O, .One, .Few, .Few, O, O, .One, .Few, .One}},
		{"bn", {.One, .One, O, O, O, O, O, O, O}},
		{"fa", {.One, .One, O, O, O, O, O, O, O}},
		{"hi", {.One, .One, O, O, O, O, O, O, O}},
		{"vi", {.One, .One, O, O, O, O, O, O, O}},
		{"bg", {O, .One, O, O, O, O, O, O, O}},
		{"el", {O, .One, O, O, O, O, O, O, O}},
		{"hu", {O, .One, O, O, O, O, O, O, O}},
		{"ka", {O, .One, O, O, O, O, O, O, O}},
		{"mn", {O, .One, O, O, O, O, O, O, O}},
		{"nb", {O, .One, O, O, O, O, O, O, O}},
		{"nl", {O, .One, O, O, O, O, O, O, O}},
		{"nl-BE", {O, .One, O, O, O, O, O, O, O}},
		{"sv", {O, .One, O, O, O, O, O, O, O}},
		{"tr", {O, .One, O, O, O, O, O, O, O}},
		{"da", {O, .One, O, O, O, O, O, O, O}},
		{"et", {O, .One, O, O, O, O, O, O, O}},
		{"fi", {O, .One, O, O, O, O, O, O, O}},
		{"id", {O, O, O, O, O, O, O, O, O}},
		{"ja", {O, O, O, O, O, O, O, O, O}},
		{"ko", {O, O, O, O, O, O, O, O, O}},
		{"ms", {O, O, O, O, O, O, O, O, O}},
		{"th", {O, O, O, O, O, O, O, O, O}},
		{"zh-CN", {O, O, O, O, O, O, O, O, O}},
		{"zh-TW", {O, O, O, O, O, O, O, O, O}},
		{"xx", {O, O, O, O, O, O, O, O, O}},
	}
	for row in rows {
		for want, i in row.want {
			got := plural_category_for_code(row.code, numbers[i])
			testing.expectf(t, got == want, "%s n=%d: got %s want %s", row.code, numbers[i], plural_category_name(got), plural_category_name(want))
		}
	}
}

@(test)
test_plural_millions_signs_and_code_forms :: proc(t: ^testing.T) {
	cases := [14]struct {
		code: string,
		n:    i64,
		want: Plural_Category,
	}{
		{"fr", 1_000_000, .Many},
		{"es", 2_000_000, .Many},
		{"it", 1_000_000, .Many},
		{"pt", 1_000_000, .Many},
		{"pt-PT", 1_000_000, .Many},
		{"pt-PT", 0, .Other},
		{"en", 1_000_000, .Other},
		{"fr", 1_000_001, .Other},
		{"en", -1, .One},
		{"ar", -2, .Two},
		{"ru", -21, .One},
		{"RU_ru", 22, .Few},
		{"en.UTF-8", 1, .One},
		{"zh_Hant", 1, .Other},
	}
	for c in cases {
		got := plural_category_for_code(c.code, c.n)
		testing.expectf(t, got == c.want, "%s n=%d: got %s want %s", c.code, c.n, plural_category_name(got), plural_category_name(c.want))
	}
	// The i64 minimum must not overflow the magnitude.
	testing.expect_value(t, plural_category_for_code("en", i64(-9223372036854775807 - 1)), Plural_Category.Other)
	testing.expect_value(t, plural_category_for_code("en", 0), Plural_Category.Other)
	// Category keywords round-trip; unknown names miss to other.
	names := [6]string{"other", "zero", "one", "two", "few", "many"}
	for name in names {
		cat, ok := plural_category_from_name(name)
		testing.expect(t, ok, "known category name parses")
		testing.expect_value(t, plural_category_name(cat), name)
	}
	bogus, bogus_ok := plural_category_from_name("bogus")
	testing.expect(t, !bogus_ok && bogus == .Other, "unknown category name")
}

@(test)
test_plural_category_through_catalog :: proc(t: ^testing.T) {
	catalog := packed_test_catalog({"en", "ar", "ru"}, 1, nil, nil)
	testing.expect_value(t, plural_category(catalog, 0, 1), Plural_Category.One)
	testing.expect_value(t, plural_category(catalog, 0, 2), Plural_Category.Other)
	testing.expect_value(t, plural_category(catalog, 1, 2), Plural_Category.Two)
	testing.expect_value(t, plural_category(catalog, 2, 21), Plural_Category.One)
	// Out-of-range language judges by the fallback language (en).
	testing.expect_value(t, plural_category(catalog, 99, 1), Plural_Category.One)
	testing.expect_value(t, plural_category(catalog, 99, 2), Plural_Category.Other)
	testing.expect_value(t, plural_category(Catalog{}, 0, 1), Plural_Category.Other)
}

@(test)
test_get_plural_forms_and_fallbacks :: proc(t: ^testing.T) {
	// Slot order is int(Plural_Category): other, zero, one, two,
	// few, many. en fills only other/one; ar fills all six.
	plural := []string{
		"en-other", "", "en-one", "", "", "",
		"ar-other", "ar-zero", "ar-one", "ar-two", "ar-few", "ar-many",
	}
	catalog := packed_test_catalog({"en", "ar"}, 1, {"{n} files", "{n} files ar"}, plural)
	testing.expect_value(t, get_plural(catalog, 0, 0, 1), "en-one")
	testing.expect_value(t, get_plural(catalog, 0, 0, 5), "en-other")
	// en has no zero form: the other form of the same language.
	testing.expect_value(t, get_plural(catalog, 0, 0, 0), "en-other")
	testing.expect_value(t, get_plural(catalog, 1, 0, 0), "ar-zero")
	testing.expect_value(t, get_plural(catalog, 1, 0, 2), "ar-two")
	testing.expect_value(t, get_plural(catalog, 1, 0, 3), "ar-few")
	testing.expect_value(t, get_plural(catalog, 1, 0, 11), "ar-many")
	testing.expect_value(t, get_plural(catalog, 1, 0, 100), "ar-other")
	testing.expect_value(t, get_plural(catalog, 1, 0, 101), "ar-other")
	// Present-but-empty plural tables fall back to the plain chain.
	empty_plural := make([]string, 3 * PLURAL_CATEGORY_COUNT, context.temp_allocator)
	chain_catalog := packed_test_catalog({"en", "pt", "pt-BR"}, 1, {"en-file", "pt-file", ""}, empty_plural)
	testing.expect_value(t, get_plural(chain_catalog, 2, 0, 1), "pt-file")
	testing.expect_value(t, get_plural(chain_catalog, 2, 0, 5), "pt-file")
	// No plural tables at all: exactly get.
	testing.expect_value(t, get_plural(mini_catalog(), 0, 0, 5), "hello")
	testing.expect_value(t, get_plural(mini_catalog(), 1, 1, 1), "bleu")
	// Truncated plural tables fail safe to the plain text.
	truncated := packed_test_catalog({"en", "ar"}, 1, {"{n} files", "{n} files ar"}, plural)
	truncated.plural_text_offsets = truncated.plural_text_offsets[:3]
	testing.expect_value(t, get_plural(truncated, 1, 0, 2), "{n} files ar")
	testing.expect_value(t, plural_text_at(truncated, 1, 0, .Two), "")
}
