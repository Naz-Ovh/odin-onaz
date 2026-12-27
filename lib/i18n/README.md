# onaz:i18n

Reusable build-time i18n runtime for any Odin application. The caller
supplies the catalog tables (one flat string blob plus offset/length
tables, usually generated at build time) and this package resolves
texts, language metadata, locale tags, CLDR plural forms and
`{name}` placeholders against them. No language, key or text is
built in, and no particular locale is assumed to exist.

    import i18n `onaz:i18n` // package name onaz_i18n

    // blob holds every code, native name and text packed together;
    // the span tables slice it. text_offsets/lens are language-major
    // (one entry per language*key). The plural tables are optional:
    // one entry per language*key*category (Plural_Category order),
    // and nil/empty disables plural forms entirely.
    catalog := i18n.Catalog{
        blob = blob, // string
        language_count = 2,
        key_count = 2,
        default_language = 0, // fallback index for locale misses
        lang_code_offsets = code_offsets[:], // []u32, one per language
        lang_code_lens = code_lens[:], // []u16
        lang_native_offsets = native_offsets[:],
        lang_native_lens = native_lens[:],
        lang_rtl = rtl_flags[:], // []bool
        text_offsets = text_offsets[:], // []u32, language-major
        text_lens = text_lens[:], // []u16
        plural_text_offsets = plural_offsets[:], // []u32, optional
        plural_text_lens = plural_lens[:], // []u16, optional
    }

    text := i18n.get(catalog, lang, key) // chain text, see below
    info := i18n.lang_info(catalog, lang) // code, native_name, rtl
    idx, ok := i18n.lang_from_code(catalog, "pt-BR") // exact, then primary subtag
    os_lang := i18n.detect_os_lang(catalog) // LC_ALL, LC_MESSAGES, LANG

All lookups are allocation-free slices of the blob (returned strings
borrow it; never free them). Out-of-range indices, short tables and
spans that run past the blob fail safe to `""` / the fallback index
instead of reading out of bounds, and the text index is formed only
after proving it fits the caller's tables, so corrupt counts cannot
overflow the multiply. Locale tags match case-insensitively with
'-' == '_'; '.'/'@' suffixes are dropped. App-specific script/region
and legacy-code rules (e.g. zh-Hant handling) belong in the caller's
binding, built on the exported tag helpers (find_code,
trim_tag_suffix, primary_subtag, has_subtag, code_equal).

## Language negotiation

`negotiate.odin` picks a language for a request without allocating. Prepare a
`Language_Set` once at startup with the supported tags (the first one is the
fallback), then share it between threads. `language_set_init` copies the tags
and returns `.Empty`, `.Duplicate`, `.Invalid_Tag` or `.Out_Of_Memory` when a
set cannot be prepared. A tag is 1 to 35 bytes of letters, digits, `-` or `_`.

    langs: i18n.Language_Set
    err := i18n.language_set_init(&langs, {"en", "pt-BR", "de"})
    defer i18n.language_set_destroy(&langs)

    idx, ok := i18n.language_find(&langs, "pt_BR") // one tag: path, query or cookie
    idx, ok = i18n.language_negotiate(&langs, accept_header) // Accept-Language

`language_find` matches the exact tag first, then the main language in both
directions (`pt` finds `pt-BR`, `pt-BR` finds `pt`). `language_negotiate` reads
up to 32 entries with quality values and `*`: the best quality wins, and on a
tie the earlier entry wins. A `q=0` tag rules out its exact entry, and a
main-language-only tag also rules out every entry with that main language, even
against `*`, unless a positive entry names one exactly; it never rules out a
shorter entry. Case, `-` and `_` do not matter. Both return index `0` and
`false` when nothing fits. `accept` may hold any bytes and length: matching
never allocates or panics.

## Fallback chains (resolved once)

A chain is the ordered languages to try for a text: the selected
language, then its code with the last subtag stripped repeatedly
(pt-BR -> pt), then the catalog default language (pt-BR -> pt -> en).

    chain, found := i18n.resolve_chain(catalog, "pt-BR") // once, at selection
    text := i18n.get_in_chain(catalog, chain, key) // first non-empty entry
    chain := i18n.chain_for_lang(catalog, lang) // same, from a language index

`get` resolves the chain from the language's code on every call and
walks it; callers doing many lookups resolve once with `resolve_chain`
or `chain_for_lang` and reuse the `Lang_Chain` (a fixed 16-entry
value, deduplicated, zero value = empty chain). `resolve_chain`'s bool
reports whether the tag itself matched a shipped language, like
`lang_from_code`; a chain holding only the default reports false.

## Plurals (CLDR categories for integers)

`Plural_Category` is `zero/one/two/few/many/other`; the zero value is
`Other`, the universal fallback form. Rules are the CLDR cardinal
rules restricted to integer counts (sign ignored), for every
language FDM ships plus bn: ar has all six categories, ru/pl/cs/sk/
ro/bs/sr/he have their one/few/many/two shapes, fr/pt take 0 as
one, es/it/pt-PT take exact millions as many, hi/bn/fa/vi take 0
and 1 as one, and id/ja/ko/ms/th/zh (and unknown codes, the CLDR
root rule) are other for everything. pt-PT is spelled out
separately from generic pt, as in CLDR.

    cat := i18n.plural_category_for_code("ar", 2) // .Two
    cat := i18n.plural_category(catalog, lang, n) // by catalog language
    text := i18n.get_plural(catalog, lang, key, n) // form for n

`plural_category_name` / `plural_category_from_name` convert to and
from the CLDR keywords. `get_plural` walks the fallback chain, judging
each entry by its own language's rules: the exact category form
wins, then that entry's `other` form, then the plain chain text. A
catalog with nil/empty plural tables behaves exactly like `get`, so
the tables are purely additive: generators that know plural forms
fill them (FDM's `tools/i18nc` emits them from `<key>.<category>`
variant lines in .lang files once any language ships them), and
catalogs that do not are unaffected.

## Placeholders

`{name}` placeholders fill into a caller buffer with no allocation:

    buf: [128]u8
    text, ok := i18n.format_into(buf[:], "{size}/s", {{"size", "1.2 MB"}})
    text, ok := i18n.format_catalog_into(buf[:], catalog, lang, key, params)

`{{` and `}}` are escapes for a literal brace, so `{{size}}` prints
{size} verbatim. A placeholder with no matching `Placeholder` stays
literal and is not an error; malformed braces (unclosed, empty, or
with characters outside [A-Za-z0-9_]) stay literal too. When the
buffer fills mid-expansion, `format_into` returns the whole buffer
as the written prefix with `ok = false` (retry larger); `text` always
borrows `buf`. `format_in_chain_into` formats `get_in_chain`'s text for
callers holding a resolved chain.

Standalone example binding: Fast Download Manager keeps its FDM
catalog and typed Lang/Key API in src/i18n (Odin package fdm_i18n, imported as fdm:i18n) over this
runtime; tools/i18nc in that repo generates its tables, including
the optional plural tables. Tests here use an independent
miniature catalog plus packed-catalog fixtures built in the tests.
