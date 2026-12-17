// Fallback chains resolved once at language selection.
//
// A chain is the ordered list of catalog languages to try for a
// text: the selected language first, then the same code with the
// last subtag stripped repeatedly (pt-BR -> pt, zh-CN -> zh when
// the catalog ships it), then the catalog default language.
// Entries are deduplicated and capped at MAX_FALLBACK_CHAIN.
// Resolving the chain is allocation-free and happens once per
// selection; the lookups that walk it (get_in_chain, and get /
// get_plural which resolve internally for one-off callers) never
// re-parse a locale tag.
package onaz_i18n

// MAX_FALLBACK_CHAIN bounds a Lang_Chain. Real tags have at most a
// handful of subtags; 16 leaves generous room for whole catalogs.
MAX_FALLBACK_CHAIN :: 16

// Lang_Chain is a resolved fallback chain (see the file comment).
// The zero value is an empty chain that resolves nothing. Entry
// indices borrow the catalog's lifetime, like every other index
// in this package.
Lang_Chain :: struct {
	entries: [MAX_FALLBACK_CHAIN]int,
	count:   int,
}

// chain_push_unique appends idx unless already present, the chain
// is full, or idx is negative.
chain_push_unique :: proc(chain: ^Lang_Chain, idx: int) {
	if idx < 0 {
		return
	}
	for i in 0 ..< chain.count {
		if chain.entries[i] == idx {
			return
		}
	}
	if chain.count >= MAX_FALLBACK_CHAIN {
		return
	}
	chain.entries[chain.count] = idx
	chain.count += 1
}

// last_subtag_sep returns the index of the last '-' or '_' in tag,
// or -1 when there is none.
last_subtag_sep :: proc(tag: string) -> int {
	for i := len(tag) - 1; i >= 0; i -= 1 {
		if tag[i] == '-' || tag[i] == '_' {
			return i
		}
	}
	return -1
}

// resolve_chain resolves a locale tag ('pt-BR', 'zh-Hant-HK', ...)
// to its fallback chain: an exact code wins first, then each
// stripped prefix that the catalog ships, then the default
// language. The second result reports whether the tag itself
// matched a shipped language (exact or stripped); a chain that
// holds only the default language reports false, mirroring
// lang_from_code. App-specific script/region mappings (e.g.
// zh-Hant -> zh-TW) stay in the caller's binding, which can build
// its chain from find_code results the same way.
@(require_results)
resolve_chain :: proc(catalog: Catalog, tag: string) -> (Lang_Chain, bool) {
	chain: Lang_Chain
	found_any := false
	candidate := trim_tag_suffix(tag)
	for len(candidate) > 0 {
		if idx, found := find_code(catalog, candidate); found {
			chain_push_unique(&chain, idx)
			found_any = true
		}
		cut := last_subtag_sep(candidate)
		if cut < 0 {
			break
		}
		candidate = candidate[:cut]
	}
	if valid_languages(catalog) > 0 {
		chain_push_unique(&chain, fallback_index(catalog))
	}
	return chain, found_any
}

// chain_for_lang resolves the fallback chain for an already
// selected language index: the language, its stripped codes (from
// its catalog code), then the default. An out-of-range language
// resolves to the default alone; an empty catalog to no chain.
chain_for_lang :: proc(catalog: Catalog, lang: int) -> Lang_Chain {
	chain: Lang_Chain
	if valid_languages(catalog) == 0 {
		return chain
	}
	if lang >= 0 && lang < valid_languages(catalog) {
		chain_push_unique(&chain, lang)
		candidate := lang_info(catalog, lang).code
		for {
			cut := last_subtag_sep(candidate)
			if cut < 0 {
				break
			}
			candidate = candidate[:cut]
			if idx, found := find_code(catalog, candidate); found {
				chain_push_unique(&chain, idx)
			}
		}
	}
	chain_push_unique(&chain, fallback_index(catalog))
	return chain
}

// get_in_chain returns the first non-empty text of key along the
// chain, or "" when no entry has it. text_at bounds prove every
// step, so stale indices from another catalog fail safe to "".
get_in_chain :: proc(catalog: Catalog, chain: Lang_Chain, key: int) -> string {
	for i in 0 ..< chain.count {
		text := text_at(catalog, chain.entries[i], key)
		if len(text) > 0 {
			return text
		}
	}
	return ""
}
