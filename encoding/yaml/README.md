# onaz:encoding/yaml

Pure-Odin, dependency-free, platform-independent **YAML 1.2 (Core Schema)**
parser, flat DOM tree, on-demand value access, YAML emitter (canonical or
style-preserving), canonical event-stream formatter, and JSON converter.

The design follows rapidyaml (MIT, Copyright (c) biojppm): one flat node
array linked by indices, zero-copy scalar views, no token queue, line-at-a-time
scanning, an explicit state stack, and filtering only when a scalar actually
needs unescaping or folding. The hot plain-scalar path uses `core:simd` for
bulk byte scanning and `core:bytes` index functions for line ends.

## API

```odin
import yaml "onaz:encoding/yaml"

tree, err := yaml.parse(src, yaml.OPTS_DEFAULT, allocator)
defer yaml.tree_destroy(&tree)
if err.code != .None {
    // err.line, err.col, err.offset, err.code, err.msg
}
```

- `parse(src, opts := OPTS_DEFAULT, allocator := context.allocator) -> (Tree, Error)`
  parses a whole stream (all `---`/`...` documents).
- `tree_destroy(t)` frees the flat node array, per-document metadata, tag
  directives, complex-key side nodes, and filtered scalar chunks.
- **Source lifetime:** `Tree` borrows `src`. Scalar views returned by
  `key_text`/`val_text`/`tag_text`/`anchor_text` point into `src` or into
  tree-owned filtered storage; keep both `src` and the `Tree` alive while
  reading them.
- **Documents:** `doc_count(t)`, `doc_root(t, i)`.
- **Nodes:** `Node_Id` is a `distinct u32` index; `NO_NODE` is 0. One flat
  `Node` holds a whole map key/value pair (or a sequence/root value), with
  links `first_child`, `next_sibling`, and scalar views `key_text`, `val_text`,
  `tag_text`, `anchor_text`, plus `alias_target`, `node_pos`, `node_kind`,
  `child_count`, `find_key`.
- **Values on demand** (never resolved during `parse`): `scalar_kind`
  (`.Null`, `.Bool`, `.Int`, `.Float`, `.String`), `as_bool`, `as_int`,
  `as_uint`, `as_float`, and `is_null`.
- **Output:** `events(t, allocator)` emits exact yaml-test-suite `test.event`
  format; `to_json(t, allocator)` emits compact JSON (single document as its
  value, multiple documents as an array).

### Options and errors

`Parse_Opts{allow_dup_keys, max_depth, max_alias_nodes, max_size}`; defaults:
`false`, `1000`, `1_000_000`, `0` (no size limit).

`Error{code, line, col, offset, msg}` uses `.None` for success. Error codes
include `Syntax`, `Indent`, `Escape`, `Anchor`, `Alias`, `Tag`, `Dup_Key`,
`Limit`, and `No_Mem`, always positioned at the failing 1-based line/column
and byte offset.

### YAML 1.2 Core Schema rules

- Bools: only `true|True|TRUE` and `false|False|FALSE`.
- Nulls: only `null|Null|NULL|~` and empty plain values.
- Integers: `[-+]?[0-9]+`, `0o[0-7]+`, `0x[0-9a-fA-F]+` (`017` is 17,
  `+12` is 12).
- Floats: `1.`, `.5`, exponents, `[-+]?.inf` (`.inf/.Inf/.INF`), `.nan`.
- `yes`, `no`, `on`, `off` remain strings.
- Explicit tags win (`!!str 123` is a string; `!!int abc` fails with `.Tag`);
  `%TAG` handles and verbatim `!<tag:yaml.org,2002:...>` tags are resolved.
- Duplicate keys fail with `.Dup_Key` unless `allow_dup_keys` is set, using
  linear comparisons for small maps and open-addressed hashing beyond 16 keys.
- UTF-8 BOM at stream start or before `---` is skipped without shifting line
  or column numbers; CRLF is normalized in block scalars and folding.
- Rejections: undefined aliases, empty anchors/aliases, NUL and C0 controls
  (plus DEL), invalid escapes/surrogates, tabs used as indentation, `%YAML`
  major versions other than 1, and nesting/alias/size limits (`.Limit`).

## Emitting YAML

```odin
text, ok := yaml.emit(&tree, yaml.EMIT_DEFAULT, allocator)
defer delete(text, allocator)
```

- `emit(t, opts := EMIT_DEFAULT, allocator := context.allocator) -> (string, bool)`
  writes every document in `Tree` as YAML text. Returns `false` for a nil tree
  or allocation failure; the returned string is owned by the caller.
- `Emit_Opts{indent: u8, style: Emit_Style}` configures formatting. `indent`
  is the number of spaces per indentation level (default `2`). `style` is
  `Emit_Style.Canonical` (default) or `Emit_Style.Preserve`.
- `Emit_Style` selects between `Canonical`, which matches the reference
  emitter's canonical output, and `Preserve`, which keeps the source tree's
  styles, flow/block choices, scalar spellings, and document markers.
- `EMIT_DEFAULT` is `Emit_Opts{indent = 2, style = .Canonical}`.

