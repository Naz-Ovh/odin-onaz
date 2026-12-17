# onaz:encoding/dotenv

Pure-Odin, sans-I/O `.env` parser, expander, typed getter layer, canonical
serializer, and safe OS file/process-environment loader. Zero external
dependencies; the core (`types.odin`, `parser.odin`, `get.odin`, `encode.odin`)
does not import `core:os` and works on freestanding and `js_wasm32` targets.
The OS layer lives in `os.odin` behind `#+build !freestanding` and
`#+build !js`.

Import it as `import dotenv "onaz:encoding/dotenv"` with
`-collection:onaz=lib`.

## Quick example

```odin
import dotenv "onaz:encoding/dotenv"

doc, err := dotenv.parse_string(`
# database
APP_HOST=localhost
APP_PORT=5432
APP_URL="postgres://$APP_HOST:${APP_PORT:-5432}/db"
export APP_DEBUG=on
`)
defer dotenv.document_destroy(&doc)
if err.kind != .None {
	fmt.eprintfln("line %d:%d: %s", err.line, err.column, err.message)
	return
}

host := dotenv.get_or(&doc, "APP_HOST", "127.0.0.1")
port, port_err := dotenv.get_int(&doc, "APP_PORT")
debug, dbg_err := dotenv.get_bool(&doc, "APP_DEBUG")
```

## Grammar

- Optional UTF-8 BOM at the start of input.
- `\n` and `\r\n` line endings (CRLF is normalized inside multiline values).
- Blank lines and `#` comment lines (leading horizontal whitespace allowed).
- Optional `export` prefix (`export KEY=VAL` or `export\tKEY=VAL`) when
  `Options.allow_export` is true.
- POSIX keys: `[A-Za-z_][A-Za-z0-9_]*`; whitespace around the key and `=` is
  allowed.
- Four value styles:
  - `'single'` — strictly literal, multiline, no escapes or expansion.
  - `"double"` — multiline; expands variables; escapes `\n \r \t \\ \" \$ \b \f \v \uXXXX`
    (UTF-16 surrogate pairs supported). Unknown escapes are errors.
  - `` `backtick` `` — literal, multiline, no escapes or expansion.
  - unquoted — leading/trailing whitespace trimmed; expands variables; `#`
    starts an inline comment only after whitespace, so `https://x#y` stays
    intact. `KEY=#value` keeps `#value`; `KEY= # comment` is empty.
- Duplicate keys overwrite earlier values in place unless
  `Options.reject_duplicates` is true. `parse_into` layers files in order and
  leaves the document unchanged if the new source fails to parse.

## Expansion

Expansion is enabled by default (`Options.expand`). Supported forms:

- `$VAR`, `${VAR}`
- `${VAR:-default}` (unset or empty), `${VAR-default}` (unset only)
- `${VAR:+alt}` (set and non-empty), `${VAR+alt}` (set, even if empty)
- `${VAR:?msg}`, `${VAR?msg}` (required variable check)

Defaults/alternates may contain nested expansions. Lookup resolves previously
defined keys (including `parse_into` layers), then the optional fallback
`Lookup_Proc`, then forward definitions in the same source, with cycle and
`Options.max_expand_depth` checks. A self-reference uses the fallback value
when available (`PATH=$PATH:/bin`), otherwise reports a cycle. Shell command
substitution is never executed: `$(...)` is treated as literal text. A lone `$`
or `$` before a non-identifier is literal.

## API

Core sans-I/O:

- `parse_bytes(data, opts, fallback, fallback_data, allocator) -> (Document, Parse_Error)`
- `parse_string(src, opts, fallback, fallback_data, allocator) -> (Document, Parse_Error)`
- `parse_into(doc, src, opts, fallback, fallback_data) -> Parse_Error`
- `document_destroy(doc)` frees all strings, maps, slices, and the error key.
- `get`, `get_or`, `has`, `entries`
- `get_int`, `get_u64`, `get_f64`, `get_bool` -> `(T, Value_Error)`;
  booleans accept `true/false/1/0/yes/no/on/off` case-insensitively.
- `encode(doc, allocator) -> (string, runtime.Allocator_Error)` emits a
  canonical round-trip `.env` file (simple values unquoted, special values
  double-quoted with escapes including `\$`).

`Parse_Error` carries `kind`, 1-based `line` and `column`, `key`, and a static
`message`. Error `key` strings are owned by the returned `Document` and stay
valid until `document_destroy`.

OS layer (`os.odin`, excluded on freestanding and js):

- `parse_file(path, opts, use_process_env, allocator) -> (Document, Parse_Error)`
- `parse_files(paths, opts, ignore_missing, use_process_env, allocator) -> (Document, Parse_Error)`
- `apply_to_env(doc, override) -> (applied: int, err: os.Error)`; never
  overwrites existing process variables unless `override` is true.
- `load_file(path, opts, override, allocator) -> (applied: int, err: Load_Error)`

`DEFAULT_OPTIONS` uses `max_bytes = 1 MiB`, `max_entries = 4096`, and
`max_expand_depth = 32`. All allocating or fallible procs are marked
`@(require_results)`.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | Public types, defaults, document lifecycle, shared helpers. |
| `parser.odin` | Scanner, value decoder, expansion resolver, parse entry points. |
| `get.odin` | Document accessors and typed getters. |
| `encode.odin` | Canonical round-trip serializer. |
| `os.odin` | File loading and process-environment integration. |
| `dotenv_test.odin` | Grammar, expansion, error positions, leak, and OS tests. |

## Tests

`odin test lib/encoding/dotenv -collection:onaz=lib` covers all value styles,
escapes, multiline values, expansion operators and cycles/depth errors, exact
error positions, duplicate/limit handling, layering, typed getters, encode
round trips, tracking-allocator leak checks, file loading, and
`apply_to_env` no-override/override behavior with environment cleanup.
