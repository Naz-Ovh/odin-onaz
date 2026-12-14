# onaz:encoding/toml

Pure-Odin TOML 1.1 parser, arena-backed DOM, canonical TOML/JSON emitters, procedural `Builder`, and format-preserving scalar editor, ported from [teptris](https://github.com/leptris/teptris) (Copyright (c) 2026 teptris contributors, MIT License). Cross-platform across Windows, Linux, and macOS with zero C FFI.

## Usage

Import the package via the `onaz` collection:

```odin
import toml "onaz:encoding/toml"
```

### 1. Basic — Parse a config and read typed values

```odin
src := `
name = "fast-download-manager"
max_connections = 8
resume = true
`

doc, st := toml.parse(src)
defer toml.document_destroy(&doc)
if st != .Ok {
	err := toml.document_error(&doc)
	fmt.eprintfln("line %d:%d: %s", err.line, err.column, err.message)
	return
}

root := toml.document_root(&doc)
name, _ := toml.as_string(toml.table_get(root, "name"))
conns, _ := toml.as_int(toml.table_get(root, "max_connections"))
resume, _ := toml.as_bool(toml.table_get(root, "resume"))
fmt.printfln("%s conns=%d resume=%v", name, conns, resume)
```

### 2. Intermediate — Dotted `seek`, arrays of tables, and TOML 1.1 features

Supports dotted-path lookups (`seek`), iterating tables/arrays, multiline inline tables with comments & trailing commas, `\e` / `\xNN` escapes, and TOML 1.1 optional-seconds datetimes (`07:32`, `1979-05-27 07:32-05:00`). Note that unescaped keys and plain single-line strings slice `src`, so keep `src` alive while `doc` is used.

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

// Update one value in an existing file without touching comments or layout
raw_cfg := "# Network settings\r\n[limits]\r\nthreads = 8\r\n"
updated, est := toml.edit_scalar(raw_cfg, "limits.threads", "16")
defer delete(updated)
if est == .Ok {
	fmt.println(rendered, json_out, updated)
}
```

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
| [edit.odin](edit.odin) | Format-preserving `edit_scalar` splicing exact value spans. |
| [toml_test.odin](toml_test.odin) | Unit tests covering parser, emitter, builder, editor, and `toml-test` 1.1 fixtures. |