Behaviour: `Preserve` keeps scalar styles (`Plain`, `Single`, `Double`,
`Literal`, `Folded`), block chomping/indent indicators inferred from the
decoded value, flow and block collections, empty collections (`[]`, `{}`),
document markers, `%YAML` directives, tags (with `%TAG` handles expanded to
`!<...>`), anchors/aliases, and complex keys (`? `). `Canonical` converts
non-empty flow collections to block style, quotes structurally ambiguous plain
scalars (including `---word`/`...word`, empty or trailing-space block scalars
as double quotes), applies the reference document-start rules for tabs, flow
roots, and block-scalar conversions, and writes `--- null` for an empty root
document whose YAML directive is suppressed. Both modes preserve values, tags,
anchors, aliases, structure, and multiple documents, and are covered by the
suite's round-trip checks (canonical event comparison normalises only flow,
scalar-style, and document-marker tokens; two cases where the reference
`--- null` output changes the empty root value are listed with reasons in the
canonical round-trip skip table). `emit` borrows the tree/source only for the
duration of the call.

## Marshal and unmarshal

Go-style decoding straight into structs, and encoding from them, on top of the
same parser. Struct tags use `yaml:"name"`, `yaml:"name,omitempty"`, and
`yaml:"-"`; the shared reflection, tag, and error-path helpers live in
[`encoding/codec`](../codec/README.md), which `encoding/toml` also uses.

```odin
Cfg :: struct {
	name:  string,
	port:  u16,
	tags:  []string,
	inner: Inner `yaml:"inner"`,
}

cfg: Cfg
if err := yaml.unmarshal_string(src, &cfg, yaml.UNMARSHAL_DEFAULT, arena_alloc); err.kind != .None {
	path := yaml.unmarshal_error_path(&err) // e.g. "inner.a"
	// err.line, err.column, err.message
}
out, merr := yaml.marshal_string(cfg, yaml.MARSHAL_DEFAULT, allocator)
```

- **Entry points:** `unmarshal(data, &v)`, `unmarshal_string`, `unmarshal_file`;
  `marshal(v) -> ([]byte, Marshal_Error)`, `marshal_string`,
  `marshal_to_builder`.
- **Types:** integers with range checks (`.Integer_Overflow`), floats
  (`.inf`, `.nan`), bools, strings, enums by name, structs, slices, dynamic
  and fixed arrays, `map[K]V`, `Maybe(T)`, pointers (`null` gives `nil`),
  unions, and bit sets. Aliases are always expanded, within the parser's
  alias budget.
- **`Unmarshal_Options`:** `disallow_unknown_fields`, `max_depth`,
  `custom_unmarshalers` (`proc(tree: ^Tree, node: Node_Id, dst: any, alloc)`),
  and `max_alias_nodes` (overrides `Parse_Opts.max_alias_nodes` when non-zero).
- **`Marshal_Options`:** `use_enum_names` (default `true`), `sort_maps_by_key`,
  `omit_empty_all`, `indent` (default `2`), and `custom_marshalers`. Strings
  that would read back as another type (`"true"`, `"1"`, `"null"`, leading
  spaces, `#`, `- `) are quoted, and multi-line strings use literal blocks, so
  a marshal then unmarshal round trip gives back the same value.
- **Errors:** `Unmarshal_Error{kind, line, column, message}` with kinds
  `Parse_Error`, `Io_Error`, `Invalid_Target`, `Type_Mismatch`,
  `Integer_Overflow`, `Unknown_Field`, `Unsupported_Type`, `Out_Of_Memory`;
  `Marshal_Error` is `Unsupported_Type`, `Invalid_Key`, or `Out_Of_Memory`.
- Pass an arena allocator to `unmarshal` so every decoded string, slice, and
  map is freed in one call. Tests live in `mar_marshal_test.odin`.

## Format-preserving scalar editing

```odin
import yaml "onaz:encoding/yaml"

edited, err := yaml.edit_scalar(src, "server.port", "443", allocator)
if err.code == .None {
    // `edited` is owned by allocator; only the target scalar bytes changed.
}
```

- `edit_scalar(src, keypath, replacement: string, allocator := context.allocator) -> (string, Error)`
  replaces one scalar value in the text of `src`, returning new text owned by
  `allocator`. `keypath` is dot-separated; map keys match exact text and
  sequence items use 0-based indices (`servers.1.port`). Quoted keypath
  segments are accepted.
- `src` must parse cleanly with `OPTS_DEFAULT`, so syntax errors and duplicate
  keys are returned as errors. `keypath` misses and out-of-range indices return
  `.Syntax` with a descriptive message.
- `replacement` must be exactly one scalar or one flow node, parsed from its
  own bytes. Structure-adding, node-less, or malformed replacements such as
  `"x\ny: 2"`, `"[1,"`, `"1, c: 3"`, `"# x"`, `"   "`, or block scalars are
  rejected; explicit nulls such as `"~"` and `"null"` are allowed.
- Targets may be plain, single/double quoted, multiline plain, or block (`|`/`>`)
  scalars in block or flow context, including implicit empty values. Only the
  value span is replaced: comments, indentation, quoting elsewhere, anchors,
  tags, flow layout, CRLF endings, other bytes, document count, and structure
  are preserved and revalidated by reparsing.
- Tests in `edit_test.odin` cover CRLF, flow maps/sequences, block scalars,
  no-trailing-newline input, anchors/tags, BOM, multi-doc input, missing paths,
  out-of-range indices, duplicate keys, parse errors, node-less replacements,
  and injection rejection.

## Tests

```sh
odin test encoding/yaml -collection:onaz=. -define:YAML_TEST_SUITE_DIR=/tmp/yaml-test-suite-data
```

With the suite checkout, the runner reports error=94/94, valid=307/308
(2JQS skipped because duplicate empty keys are rejected by default), and
json=279/279. Without the define it logs a "suite skipped" warning. Regression
tests in `audit_test.odin` and `yaml_test.odin` cover every required behaviour.
