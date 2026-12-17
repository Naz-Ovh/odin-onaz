// Reusable build-time i18n runtime: the caller supplies the catalog
// tables (one flat string blob plus offset/length tables, typically
// generated at build time) and this package resolves texts, language
// metadata and locale tags against it. No language, key or text is
// built in, and no particular locale is assumed to exist: every
// lookup is bounded by the caller's tables and returns "" (or the
// configured default language) for anything out of range, short or
// overflowing. All lookups are allocation-free slices of the blob.
package onaz_i18n

import "core:os"

// Catalog is the caller-supplied table set. The slice fields must
// have one entry per language (code/native/rtl) or per
// language*key (text offsets/lens, language-major); short tables
// fail safe (empty text, no match) instead of reading past them.
// default_language is the fallback index used by get and by failed
// locale matches; an out-of-range default falls back to index 0.
Catalog :: struct {
	blob:             string,
	language_count:   int,
	key_count:        int,
	default_language: int,
	lang_code_offsets:   []u32,
	lang_code_lens:      []u16,
	lang_native_offsets: []u32,
	lang_native_lens:    []u16,
	lang_rtl:         []bool,
	text_offsets:     []u32,
	text_lens:        []u16,
	// Optional plural-form tables, one entry per
	// language*key*PLURAL_CATEGORY_COUNT in Plural_Category order
	// (other, zero, one, two, few, many), language-major then key
	// then category. Nil/empty (the zero value) disables plural
	// forms: get_plural then behaves exactly like get. Short tables
	// fail safe per entry, like the plain text tables.
	plural_text_offsets: []u32,
	plural_text_lens:    []u16,
}

// Lang_Info describes one language of a catalog.
Lang_Info :: struct {
	code:        string,
	native_name: string,
	rtl:         bool,
}

// valid_languages is the number of languages every per-language
// table actually covers (never negative).
valid_languages :: proc(catalog: Catalog) -> int {
	n := catalog.language_count
	n = min(n, len(catalog.lang_code_offsets))
	n = min(n, len(catalog.lang_code_lens))
	n = min(n, len(catalog.lang_native_offsets))
	n = min(n, len(catalog.lang_native_lens))
	n = min(n, len(catalog.lang_rtl))
	if n < 0 {
		return 0
	}
	return n
}

// fallback_index is the configured default when it names a real
// language of the catalog, else 0.
fallback_index :: proc(catalog: Catalog) -> int {
	if catalog.default_language >= 0 && catalog.default_language < valid_languages(catalog) {
		return catalog.default_language
	}
	return 0
}

// blob_slice slices the blob, or "" when [start, start+length) is
// not wholly inside it. The span is checked in the wide (u64)
// domain against the blob length before either value is narrowed
// to int, so a u32 offset near u32 max cannot wrap negative on a
// 32-bit target (where int is 32 bits) and slip past the bounds.
blob_slice :: proc(blob: string, start: u32, length: u16) -> string {
	start64 := u64(start)
	blob_len := u64(len(blob))
	if start64 > blob_len || u64(length) > blob_len - start64 {
		return ""
	}
	// Narrowing is safe here: start and length are each within the
	// blob length, which already fits in int.
	return blob[int(start):int(start) + int(length)]
}

// text_at returns the text of key in lang, or "" when the indices
// or the entry are out of range. The index is formed only after
// proving lang*key_count+key fits inside the caller's tables
// (lang <= (limit-1-key)/key_count), so a corrupt catalog with
// huge counts cannot overflow the multiply.
text_at :: proc(catalog: Catalog, lang: int, key: int) -> string {
	if catalog.key_count <= 0 || lang < 0 || key < 0 {
		return ""
	}
	if lang >= catalog.language_count || key >= catalog.key_count {
		return ""
	}
	limit := min(len(catalog.text_offsets), len(catalog.text_lens))
	if limit == 0 || key >= limit {
		return ""
	}
	if lang > (limit - 1 - key) / catalog.key_count {
		return ""
	}
	idx := lang * catalog.key_count + key
	return blob_slice(
		catalog.blob,
		catalog.text_offsets[idx],
		catalog.text_lens[idx],
	)
}

