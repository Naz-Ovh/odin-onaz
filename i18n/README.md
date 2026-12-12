# onaz:i18n

Reusable build-time i18n runtime for any Odin application. The caller
supplies the catalog tables (one flat string blob plus offset/length
tables, usually generated at build time) and this package resolves
texts, language metadata and locale tags against them. No language,
key or text is built in, and no particular locale is assumed to
exist.

    import i18n "onaz:i18n"

    // blob holds every code, native name and text packed together;
    // the span tables slice it. text_offsets/lens are language-major
    // (one entry per language*key).
    catalog := i18n.Catalog{
        blob = blob, // string
        language_count = 2,
        key_count = 2,
        default_language = 0, // fallback index for get and locale misses
        lang_code_offsets = code_offsets[:], // []u32, one per language
        lang_code_lens = code_lens[:], // []u16
        lang_native_offsets = native_offsets[:],
        lang_native_lens = native_lens[:],
        lang_rtl = rtl_flags[:], // []bool
        text_offsets = text_offsets[:], // []u32, language-major
        text_lens = text_lens[:], // []u16
    }

    text := i18n.get(catalog, lang, key) // "" or the default language's text
    info := i18n.lang_info(catalog, lang) // code, native_name, rtl
    idx, ok := i18n.lang_from_code(catalog, "pt-BR") // exact, then primary subtag
    os_lang := i18n.detect_os_lang(catalog) // LC_ALL, LC_MESSAGES, LANG

All lookups are allocation-free slices of the blob (returned strings
borrow it; never free them). Out-of-range indices, short tables and
spans that run past the blob fail safe to "" / the fallback index
instead of reading out of bounds, and the text index is formed only
after proving it fits the caller's tables, so corrupt counts cannot
overflow the multiply. Locale tags match case-insensitively with
'-' == '_'; '.'/'@' suffixes are dropped. App-specific script/region
and legacy-code rules (e.g. zh-Hant handling) belong in the caller's
binding, built on the exported tag helpers (find_code,
trim_tag_suffix, primary_subtag, has_subtag, code_equal).

Standalone example binding: Fast Download Manager keeps its FDM
catalog and typed Lang/Key API in src/i18n (Odin package fdm_i18n, imported as fdm:i18n) over this
runtime; tools/i18nc in that repo generates its tables. Tests here
use an independent miniature two-language catalog.
