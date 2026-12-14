# ensip15_gen

Build-time generator for `onaz:chain/evm/ens/ensip15_tables_generated.odin`.

## Usage

From the `packages/onaz` directory, one command downloads the pinned
`spec.json` and `nf.json` from adraffy/ens-normalize.js into the
gitignored `tools/ensip15_gen/data/` directory and regenerates the
tables:

```sh
odin run tools/ensip15_gen -collection:onaz=. -- --download
```

To regenerate from already-downloaded files (or a different directory):

```sh
odin run tools/ensip15_gen -collection:onaz=. -- \
  --src tools/ensip15_gen/data --out chain/evm/ens/ensip15_tables_generated.odin
```

`--download` invokes the system `curl` executable; the generator
itself is pure Odin and has no runtime dependency on curl when the
files are present.

## Pinned source

- Repository: `adraffy/ens-normalize.js` (the ENSIP-15 reference
  implementation), commit
  `0ac72cfcf5a08f3b2b32bd380eccff455cb65a69`.
- Files: `derive/output/spec.json` (spec created 2025-09-14) and
  `derive/output/nf.json`, fetched from
  `https://raw.githubusercontent.com/adraffy/ens-normalize.js/<commit>/derive/output/`.
- The commit is pinned in `main.odin` (`PINNED_COMMIT`) and cited in
  the generated file header together with the spec version.

## Output

`ensip15_tables_generated.odin` contains a `DO NOT EDIT` header with
the spec version and commit. Code point sets (script-group primary
and secondary sets, the valid set closed under decomposition, and
the cm, nsm and ignored sets) are emitted once as sorted `[lo, hi]`
range pairs, with identical group sets deduplicated into one shared
pool. Mapped replacements, fenced characters and whole-script
confusable entries are emitted as flat code point pools with
offsets. Emoji are emitted as a flat trie over every FE0F-optional
variant of the spec sequences; terminal nodes index the canonical
sequences.

The spec's `nf.json` is Unicode 17.0.0, identical to
`onaz:text/unicode_norm`, so the ENSIP-15 runtime reuses that
package for NFC/NFD instead of the spec NFC tables. The generator
asserts this version match and fails if a future pinned spec moves
to a different Unicode version, rather than silently diverging.

## Licence credit

The ENSIP-15 spec data and reference implementation are from
adraffy/ens-normalize.js (MIT licence; see that repository). The
generated tables are derived data (code point sets and sequences),
not a copy of the reference source code.
