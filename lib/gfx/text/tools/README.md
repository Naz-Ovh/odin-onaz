# onaz:gfx/text/tools

Checked-in table generators for the parent package. Nothing here is
imported by `onaz:gfx/text` at build time; the outputs are committed
`.odin` files in the parent directory.

## gen_bidi

Portable Odin program (no Python, no network) that turns Unicode
16.0.0 UCD files into the compact range tables the bidi resolver
and script itemization use:

- `DerivedBidiClass.txt` -> `../bidi_table.odin` (non-L ranges;
  `@missing` defaults included for unassigned RTL-block code points)
- `Scripts.txt` -> `../script_table.odin` (whitelist in
  `gen_bidi/main.odin`, in `Text_Script` enum order)
- `BidiBrackets.txt` + `BidiMirroring.txt` -> `../bracket_table.odin`

Regenerate (from `gfx/text/`, with the four Unicode 16.0.0 files
downloaded from unicode.org `Public/16.0.0/ucd/`,
`DerivedBidiClass.txt` under `extracted/`):

~~~sh
odin run tools/gen_bidi -- DerivedBidiClass.txt Scripts.txt \
    BidiBrackets.txt BidiMirroring.txt .
~~~

Then run the package gate (`odin check`/`odin test` on `gfx/text`).
`core:unicode` carries no bidi class or script property, which is
why these tables exist; `Bidi_Class` in `../bidi.odin` documents
the defaults the table relies on.
