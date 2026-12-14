# onaz:encoding/toml

Pure-Odin TOML 1.1 parser, arena-backed DOM, canonical TOML/JSON emitters, procedural `Builder`, and format-preserving scalar editor, ported from [teptris](https://github.com/leptris/teptris) (Copyright (c) 2026 teptris contributors, MIT License). Cross-platform across Windows, Linux, and macOS with zero C FFI.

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
