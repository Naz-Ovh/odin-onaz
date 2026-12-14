# onaz:yaml

Pure-Odin, dependency-free **YAML 1.2 (Core Schema)** scanner, parser,
DOM loader, and emitter modeled on `libyaml`'s three-stage pipeline
(`lexer.odin` → `parser.odin` → `emit.odin`). Compiles identically across
Linux, Windows, and macOS.

## Features

- **YAML 1.2 Core Schema:** strict JSON superset (`null`/`~`, `true`/`false`,
  decimal/hex `0x`/octal `0o` integers, floats including `.inf`/`-.inf`/`.nan`,
  strings — keeping YAML 1.1 keywords like `yes`/`no`/`on`/`off` as strings),
  plus explicit `!!str`, `!!null`, `!!bool`, `!!int`, `!!float` tags.
- **All scalar styles:** plain (including multi-line folded), `'single-quoted'`
  (`''` escape), `"double-quoted"` (full YAML 1.2 escapes `\n`, `\t`, `\xXX`,
  `\uXXXX`, `\UXXXXXXXX`, line continuations), literal `|` and folded `>`
  block scalars with strip `-` / keep `+` / clip chomping and explicit
  indentation (`|2`, `>2`).
- **Block & flow collections:** nested block mappings & sequences, compact
  sequence-in-mapping (`items:\n- a`) and mapping-in-sequence (`- a: 1`),
  explicit `? key : val`, and inline flow `{a: [1, 2], b: 3}`.
- **References & streams:** `&anchor` / `*alias` (with cyclic-alias detection),
  YAML merge key (`<<: *base` and `<<: [*a, *b]`), and multi-document streams
  (`---` / `...`).
- **Typed accessors & emitter:** `map_get`, `as_string`, `as_bool`, `as_int`,
  `as_float`, `as_seq`, `as_map`, plus `emit` for round-trip YAML formatting.
