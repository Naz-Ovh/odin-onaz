# onaz:text/unicode_norm

Pure-Odin Unicode normalisation implementing the four Unicode Normalization
Forms from UAX #15: NFD, NFC, NFKD and NFKC. Tables are generated from the
Unicode 17.0.0 Character Database and embedded as compact two-level page
tables; Hangul syllables and Jamo composition are computed algorithmically,
never stored. No C bindings, no network, and only `core:` imports, so it is
portable and WASM-safe. Import it as `import "onaz:text/unicode_norm"` with
`-collection:onaz=.`.

## Overview

- High-level one-call `nfd`, `nfc`, `nfkd`, `nfkc` normalise a whole string
  with an explicit allocator and return `Error.Invalid_UTF8` on malformed
  UTF-8.
- `is_nfkd` is the non-allocating quick-check fast path: it uses the
  NFKD quick-check properties plus the canonical-ordering check, and ASCII
  returns immediately.
- Low-level `decompose_rune`, `combining_class` and `compose_pair` expose the
  pieces the high-level calls are built from, with Hangul decomposition and
  composition computed algorithmically and canonical composition exclusions
  already applied to the generated pair table.
- `Normalizer` streams input chunks over a caller-owned `strings.Builder`,
  keeping a pending combining cluster and composing at flush time.
- Tables cover canonical and compatibility decomposition mappings, the
  canonical combining class, primary composition pairs, and NFC/NFD/NFKC/NFKD
  quick-check properties. Every table uses two-level 256-entry pages shared
  by identical pages; there is no giant switch and no per-code-point data
  duplicated across pages.

## API

### High level

- `nfd(s: string, allocator := context.allocator) -> (string, Error)` —
  canonical decomposition (Normalization Form D). Returned string is
  caller-owned; release with `delete(result, allocator)`.
- `nfc(s: string, allocator := context.allocator) -> (string, Error)` —
  canonical decomposition followed by canonical composition (NFC).
- `nfkd(s: string, allocator := context.allocator) -> (string, Error)` —
  compatibility decomposition (NFKD).
- `nfkc(s: string, allocator := context.allocator) -> (string, Error)` —
  compatibility decomposition followed by canonical composition (NFKC).
- `is_nfkd(s: string) -> bool` — quick-check whether `s` is already NFKD
  normalised; never allocates.
- `is_valid_utf8(s: string) -> bool` — UTF-8 validity helper.

### Low level

- `Form :: enum u8 { NFD, NFC, NFKD, NFKC }`.
- `Error :: enum { None, Out_Of_Memory, Invalid_UTF8, Invalid_State }`.
- `decompose_rune(r: rune, compat: bool, buf: []rune) -> int` — writes the
  full recursive decomposition of one rune into `buf` and returns the number
  of runes written. `compat = true` selects NFKD/NFKC mapping; Hangul
  syllables decompose algorithmically. Use a buffer of at least
  `MAX_DECOMPOSITION_RUNES` (18) runes; a shorter buffer truncates.
- `combining_class(r: rune) -> u8` — canonical combining class (0 for
  starters, unassigned and out-of-range values).
- `compose_pair(a, b: rune) -> (rune, bool)` — primary composite of a starter
  and following character, including Hangul L+V and LV+T; `(0, false)` if the
  pair does not compose.
- `Normalizer :: struct { form: Form, out: ^strings.Builder, pending: [dynamic]rune }`
  with `normalizer_init(n, out, form, allocator)`,
  `normalizer_write_string(n, s)`, `normalizer_write_rune(n, r)`,
  `normalizer_finish(n)` and `normalizer_destroy(n)`. The zero value is
  inert; `Invalid_State` is returned if writing before init. Clusters may
  span chunks; write complete UTF-8 chunks (a chunk split inside a UTF-8
  sequence is rejected with `Invalid_UTF8`).
- Constants: `UNICODE_VERSION` (`"17.0.0"`), `MAX_DECOMPOSITION_RUNES` (18),
  `PAGE_SIZE` (256), `PAGE_COUNT` (4352), `HANGUL_*` constants, and the
  quick-check flag constants `QC_NFD_NO`, `QC_NFKD_NO`, `QC_NFC_N`,
  `QC_NFC_M`, `QC_NFKC_N`, `QC_NFKC_M`.

## Usage

