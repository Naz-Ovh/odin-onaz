// CLDR cardinal plural categories for integer counts, plus the
// optional plural-form lookup over a Catalog (see Catalog).
//
// Rules are the CLDR cardinal rules restricted to integers
// (v = 0, no compact forms): the decimal-only categories collapse
// onto the integer outcomes, e.g. Czech/Slovak "many" never fires
// for integers and Russian/Polish "other" is unreachable. The
// groups below are the CLDR 48 groups (supplemental/plurals.xml)
// for every language FDM ships plus bn, grouped by their shared
// integer rule; an unknown code follows the CLDR root rule
// (other for everything). Signs are ignored: the magnitude
// decides, as in ICU. Allocation-free.
package onaz_i18n

// Plural_Category is a CLDR plural category. Other is first so a
// zero Plural_Category is the universal fallback form, matching
// the valid-zero-value rule. PLURAL_CATEGORY_COUNT entries per
// (language, key) in the optional plural tables are indexed by
// int(category), in this declaration order.
Plural_Category :: enum {
	Other,
	Zero,
	One,
	Two,
	Few,
	Many,
}

PLURAL_CATEGORY_COUNT :: 6

// plural_category_name returns the CLDR keyword of a category.
plural_category_name :: proc "contextless" (category: Plural_Category) -> string {
	switch category {
	case .Other:
		return "other"
	case .Zero:
		return "zero"
	case .One:
		return "one"
	case .Two:
		return "two"
	case .Few:
		return "few"
	case .Many:
		return "many"
	}
	return "other"
}

// plural_category_from_name parses a CLDR keyword. Unknown names
// return (.Other, false).
@(require_results)
plural_category_from_name :: proc "contextless" (name: string) -> (Plural_Category, bool) {
	switch name {
	case "other":
		return .Other, true
	case "zero":
		return .Zero, true
	case "one":
		return .One, true
	case "two":
		return .Two, true
	case "few":
		return .Few, true
	case "many":
		return .Many, true
	}
	return .Other, false
}

// plural_magnitude is |n| as u64, safe for the i64 minimum.
plural_magnitude :: proc "contextless" (n: i64) -> u64 {
	if n >= 0 {
		return u64(n)
	}
	return u64(-(n + 1)) + 1
}

plural_arabic :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag == 0 {
		return .Zero
	}
	if mag == 1 {
		return .One
	}
	if mag == 2 {
		return .Two
	}
	rest := mag % 100
	if rest >= 3 && rest <= 10 {
		return .Few
	}
	if rest >= 11 && rest <= 99 {
		return .Many
	}
	return .Other
}

// plural_slavic_few reports the shared ru/pl/bs/sr "few" test.
plural_slavic_few :: proc "contextless" (mag: u64) -> bool {
	rest100 := mag % 100
	return mag % 10 >= 2 && mag % 10 <= 4 && (rest100 < 12 || rest100 > 14)
}

plural_ru :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag % 10 == 1 && mag % 100 != 11 {
		return .One
	}
	if plural_slavic_few(mag) {
		return .Few
	}
	rest100 := mag % 100
	if mag % 10 == 0 || (mag % 10 >= 5 && mag % 10 <= 9) || (rest100 >= 11 && rest100 <= 14) {
		return .Many
	}
	return .Other
}

plural_pl :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag == 1 {
		return .One
	}
	if plural_slavic_few(mag) {
		return .Few
	}
	rest100 := mag % 100
	if (mag % 10 <= 1) || (mag % 10 >= 5 && mag % 10 <= 9) || (rest100 >= 12 && rest100 <= 14) {
		return .Many
	}
	return .Other
}

plural_bs_sr :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag % 10 == 1 && mag % 100 != 11 {
		return .One
	}
	if plural_slavic_few(mag) {
		return .Few
	}
	return .Other
}

plural_cs_sk :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag == 1 {
		return .One
	}
	if mag >= 2 && mag <= 4 {
		return .Few
	}
	return .Other
}

plural_ro :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag == 1 {
		return .One
	}
	rest100 := mag % 100
	if mag == 0 || (rest100 >= 1 && rest100 <= 19) {
		return .Few
	}
	return .Other
}

plural_he :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag == 1 {
		return .One
	}
	if mag == 2 {
		return .Two
	}
	return .Other
}

// plural_millions is the es/it/pt-PT rule: one for 1, many for
// exact multiples of a million, other otherwise.
plural_millions :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag == 1 {
		return .One
	}
	if mag != 0 && mag % 1_000_000 == 0 {
		return .Many
	}
	return .Other
}

// plural_fr_pt is the fr/pt rule: one for 0 and 1, then millions.
plural_fr_pt :: proc "contextless" (mag: u64) -> Plural_Category {
	if mag <= 1 {
		return .One
	}
	if mag % 1_000_000 == 0 {
		return .Many
	}
	return .Other
}

