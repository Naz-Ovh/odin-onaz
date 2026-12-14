# onaz:encoding/toml

Pure-Odin TOML 1.1 parser, arena-backed DOM, canonical TOML/JSON emitters, procedural `Builder`, and format-preserving scalar editor, ported from [teptris](https://github.com/leptris/teptris) (Copyright (c) 2026 teptris contributors, MIT License). Cross-platform across Windows, Linux, and macOS with zero C FFI.

## Usage

Import the package via the `onaz` collection:

```odin
import toml "onaz:encoding/toml"
```

### 1. Basic — Go-style `unmarshal` and `marshal` straight into structs

The simplest way to read or write TOML needs no manual document cleanup when writing, and if you pass an arena (or temp) allocator on `unmarshal`, all decoded strings, slices, and maps free together in one call:

```odin
Mirror :: struct {
	url:    string,
	weight: u16,
	tls:    Maybe(bool),
}

App_Config :: struct {
	name:      string            `toml:"name"`,
	threads:   int               `toml:"max_connections"`,
	resume:    bool,
	secret:    string            `toml:"-"`,            // skipped
	opt_note:  string            `toml:"note,omitempty"`,
	mirrors:   []Mirror,
	labels:    map[string]string,
	routes:    map[u16]string,   // integer-keyed maps are supported too
}

src := `
name = "fast-download-manager"
max_connections = 8
resume = true

[labels]
env = "prod"

[routes]
443 = "https"

[[mirrors]]
url = "https://mirror-a.example/files"
weight = 10
tls = true
`

// Arena gives zero-hassle bulk cleanup for decoded strings/slices/maps
arena: vmem.Arena
_ = vmem.arena_init_growing(&arena)
defer vmem.arena_destroy(&arena)
alloc := vmem.arena_allocator(&arena)

cfg: App_Config
if err := toml.unmarshal_string(src, &cfg, toml.UNMARSHAL_DEFAULT, alloc); err.kind != .None {
	path := toml.unmarshal_error_path(&err)
	fmt.eprintfln("%s (line %d:%d): %s", path, err.line, err.column, err.message)
	return
}
fmt.printfln("%s (%d mirrors, tls=%v)", cfg.name, len(cfg.mirrors), cfg.mirrors[0].tls)

// Marshal back to TOML (uses default heap allocator here)
encoded, merr := toml.marshal_string(cfg)
defer delete(encoded)
if merr == .None {
	fmt.println(encoded)
}
```

### 2. Low-level DOM — Parse dynamic configs, dotted `seek`, and TOML 1.1 features

When the schema is dynamic or unknown at compile time, use `parse` + `defer document_destroy(&doc)` with zero-copy table keys, dotted-path lookups (`seek`), multiline inline tables (`{ ... }`), and TOML 1.1 optional-seconds datetimes (`07:32`):

```odin
cfg_src := `
released = 2026-12-14 09:30Z

[server.tls]
cert = "/etc/ssl/cert.pem"
opts = {
	# inline table comments & trailing commas (TOML 1.1)
	alpn = "h2",
	verify = true,
}

[[mirrors]]
url = "https://mirror-a.example/files"
weight = 10

[[mirrors]]
url = "https://mirror-b.example/files"
weight = 5
`

doc, st := toml.parse(cfg_src)
defer toml.document_destroy(&doc)
if st != .Ok {
	return
}
root := toml.document_root(&doc)

// Walk dotted keys directly
cert, _ := toml.as_string(toml.seek(root, "server.tls.cert"))
alpn, _ := toml.as_string(toml.seek(root, "server.tls.opts.alpn"))
fmt.printfln("tls cert=%s alpn=%s", cert, alpn)

// Inspect parsed datetime
if dt, kind, ok := toml.as_datetime(toml.table_get(root, "released")); ok {
	_ = kind // .Datetime_Offset
	fmt.printfln("%04d-%02d-%02d %02d:%02d", dt.year, dt.month, dt.day, dt.hour, dt.minute)
}

// Iterate [[mirrors]] array of tables
mirrors := toml.table_get(root, "mirrors")
for i in 0 ..< toml.array_len(mirrors) {
	item := toml.array_at(mirrors, i)
	url, _ := toml.as_string(toml.table_get(item, "url"))
	weight, _ := toml.as_int(toml.table_get(item, "weight"))
	fmt.printfln("[%d] %s (%d)", i, url, weight)
}

// Standalone RFC 3339 / TOML 1.1 datetime parser
if dt_standalone, _, dt_st := toml.datetime_from_str("07:32"); dt_st == .Ok {
	fmt.printfln("parsed time %02d:%02d", dt_standalone.hour, dt_standalone.minute)
}
```

### 3. Slightly complex — Build a document, emit TOML & JSON, and edit in place

`Builder` constructs a `Document` procedurally (arrays whose first element is a table auto-promote to `[[section]]`, or stay `[...]` with `builder_open_inline_array`), `emit` / `emit_json_natural` serialize it, and `edit_scalar` rewrites a single value while preserving all comments, formatting, and CRLF line endings.

```odin
b: toml.Builder
if toml.builder_init(&b) != .Ok {
	return
}
defer toml.builder_destroy(&b) // no-op once builder_finish transfers ownership

_ = toml.builder_put_string(&b, "app", "fdm")
_ = toml.builder_open_table(&b, "limits")
_ = toml.builder_put_int(&b, "threads", 16)
_ = toml.builder_put_float(&b, "ratio", 1.5)
_ = toml.builder_close(&b)

_ = toml.builder_open_array(&b, "routes")
_ = toml.builder_open_table(&b, "")
_ = toml.builder_put_string(&b, "host", "cdn.example")
_ = toml.builder_put_bool(&b, "tls", true)
_ = toml.builder_close(&b)
_ = toml.builder_close(&b)

built, bst := toml.builder_finish(&b)
defer toml.document_destroy(&built)
if bst != .Ok {
	return
}

rendered, _ := toml.emit(&built)
defer delete(rendered)

json_out, _ := toml.emit_json_natural(&built)
defer delete(json_out)

// Update one value in an existing file without touching comments or layout.
// edit_scalar parses the entire source first and returns parse errors unchanged.
raw_cfg := "# Network settings\r\n[limits]\r\nthreads = 8\r\n"
updated, est := toml.edit_scalar(raw_cfg, "limits.threads", "16")
defer delete(updated)
if est == .Ok {
	fmt.println(rendered, json_out, updated)
}
```

## Official Corpus Testing

To run all 720 TOML 1.1.0 cases (218 valid + 502 invalid) from the official `toml-test` repository:

```bash
git clone https://github.com/toml-lang/toml-test /tmp/toml-test-ref
odin test encoding/toml -collection:onaz=. -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:TOML_TEST_DIR=/tmp/toml-test-ref
```

When `TOML_TEST_DIR` is unset (empty), `test_official_toml_test_1_1_corpus` logs a warning and skips; when set to an unreadable directory, the test fails.

## Files

| File | Responsibility |
| --- | --- |
| [types.odin](types.odin) | `Status`, `Kind`, `Datetime`, `Error`, `Document`, `Node`, char tables, and `core:simd` string stop scanner. |
| [arena.odin](arena.odin) | 64 KiB geometric bump `Arena` backed by explicit `runtime.Allocator`. |
| [dom.odin](dom.odin) | FNV-1a open-addressed table lookup/insertion, array growth, and public query/`seek` APIs. |
| [parse_strings.odin](parse_strings.odin) | Single-line & multiline basic/literal strings (`\e`, `\xNN`, line-ending backslash). |
| [parse_keys.odin](parse_keys.odin) | Bare, quoted, and dotted key-path parsing with depth checking. |
| [parse_datetime.odin](parse_datetime.odin) | TOML 1.1 date, local time, local datetime, and offset datetime parsing (`datetime_from_str`). |
| [parse_numbers.odin](parse_numbers.odin) | Decimal/hex/octal/binary integers, `inf`/`nan`, and `core:strconv` floats. |
| [parser.odin](parser.odin) | Main document parser (`parse`), UTF-8/BOM validation, headers, `[...]`/`{...}`, and diagnostics. |
| [emit.odin](emit.odin) | Canonical TOML `emit`, `toml-test` tagged `emit_json`, and `emit_json_natural`. |
| [build.odin](build.odin) | Stack-based `Builder` API for constructing TOML documents procedurally. |
| [edit.odin](edit.odin) | Format-preserving `edit_scalar` validating full source before splicing value spans. |
| [reflect_common.odin](reflect_common.odin) | Shared reflection field cache, custom hook types, integer/string map helpers, and error-path formatting. |
| [marshal.odin](marshal.odin) | Direct-to-buffer Go-style `marshal` / `marshal_string` / `marshal_to_builder` (custom hooks, multi-variant unions, int maps). |
| [unmarshal.odin](unmarshal.odin) | Single-pass struct-cached `unmarshal` / `unmarshal_string` with exact line/column and field-path diagnostics. |
| [unmarshal_file.odin](unmarshal_file.odin) | Native-only `unmarshal_file` (excluded on js/wasm and freestanding targets). |
| [toml_test.odin](toml_test.odin) | Unit tests covering parser, emitter, builder, editor, and `#config(TOML_TEST_DIR, "")` `toml-test` 1.1 corpus runner. |
| [marshal_test.odin](marshal_test.odin) | Round-trip, error-handling, and arena benchmark tests for `marshal` / `unmarshal`. |
| [edit_test.odin](edit_test.odin) | Focused tests for `edit_scalar` (dotted keys, AOT entries, comments, CRLF, multi-line arrays, invalid/duplicate rejection). |
| [build_test.odin](build_test.odin) | Focused tests for `Builder` value kinds, nested tables/AOTs, round-trip equality, and validation errors. |
| [limits_test.odin](limits_test.odin) | Focused tests for `max_depth` limits and N-th allocation failure recovery across `parse`, `emit`, and `Builder`. |
| [marshal_edge_test.odin](marshal_edge_test.odin) | Focused tests for enums, `bit_set`, non-string map keys, pointers, `Maybe`, unions, nested slices, and narrowing overflow line/col. |