```odin
import "core:mem"
import "core:strings"
import "onaz:text/unicode_norm"

input := "Caf\u00E9"
if !unicode_norm.is_nfkd(input) {
	normalised, err := unicode_norm.nfkd(input, context.allocator)
	if err == .None {
		defer delete(normalised, context.allocator)
		// normalised is "Cafe\u0301"
	}
}

// Low-level building blocks.
buf: [unicode_norm.MAX_DECOMPOSITION_RUNES]rune
n := unicode_norm.decompose_rune('\u00E9', true, buf[:])
_ = n
composed, ok := unicode_norm.compose_pair('e', '\u0301')
_ = composed
_ = ok
_ = unicode_norm.combining_class('\u0301')

// Streaming over a strings.Builder.
out: strings.Builder
strings.builder_init(&out, context.allocator)
defer strings.builder_destroy(&out)
norm: unicode_norm.Normalizer
if unicode_norm.normalizer_init(&norm, &out, .NFKD) == .None {
	defer unicode_norm.normalizer_destroy(&norm)
	_ = unicode_norm.normalizer_write_string(&norm, "Caf\u00E9 ")
	_ = unicode_norm.normalizer_write_string(&norm, "\uFB01")
	_ = unicode_norm.normalizer_finish(&norm)
}
```

## Files

| File | Purpose |
| --- | --- |
| `unicode_norm.odin` | Package overview, `Error`, `Form`, high-level `nfd`/`nfc`/`nfkd`/`nfkc`, `is_nfkd`, `is_valid_utf8`. |
| `tables.odin` | Hangul algorithms, two-level table lookups, `combining_class`, `decompose_rune`, `compose_pair`. |
| `normalizer.odin` | Streaming `Normalizer`, cluster buffering, canonical ordering and composition. |
| `tables_generated.odin` | Generated Unicode 17.0.0 tables: CCC, quick-check flags, decomposition entries/pool, composition pairs (DO NOT EDIT). |
| `normalization_test.odin` | Embedded subset, full-file test loader, low-level and streaming tests, fuzz idempotence. |
| `normalization_test_subset.txt` | 200 official `NormalizationTest.txt` rows embedded in the default test run. |
| `example/main.odin` | Runnable high-level + low-level example. |

## Build-time table generation

The UCD text files are downloaded into the gitignored
`text/unicode_norm/ucd/` directory. One command downloads the pinned Unicode
17.0.0 files and regenerates `tables_generated.odin`:

```sh
odin run tools/unicode_norm_gen -collection:onaz=. -- --download
```

If the files are already present, omit `--download`:

```sh
odin run tools/unicode_norm_gen -collection:onaz=. -- --ucd text/unicode_norm/ucd --out text/unicode_norm/tables_generated.odin
```

The generator reads `UnicodeData.txt`, `CompositionExclusions.txt` and
`DerivedNormalizationProps.txt`, computes canonical/compatibility
decomposition mappings, combining classes, full composition exclusions,
composition pairs and quick-check properties, packs identical 256-entry pages
into two-level tables, and emits the file with a `DO NOT EDIT` header and the
Unicode version.

## Tests

```sh
odin test text/unicode_norm -collection:onaz=. \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref \
  -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

Covers:

- An embedded 200-row subset of the official `NormalizationTest.txt`
  (Unicode 17.0.0), covering all parts, in every default test run.
- The full official `NormalizationTest.txt` (all parts, 20,034 rows) when
  configured with `-define:UNICODE_NORM_TEST_FILE=<path>`; when the define is
  unset the test logs a warning and skips, and an unreadable configured path
  fails the test.
- Known high-level cases (precomposed/decomposed accents, compatibility
  ligatures/superscripts/Angstrom sign, ideographic space, Hangul syllables
  and Jamo), low-level decomposition/composition/combining-class/Hangul
  checks, streaming chunk boundaries and persistence (`NFC(x) == NFC(NFC(x))`),
  idempotence of all four forms, and `is_nfkd` agreeing with NFKD output over
  1024 deterministic pseudo-random strings containing ASCII, combining marks,
  Latin composites, Hangul Jamo/syllables, compatibility and CJK characters.

## Credits

- Unicode Character Database 17.0.0 (`UnicodeData.txt`,
  `CompositionExclusions.txt`, `DerivedNormalizationProps.txt`,
  `NormalizationTest.txt`): Unicode, Inc., Unicode License v3
  (https://www.unicode.org/license.txt).
- Normalization algorithms and conformance invariants: Unicode Standard Annex
  #15, *Unicode Normalization Forms* (https://www.unicode.org/reports/tr15/).
- Hangul algorithmic decomposition/composition constants from the Unicode
  Standard, chapter 3 (same licence).
- Implemented independently in Odin; no external normalisation library code
  was copied.
