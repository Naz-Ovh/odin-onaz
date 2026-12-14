# onaz:encoding/yaml

Pure-Odin, dependency-free, 100% platform-independent **YAML 1.2 (Core Schema)**
parser, event-stream formatter, JSON converter, document builder, and emitter,
ported faithfully from [`cyaml`](https://github.com/andrewmd5/cyaml)
(MIT License, Copyright (c) 2025 Andrew Sampson) to idiomatic Odin.

Compiles identically across Windows, Linux, and macOS with zero OS APIs or
external dependencies.

## Features

- **YAML 1.2 Core Schema:** strict JSON superset (`null`/`~`, `true`/`false`,
  decimal/hex `0x`/octal `0o` integers, floats including `.inf`/`-.inf`/`.nan`,
  while keeping YAML 1.1 words such as `yes`/`no`/`on`/`off` as strings).
- **Full scalar & collection support:** plain (with multi-line folding),
  `'single-quoted'`, `"double-quoted"` (full YAML 1.2 escapes and line
  continuations), literal `|` and folded `>` block scalars (`-`/`+`/clip
  chomping and explicit indentation), flow & block collections, complex `?`
  keys, `%YAML`/`%TAG` directives, `&anchor`/`*alias` with cycle detection, and
  multi-document `---`/`...` streams.
- **Builders, Queries & Output:** programmatic `doc_new` / `map_set` /
  `seq_push` / `node_copy` / `map_merge` / `map_sort_recursive`, canonical
  `yaml-test-suite` events (`events` / `stream_events`), JSON serialization
  (`to_json` / `stream_to_json`), and YAML formatting (`emit` / `stream_emit`).
