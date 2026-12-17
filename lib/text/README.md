# onaz:text packages

Text processing packages shared by wallets and applications.

| Package | Purpose | README |
| --- | --- | --- |
| `text/unicode_norm` | Unicode 17.0 normalization: NFD/NFC/NFKD/NFKC, quick-check `is_nfkd`, low-level decomposition/composition helpers, streaming `Normalizer`, and the build-time UCD table generator under `tools/unicode_norm_gen/`. | [`unicode_norm/README.md`](unicode_norm/README.md) |

Each package is pure Odin with `core:`-only runtime imports and is importable
as `onaz:text/<package>` with `-collection:onaz=.`.
