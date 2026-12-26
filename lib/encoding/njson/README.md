# onaz:encoding/njson

Pure-Odin, dependency-free, WASM-safe RFC 8259 JSON engine (`package njson`).
It combines `yyjson`'s 16-byte pre-order flat DOM tape and Schubfach/Eisel-Lemire number
routines with `sonic-rs`-style portable `core:simd` scanning and zero-DOM direct struct
marshaling/unmarshaling via `onaz:encoding/codec`.

## Architecture

* **16-byte flat pre-order DOM (`Document`, `Node`, `Node_Id`)**:
  Four nodes fit per 64-byte cache line with zero per-container heap allocations and zero
  raw pointers inside nodes (relocatable across 64-bit and `js_wasm32`). Unescaped strings
  borrow zero-copy slices from `src`; escaped strings decode into `doc.unescaped`.
* **Portable `core:simd` scanning (`scan.odin`)**:
  16- and 32-byte SIMD whitespace/string scanning using the signed `i8 < 0x20` check to
  catch control bytes and non-ASCII UTF-8 bytes in one compare, with strict RFC 8259 UTF-8
  and surrogate-pair validation.
* **Fast numbers (`numbers.odin`, `numbers_tables.odin`)**:
  SWAR 8-digit decimal accumulation, separate `Int` (`i64`) and `Uint` (`u64`) node kinds,
  128-bit Eisel-Lemire `f64` parsing with exact fallback, forward digit-table integer
  formatting, and Schubfach shortest round-trip `f64` formatting.
* **Zero-alloc On-Demand `Cursor` (`cursor.odin`)**:
  Walks borrowed `[]u8` lazily and skips unneeded subtrees with zero heap allocations.
* **Direct struct `unmarshal` / `marshal` (`unmarshal*.odin`, `marshal.odin`)**:
  Decodes directly from `Cursor` into Odin structs (no intermediate DOM) with cached
  pre-quoted ordered field plans, `json:"name,omitempty"` and `json:"-"` tags, custom hooks,
  and inline zero-alloc error paths (`unmarshal_error_path`). Duplicate struct keys and duplicate keys in maps empty at decode start return `Duplicate_Key` at the second key; pre-filled maps keep last-wins overwrite behavior and nested unknown keys are still skipped.

## Quick Start

```odin
import njson "onaz:encoding/njson"

Config :: struct {
	host: string `json:"host"`,
	port: u16    `json:"port"`,
}

// Direct-to-struct unmarshal (zero DOM allocation)
cfg: Config
if uerr := njson.unmarshal_string(`{"host":"localhost","port":8080}`, &cfg); uerr.kind != .None {
	// inspect njson.unmarshal_error_path(&uerr)
}

// Direct-to-buffer marshal
out, merr := njson.marshal_string(cfg)

// Flat 16-byte DOM
doc, perr := njson.parse(`{"ok":true,"n":42}`)
defer njson.document_destroy(&doc)
if v, ok := njson.object_get(&doc, doc.root, "n"); ok {
	n, _ := njson.node_as_i64(&doc, v)
	_ = n
}
```

## Files

| File | Responsibility |
| --- | --- |
| [types.odin](types.odin) | `Node_Id`, 16-byte `Node`, `Kind`, `Document`, `Cursor`, `Error`, options, and hook types. |
| [scan.odin](scan.odin) | Portable `core:simd` whitespace/comment/string scanner, UTF-8 validator, escape decoder, and `skip_value`. |
| [numbers.odin](numbers.odin) | SWAR integer + 128-bit Eisel-Lemire `f64` parser, forward integer writer, and Schubfach `f64` formatter. |
| [numbers_tables.odin](numbers_tables.odin) | `rodata` lookup tables for Eisel-Lemire, Schubfach, and 2-digit formatting. |
| [parser.odin](parser.odin) | Single-pass direct-write flat DOM parser (`parse`, `parse_bytes`, `document_destroy`). |
| [dom.odin](dom.odin) | Typed getters (`node_as_*`), `array_iter`/`array_at`, and `object_iter`/`object_get`. |
| [cursor.odin](cursor.odin) | Zero-allocation On-Demand `Cursor` reader API (`cursor_enter_*`, `cursor_next_elem`, `cursor_next_field`, `cursor_read_*`). |
| [skip_value.odin](skip_value.odin) | Iterative validated value skipper and cursor navigation (`cursor_skip`, `cursor_read_raw`, `cursor_find_field`, finish helpers). |
| [emit.odin](emit.odin) | Pretty DOM serializer (`emit`, `emit_bytes`, `emit_to_buffer`) and shared SIMD string writers. |
| [emit_fast.odin](emit_fast.odin) | Register-resident compact writer with wide copies, SIMD escapes and overflow-safe growth. |
| [unmarshal.odin](unmarshal.odin) | Direct-from-`Cursor` struct unmarshaler (`unmarshal`, `unmarshal_string`, `unmarshal_any`). |
| [unmarshal_duplicates.odin](unmarshal_duplicates.odin) | Stack-bitset duplicate-field state, wide-struct fallback, and duplicate error position helper. |
| [unmarshal_scalars.odin](unmarshal_scalars.odin) | Fast scalar, enum, `bit_set`, `union`, and 128-bit integer decoders. |
| [unmarshal_map.odin](unmarshal_map.odin) | Slice, dynamic/fixed array, and map decoders. |
| [unmarshal_file.odin](unmarshal_file.odin) | `#+build !js` / `#+build !freestanding` `unmarshal_file` helper. |
| [marshal.odin](marshal.odin) | Direct-to-buffer struct marshaler (`marshal`, `marshal_string`, `marshal_to_buffer`). |

## Optional Schema Cache

`marshal` and `unmarshal` rebuild struct field plans per call by default. To reuse
plans across calls, pass one caller-owned cache (one cache per thread; `Schema_Cache{}` is valid and empty):

```odin
cache: njson.Schema_Cache
njson.schema_cache_init(&cache, context.allocator)
defer njson.schema_cache_destroy(&cache)

mopts := njson.MARSHAL_DEFAULT
mopts.cache = &cache
uopts := njson.UNMARSHAL_DEFAULT
uopts.cache = &cache
```

The cache allocates only exact plan blocks for new types/option sets from its allocator;
allocation failure falls back to per-call plans, and `schema_cache_destroy` frees everything.

## Targets & Gates

* Native (`linux_amd64`, `windows_amd64`, `darwin_arm64`) and WASM (`js_wasm32`, via `just check-wasm`).
* `unmarshal_file.odin` is excluded on `js` and `freestanding` targets.
* Verified against RFC 8259 edge cases and the JSONTestSuite corpus.
