# unicode_norm_gen

Build-time generator for `onaz:text/unicode_norm/tables_generated.odin`.

## Usage

From the `packages/onaz` directory, one command downloads the pinned Unicode
17.0.0 UCD files into the gitignored `text/unicode_norm/ucd/` directory and
regenerates the tables:

```sh
odin run tools/unicode_norm_gen -collection:onaz=. -- --download
```

To regenerate from already-downloaded files (or a different directory):

```sh
odin run tools/unicode_norm_gen -collection:onaz=. -- \
  --ucd text/unicode_norm/ucd --out text/unicode_norm/tables_generated.odin
```

`--download` invokes the system `curl` executable for `UnicodeData.txt`,
`CompositionExclusions.txt`, `DerivedNormalizationProps.txt` and
`NormalizationTest.txt`; the generator itself is pure Odin and has no runtime
dependency on curl when the files are present.

## Output

`tables_generated.odin` contains a `DO NOT EDIT` header with the Unicode
version, two-level page tables for canonical combining classes, quick-check
properties and decomposition indices, packed decomposition entries plus a
rune pool, and sorted primary composition-pair columns. Hangul syllables are
not stored: they are computed algorithmically in `text/unicode_norm/tables.odin`.
