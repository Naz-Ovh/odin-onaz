# onaz:encoding/yaml

Pure-Odin, dependency-free, 100% platform-independent **YAML 1.2 (Core Schema)**
parser, event-stream formatter, JSON converter, document builder, and emitter,
ported faithfully from [`cyaml`](https://github.com/andrewmd5/cyaml)
(MIT License, Copyright (c) 2025 Andrew Sampson) to idiomatic Odin.

Compiles identically across Windows, Linux, and macOS with zero OS APIs or
external dependencies.

## Features

- **YAML 1.2 Core Schema:** strict JSON superset (`~`, `null`/`Null`/`NULL`,
  `true`/`True`/`TRUE`, `false`/`False`/`FALSE`, decimal `[-+]?[0-9]+`, hex
  `0x[0-9a-fA-F]+`, octal `0o[0-7]+`, finite floats including `1.`/`.5`, special
  floats `[-+]?(.inf|.Inf|.INF)` and `.nan|.NaN|.NAN`; YAML 1.1 words like `yes`
  and non-Core casing like `tRUE` stay strings).
- **Explicit Tag Resolution:** `!!str`, `!!null`, `!!bool`, `!!int`, `!!float`,
  `!!map`, `!!seq`, verbatim `!<tag:yaml.org,2002:...>`, and `%TAG` directives
  drive `scalar_kind`, typed accessors, `to_json`, `emit`, and `unmarshal`.
  Invalid tagged values fail with `.Tag`; empty `!!map` / `!!seq` compose as
  `{}` / `[]`.
- **Full scalar & collection support:** plain (with multi-line folding),
  `'single-quoted'`, `"double-quoted"` (full YAML 1.2 escapes with strict
  `\x`/`\u`/`\U`/surrogate validation returning `.Escape`), literal `|` and
  folded `>` block scalars (CRLF normalized to `\n`), flow & block collections,
  complex `?` keys, `%YAML 1.x` / `%TAG` directives (`%YAML` major != 1
  rejected), `&anchor`/`*alias` (undefined alias fails with `.Alias` during
  `parse`), UTF-8 BOM handling without shifting line/column spans, NUL / C0
  control rejection, and multi-document `---`/`...` streams.
- **Safety & Duplicate-Key Limits:**
  - `Parse_Opts.dup_keys` (default `false`): rejects duplicate mapping keys by
    resolved Core Schema scalar value with `Error_Code.Dup_Key`.
  - `Parse_Opts.max_depth` (default `DEFAULT_MAX_DEPTH` = `1000`, `0` =
    unlimited): checked directly in the scanner and composer (`Error_Code.Limit`).
  - `Parse_Opts.max_alias_nodes` (default `DEFAULT_MAX_ALIAS_NODES` =
    `1_000_000`, `0` = unlimited): bounds total nodes visited by alias expansion
    across `parse`, `to_json`/`stream_to_json`, `resolve_aliases`, and
    `unmarshal` (`Error_Code.Limit`, zero partial output).
  - `Parse_Opts.max_size` and `max(u32)` `Span` bounds: enforced up front with
    `Error_Code.Limit`.
- **Builders, Queries & Output:** programmatic `doc_new` / `map_set` /
  `seq_push` / `node_copy` / `map_merge` / `map_sort_recursive`, canonical
  `yaml-test-suite` events (`events` / `stream_events`), JSON serialization
  (`to_json` / `stream_to_json`), YAML formatting (`emit` / `stream_emit`), and
  format-preserving `edit_scalar` (validates source & single-value replacement,
  supports 0-based sequence indexing like `items.0.port` and `l.1`).

## Usage

Import the package via the `onaz` collection:

```odin
import yaml "onaz:encoding/yaml"
```

### 1. Basic — Go-style `unmarshal` and `marshal` straight into structs

Load YAML directly into Odin structs (supporting `yaml:"name,omitempty"`, `yaml:"-"`, `&anchor`/`*alias` expansion, `null` -> `Maybe(T)`/`^T`, multi-variant unions, enums, `bit_set`, string/integer maps, readable multiline `|` block scalars, custom per-type hooks, exact failing-path errors, and explicit allocator control):

```odin
Mirror :: struct {
	url:    string,
	weight: u16,
	tls:    Maybe(bool),
}

App_Config :: struct {
	name:      string            `yaml:"name"`,
	threads:   int               `yaml:"max_connections"`,
	beta:      bool,
	secret:    string            `yaml:"-"`,            // skipped
	opt_note:  string            `yaml:"note,omitempty"`,
	mirrors:   []Mirror,
	labels:    map[string]string,
	routes:    map[u16]string,   // integer-keyed maps supported
}

src := `
defaults: &def
  url: https://mirror-a.example/files
  weight: 10
name: fast-download-manager
max_connections: 8
beta: false
labels:
  env: prod
routes:
  443: https
mirrors:
  - *def
`

// Pass an arena allocator to free all decoded strings, slices, and maps at once
arena: vmem.Arena
_ = vmem.arena_init_growing(&arena)
defer vmem.arena_destroy(&arena)
alloc := vmem.arena_allocator(&arena)

cfg: App_Config
if err := yaml.unmarshal_string(src, &cfg, yaml.UNMARSHAL_DEFAULT, alloc); err.kind != .None {
	path := yaml.unmarshal_error_path(&err)
	fmt.eprintfln("%s (line %d:%d): %s", path, err.line, err.column, err.message)
	return
}
fmt.printfln("%s (%d mirrors)", cfg.name, len(cfg.mirrors))

// Marshal any struct straight back to YAML bytes/string (multiline strings use clean | blocks)
encoded, merr := yaml.marshal_string(cfg)
defer delete(encoded)
if merr == .None {
	fmt.println(encoded)
}
```

### 2. Low-level DOM — Parse dynamic YAML and read typed scalars

For unknown schemas or preserving document comments/styles, use `parse` + `defer document_destroy(&doc)`. Always free strings returned by `scalar_string`:

```odin
src := `
name: fast-download-manager
threads: 8
beta: false
timeout: 2.5
proxy: null
`

doc, err := yaml.parse(src)
defer yaml.document_destroy(&doc)
if err.code != .None {
	fmt.eprintfln("%s: %s", yaml.error_string(err.code), err.msg)
	return
}

if name, ok := yaml.scalar_string(&doc, yaml.map_get(&doc, doc.root, "name")); ok {
	defer delete(name)
	fmt.println("name =", name)
}
threads, _ := yaml.as_int(&doc, yaml.map_get(&doc, doc.root, "threads"))
beta, _ := yaml.as_bool(&doc, yaml.map_get(&doc, doc.root, "beta"))
timeout, _ := yaml.as_float(&doc, yaml.map_get(&doc, doc.root, "timeout"))
is_no_proxy := yaml.is_null_val(&doc, yaml.map_get(&doc, doc.root, "proxy"))
fmt.printfln("threads=%d beta=%v timeout=%.1f no_proxy=%v", threads, beta, timeout, is_no_proxy)
```

### 2. Intermediate — Sequences, mappings, anchors/aliases, and multi-document streams

`resolve_aliases` expands `&anchor` / `*alias` references safely in place (rejecting cycles), and `parse_stream` reads multi-document (`---` / `...`) YAML inputs.

```odin
anchored := `
defaults: &def
  retries: 3
  verify: true
jobs:
  - name: linux
    config: *def
  - name: windows
    config: *def
`

doc, err := yaml.parse(anchored)
defer yaml.document_destroy(&doc)
if err.code != .None {
	return
}
if !yaml.resolve_aliases(&doc) {
	return
}

jobs := yaml.map_get(&doc, doc.root, "jobs")
for i in 0 ..< yaml.seq_len(jobs) {
	job := yaml.seq_get(jobs, i)
	cfg := yaml.map_get(&doc, job, "config")
	retries, _ := yaml.as_int(&doc, yaml.map_get(&doc, cfg, "retries"))
	fmt.printfln("job %d retries=%d", i, retries)
}

// Inspect any mapping's pairs in insertion order
defaults := yaml.map_get(&doc, doc.root, "defaults")
for i in 0 ..< yaml.map_len(defaults) {
	if pair, ok := yaml.map_at(defaults, i); ok {
		k, kok := yaml.scalar_string(&doc, pair.key)
		defer if kok { delete(k) }
		_ = pair.val
	}
}

// Multi-document stream
stream, serr := yaml.parse_stream("---\na: 1\n---\nb: 2\n")
defer yaml.stream_destroy(&stream)
if serr.code == .None {
	for &d in stream.docs {
		_ = yaml.map_len(d.root)
	}
}
```

### 3. Slightly complex — Construct, merge, sort, and serialize YAML & JSON

Build documents programmatically with `doc_new` + arena-pooled node constructors (`new_map`, `new_seq`, `new_string`, `new_int`, `new_bool`), merge override maps (`map_merge`), sort keys recursively (`map_sort_recursive`), and output formatted YAML (`emit`) or JSON (`to_json`).

```odin
base_doc, berr := yaml.parse("host: localhost\nport: 8080\n")
defer yaml.document_destroy(&base_doc)
if berr.code != .None {
	return
}

out_doc := yaml.doc_new()
defer yaml.document_destroy(&out_doc)

root, ok_root := yaml.new_map(&out_doc)
copied, ok_copy := yaml.node_copy(&out_doc, &base_doc, base_doc.root)
if !ok_root || !ok_copy {
	return
}
_ = yaml.map_merge(&out_doc, root, copied)

ports, _ := yaml.new_seq(&out_doc)
p1, _ := yaml.new_int(&out_doc, 80)
p2, _ := yaml.new_int(&out_doc, 443)
_ = yaml.seq_push(&out_doc, ports, p1)
_ = yaml.seq_push(&out_doc, ports, p2)

tls, _ := yaml.new_bool(&out_doc, true)
_ = yaml.map_set(&out_doc, root, "ports", ports)
_ = yaml.map_set(&out_doc, root, "tls", tls)

yaml.set_root(&out_doc, root)
yaml.map_sort_recursive(&out_doc, out_doc.root)

yaml_text, _ := yaml.emit(&out_doc)
defer delete(yaml_text)

json_text, _ := yaml.to_json(&out_doc, indent = 2)
defer delete(json_text)

// Format-preserving single-value edit (keeps comments and layout untouched; supports sequence indices like "l.1")
raw_yml := "# Service config\nserver:\n  port: 80 # HTTP\n"
edited_yml, edit_err := yaml.edit_scalar(raw_yml, "server.port", "443")
defer delete(edited_yml)
if edit_err.code == .None {
	fmt.println(edited_yml)
}
```

## Official Conformance (`yaml-test-suite`)

The test suite runner in [suite_test.odin](suite_test.odin) is opt-in via
`-define:YAML_TEST_SUITE_DIR=<checkout>`:

```sh
git clone -b data https://github.com/yaml/yaml-test-suite /tmp/yaml-test-suite-data
cd packages/onaz
odin test encoding/yaml -collection:onaz=. \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref \
  -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -define:YAML_TEST_SUITE_DIR=/tmp/yaml-test-suite-data
```

- When `YAML_TEST_SUITE_DIR` is empty, the suite test logs a warning and skips cleanly.
- When set to an unreadable directory, the test fails.
- All error cases (`error` marker) must reject (`94/94`, 100%). Valid cases verify
  canonical `test.event` output and semantic `in.json` equivalence (`307/307`
  non-skipped valid, `279/279` JSON). The emitter matches `52/52` checked
  `emit.yaml` files byte-for-byte, with one emit-only skip.

### Skipped Cases

| Case ID | Reason |
| --- | --- |
| `2JQS` | Duplicate empty keys (`: a\n: b\n`) rejected under default `dup_keys = false`. |
| `EX5H` (emit only) | Multiline plain scalars are quoted to preserve their decoded value. |

## Files

| File | Responsibility |
| --- | --- |
| [types.odin](types.odin) | Core types, chunked node pool, `Document` / `Stream` lifecycle, and errors. |
| [utf8.odin](utf8.odin) | UTF-8 decoding/validation, YAML 1.2 character classes, and escapes. |
| [numbers.odin](numbers.odin) | Core Schema integer (`0x`, `0o`, decimal) and float (`.inf`, `.nan`) scanners/parsers. |
| [doc.odin](doc.odin) | Typed accessors, builders (`doc_new`, `map_set`, `seq_push`), `node_copy`, `map_merge`, and alias resolution. |
| [scanner.odin](scanner.odin) | Buffered input cursor and token-queue state for the scanner. |
| [scanner_tokens.odin](scanner_tokens.odin) | Structural token fetchers and scanner dispatch loop. |
| [scanner_scalars.odin](scanner_scalars.odin) | Plain, single/double-quoted, and literal `|` / folded `>` block scalar scanners. |
| [parser.odin](parser.odin) | YAML 1.2 event parser state machine. |
| [composer.odin](composer.odin) | Event-to-DOM composer and public `parse` / `parse_stream` entry points. |
| [emit.odin](emit.odin) | Document and stream YAML serializers (`emit`, `emit_node`, `stream_emit`). |
| [emit_scalars.odin](emit_scalars.odin) | Scalar style heuristics, quoting, and block scalar writers. |
| [events.odin](events.odin) | Canonical `yaml-test-suite` event formatter (`events`, `stream_events`). |
| [json.odin](json.odin) | YAML 1.2 Core Schema to JSON serializer (`to_json`, `stream_to_json`). |
| [edit.odin](edit.odin) | Format-preserving `edit_scalar` splicing exact value spans. |
| [reflect_common.odin](reflect_common.odin) | Shared reflection field cache, custom hook types, integer/string map helpers, and error-path formatting. |
| [marshal.odin](marshal.odin) | Direct-to-buffer Go-style `marshal` / `marshal_string` / `marshal_to_builder` (multiline `|` blocks, unions, int maps). |
| [unmarshal.odin](unmarshal.odin) | Struct-cached, alias-expanding `unmarshal` / `unmarshal_string` / `unmarshal_file` with exact field-path diagnostics. |
| [yaml_test.odin](yaml_test.odin) | Core unit tests for scalars, collections, aliases, builder, JSON, and emitter. |
| [marshal_test.odin](marshal_test.odin) | Round-trip, anchor, error-handling, and arena benchmark tests for `marshal` / `unmarshal`. |
| [audit_test.odin](audit_test.odin) | Regression tests for Core Schema, BOM, tags, hostile input limits, round-trips, and `edit_scalar`. |
| [suite_test.odin](suite_test.odin) | Portable `yaml-test-suite` conformance runner (`YAML_TEST_SUITE_DIR`). |