// plural_category_for_code returns the CLDR category of integer n
// for a language code ('ar', 'pt-BR', 'zh-CN', ...). Only the
// primary subtag selects the rules, except pt-PT, which CLDR
// separates from generic pt. Case and '-'/'_' are ignored, and a
// '.UTF-8'/'@variant' suffix is dropped, like the locale helpers.
plural_category_for_code :: proc(code: string, n: i64) -> Plural_Category {
	mag := plural_magnitude(n)
	trimmed := trim_tag_suffix(code)
	if code_equal(trimmed, "pt-PT") {
		return plural_millions(mag)
	}
	primary := primary_subtag(trimmed)
	switch {
	case code_equal(primary, "ar"):
		return plural_arabic(mag)
	case code_equal(primary, "ru") || code_equal(primary, "uk"):
		return plural_ru(mag)
	case code_equal(primary, "pl"):
		return plural_pl(mag)
	case code_equal(primary, "bs") || code_equal(primary, "sr") || code_equal(primary, "hr") || code_equal(primary, "sh"):
		return plural_bs_sr(mag)
	case code_equal(primary, "cs") || code_equal(primary, "sk"):
		return plural_cs_sk(mag)
	case code_equal(primary, "ro") || code_equal(primary, "mo"):
		return plural_ro(mag)
	case code_equal(primary, "he") || code_equal(primary, "iw"):
		return plural_he(mag)
	case code_equal(primary, "fr") || code_equal(primary, "pt"):
		return plural_fr_pt(mag)
	case code_equal(primary, "es") || code_equal(primary, "it"):
		return plural_millions(mag)
	case code_equal(primary, "bn") || code_equal(primary, "fa") || code_equal(primary, "hi") || code_equal(primary, "vi"):
		if mag <= 1 {
			return .One
		}
		return .Other
	case code_equal(primary, "id") || code_equal(primary, "in") || code_equal(primary, "ja") || code_equal(primary, "ko") || code_equal(primary, "ms") || code_equal(primary, "th") || code_equal(primary, "zh") || code_equal(primary, "yue"):
		return .Other
	case is_one_only_language(primary):
		if mag == 1 {
			return .One
		}
		return .Other
	}
	return .Other
}

// is_one_only_language reports the shipped languages whose only
// non-other integer category is "one" exactly at n = 1 (the CLDR
// n = 1 / i = 1 groups). no/nn resolve to nb, as in the FDM
// binding's locale rules.
is_one_only_language :: proc(primary: string) -> bool {
	names := [17]string{"en", "de", "et", "fi", "nl", "sv", "da", "nb", "no", "nn", "bg", "el", "hu", "ka", "mn", "tr", "ur"}
	for name in names {
		if code_equal(primary, name) {
			return true
		}
	}
	return false
}

// plural_category returns the category of n in the language the
// catalog holds at lang (its fallback language when lang is out
// of range, other when the catalog is empty).
plural_category :: proc(catalog: Catalog, lang: int, n: i64) -> Plural_Category {
	idx := lang
	if idx < 0 || idx >= valid_languages(catalog) {
		idx = fallback_index(catalog)
	}
	return plural_category_for_code(lang_info(catalog, idx).code, n)
}

// plural_text_at returns the plural form of (lang, key) for one
// category, or "" when the plural tables do not cover it. The
// index is proved to fit before it is formed, like text_at: with
// forms = complete groups in the tables, lang*key_count+key must
// be < forms, checked as lang <= (forms-1-key)/key_count so a
// corrupt catalog cannot overflow the multiply.
plural_text_at :: proc(catalog: Catalog, lang: int, key: int, category: Plural_Category) -> string {
	if catalog.key_count <= 0 || lang < 0 || key < 0 {
		return ""
	}
	if lang >= catalog.language_count || key >= catalog.key_count {
		return ""
	}
	limit := min(len(catalog.plural_text_offsets), len(catalog.plural_text_lens))
	forms := limit / PLURAL_CATEGORY_COUNT
	if forms == 0 || key >= forms {
		return ""
	}
	if lang > (forms - 1 - key) / catalog.key_count {
		return ""
	}
	idx := (lang * catalog.key_count + key) * PLURAL_CATEGORY_COUNT + int(category)
	return blob_slice(
		catalog.blob,
		catalog.plural_text_offsets[idx],
		catalog.plural_text_lens[idx],
	)
}

// get_plural returns the plural form of key in lang for count n:
// the category form of the requested language's chain entries in
// order (each entry judged by its own language's rules), then
// that entry's other form, then the plain chain text. A catalog
// without plural tables behaves exactly like get.
get_plural :: proc(catalog: Catalog, lang: int, key: int, n: i64) -> string {
	chain := chain_for_lang(catalog, lang)
	if len(catalog.plural_text_offsets) > 0 && len(catalog.plural_text_lens) > 0 {
		for i in 0 ..< chain.count {
			entry := chain.entries[i]
			category := plural_category(catalog, entry, n)
			text := plural_text_at(catalog, entry, key, category)
			if len(text) > 0 {
				return text
			}
			if category != .Other {
				other := plural_text_at(catalog, entry, key, .Other)
				if len(other) > 0 {
					return other
				}
			}
		}
	}
	return get_in_chain(catalog, chain, key)
}