// get returns the text of key in lang, walking the fallback
// chain resolved from lang's code (chain.odin: pt-BR -> pt ->
// the catalog default language) until a non-empty entry is
// found. "" when no entry in the chain has the key. Callers that
// look up many keys should resolve the chain once with
// resolve_chain / chain_for_lang and use get_in_chain instead.
get :: proc(catalog: Catalog, lang: int, key: int) -> string {
	// Fast path: the selected language almost always has the text, so
	// build the fallback chain (subtag search) only on a miss.
	if text := text_at(catalog, lang, key); len(text) > 0 {
		return text
	}
	return get_in_chain(catalog, chain_for_lang(catalog, lang), key)
}

// lang_info returns the code, native name and rtl flag of lang, or
// the zero Lang_Info when lang is out of range for the catalog.
lang_info :: proc(catalog: Catalog, lang: int) -> Lang_Info {
	if lang < 0 || lang >= valid_languages(catalog) {
		return {}
	}
	return Lang_Info{
		code = blob_slice(
			catalog.blob,
			catalog.lang_code_offsets[lang],
			catalog.lang_code_lens[lang],
		),
		native_name = blob_slice(
			catalog.blob,
			catalog.lang_native_offsets[lang],
			catalog.lang_native_lens[lang],
		),
		rtl = catalog.lang_rtl[lang],
	}
}

// find_code finds a language by exact code, ignoring case and
// '-'/'_' differences. On a miss it returns the fallback index.
@(require_results)
find_code :: proc(catalog: Catalog, code: string) -> (int, bool) {
	for li in 0 ..< valid_languages(catalog) {
		if len(code) > 0 && code_equal(lang_info(catalog, li).code, code) {
			return li, true
		}
	}
	return fallback_index(catalog), false
}

// lang_from_code resolves a locale tag ('aa-BB', 'cc_DD',
// 'aa_BB.UTF-8', ...) to a language of the catalog: an exact code
// wins (case-insensitive, '-' == '_', '.'/'@' suffixes dropped),
// then the primary subtag. On a miss it returns the fallback index
// and false. Zero allocations.
@(require_results)
lang_from_code :: proc(catalog: Catalog, tag: string) -> (int, bool) {
	trimmed := trim_tag_suffix(tag)
	if len(trimmed) == 0 {
		return fallback_index(catalog), false
	}
	if idx, found := find_code(catalog, trimmed); found {
		return idx, true
	}
	return find_code(catalog, primary_subtag(trimmed))
}

// detect_os_lang reads LC_ALL, then LC_MESSAGES, then LANG through
// the portable environment lookup, skipping empty, 'C' and 'POSIX'
// values, and resolves each against the catalog. The fallback
// index is returned when nothing matches. Zero allocations: each
// value is read into a stack buffer and resolved in place.
detect_os_lang :: proc(catalog: Catalog) -> int {
	names := [3]string{"LC_ALL", "LC_MESSAGES", "LANG"}
	for name in names {
		buf: [256]u8
		value, err := os.lookup_env(buf[:], name)
		if err != nil || len(value) == 0 || value == "C" || value == "POSIX" {
			continue
		}
		if idx, found := lang_from_code(catalog, value); found {
			return idx
		}
	}
	return fallback_index(catalog)
}

// code_equal compares two codes case-insensitively, '-' == '_'.
code_equal :: proc(a: string, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := lower_byte(a[i])
		cb := lower_byte(b[i])
		if ca == '_' {
			ca = '-'
		}
		if cb == '_' {
			cb = '-'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

lower_byte :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

// trim_tag_suffix drops a '.UTF-8' or '@variant' locale suffix.
trim_tag_suffix :: proc(tag: string) -> string {
	for i in 0 ..< len(tag) {
		if tag[i] == '.' || tag[i] == '@' {
			return tag[:i]
		}
	}
	return tag
}

// primary_subtag returns the part before the first '-' or '_'.
primary_subtag :: proc(tag: string) -> string {
	for i in 0 ..< len(tag) {
		if tag[i] == '-' || tag[i] == '_' {
			return tag[:i]
		}
	}
	return tag
}

// has_subtag reports whether a later subtag equals target (lowercase).
has_subtag :: proc(tag: string, target: string) -> bool {
	start := len(primary_subtag(tag))
	for start < len(tag) {
		start += 1 // skip the separator
		end := start
		for end < len(tag) && tag[end] != '-' && tag[end] != '_' {
			end += 1
		}
		if code_equal(tag[start:end], target) {
			return true
		}
		start = end
	}
	return false
}
