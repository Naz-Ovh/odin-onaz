# onaz:valo

Pure-Odin, zero-reflection Valibot-style pipe validation and single-pass parsing
for Odin data. Target binding is compile-time generic (`v.field`), JSON is
streamed directly over `onaz:encoding/njson` `Cursor` with no DOM, and the batch
driver fans work across OS threads when the measured crossover says it pays.

```odin
import v "onaz:valo"

User :: struct {
	name:  string,
	email: string,
	age:   i32,
	tags:  []string,
}

u: User
fields := [4]v.Field{
	v.field("name", &u.name, .Required, .Trim, v.min(3), v.max(64)),
	v.field("email", &u.email, .Required, .Email),
	v.field("age", &u.age, .Required, v.range(0, 120)),
	v.field("tags", &u.tags, .Required, v.each_str(.Trim, v.min(1))),
}

src := `{"name":" Ada ","email":"ada@example.com","age":30,"tags":["go"]}`
r := v.parse_json(transmute([]u8)src, fields[:])
defer v.report_destroy(&r)
if !r.ok {
	for issue in r.issues {
		// issue.path, issue.code, issue.message
	}
}
```

The Valibot-style pipe reads left to right: `.Required`, `.Trim`, `.Email`,
`.Positive`, `.Finite`, and parameterized steps like `v.min`, `v.max`,
`v.range`, `v.exact_len`, `v.one_of`, `v.each_str` all live inline in the field
spec on the stack. `v.validate(fields[:])` validates already-bound in-memory
structs; `v.parse_json` / `v.parse_kv` parse and bind in one pass.

## Custom error messages

* **Step messages:** trailing message arguments (`v.min(3, "too short")`) and
  shortcuts (`v.required("need it")`, `v.email("bad email")`, `v.url(...)`,
  `v.uuid(...)`).
* **Pipe message override:** `v.msg("...")` replaces the previous step's
  message; `v.type_msg("...")` overrides wrong-type errors.
* **Global formatting:** `v.Options{format_msg = proc(issue: v.Issue, user_data: rawptr) -> string {
	return ...
}}` is called for issues that have no per-step message. `user_data` is
  passed through untouched.

## Supported types

* Scalars: `string`, `bool`, all signed widths (`i8`, `i16`, `i32`, `i64`,
  `int`), all unsigned widths (`u8`, `u16`, `u32`, `u64`, `uint`), `f32`, `f64`.
* Collections: slices (`[]T`), dynamic arrays (`[dynamic]T`), fixed arrays
  (`[N]T`), nested objects (`v.object`), and struct slices/arrays bound with a
  per-item proc via `v.array_of` / `v.array_of_dyn`.
* Pure-data rules: targetless constructors for validation without a target
  struct: `v.str`, `v.bool_rule`, `v.i8_rule` .. `v.i64_rule`,
  `v.int_rule`, `v.u8_rule` .. `v.u64_rule`, `v.uint_rule`, `v.f32_rule`,
  `v.f64_rule`, `v.array_str`, `v.array_i64`, `v.array_u64`, `v.array_f64`,
  `v.array_bool`, `v.object`. `v.Rule` is an alias of `v.Field` with a nil
  target.
* Zero reflection: no struct tags, no `core:reflect`; `v.field` uses compile-
  time `where intrinsics.type_is_*` overloads.

## Modes (`v.Options.flags`)

* `.Fail_Fast` — stop at the first issue. The default (no flags) collects all
  issues; there is no separate `.Collect_All` flag in the current API.
* `.Strict` — reject unknown object/key-value fields with `.Unknown_Field`.
* `.Coerce` — opt-in string-to-scalar coercion for JSON/KV input.
* `.Rune_Len` — string length steps count UTF-8 codepoints instead of bytes.

## Three-layer architecture

* **Layer 0 — raw primitives:** contextless, zero-allocation checks and
  transforms: `is_email`, `is_uuid`, `is_url`, `is_ipv4`, `is_ipv6`,
  `is_date_iso`, `is_rfc3339`, `is_slug`, `is_semver`, `trim`, `to_lower_into`,
  `to_upper_into`, `narrow_*`.
* **Layer 1 — sans-I/O zero-alloc engine:** `parse_json_into`,
  `validate_json_into`, `validate_into`, `parse_kv_into`, `parse_lookup_into`,
  and the `run_*_pipe` runners. The caller owns the `issues` buffer and optional
  `scratch` bytes, so the hot path allocates nothing and is WASM-safe.
* **Layer 2 — ergonomics and OS threads:** `parse_json`, `validate`, `parse_kv`,
  `parse_lookup` return allocator-owned `Report`s with `report_destroy`.
  `v.Pool` (`pool_init`, `pool_destroy`) drives `validate_batch`,
  `parse_ndjson_batch`, `parse_json_array_batch`, and `validate_batch_mt`;
  batches below the auto thresholds stay single-core and never touch workers.
  Pool/batch files are excluded on `js` and `freestanding` targets. Defaults are
  `min_items = 128`, `min_bytes = 4096`, `min_shard_items = 32`, calibrated from
  the release sweep below (first parallel row where multicore wins is 128 items
  for all three batch ops).

* **JSON Schema export:** `onaz:valo/schema_export` writes these rules as a JSON Schema (draft 2020-12) and lists what a schema cannot say.

## Measured release benchmark

`tools/bench_valo` on Linux amd64, Intel Core i3-10100 @ 3.60 GHz (4 cores / 8
threads, pool workers = 8), Odin `dev-2026-12-nightly`, built with
`-o:speed -lto:thin`:

| Layer 0 primitive | ns/op | M ops/s |
| --- | ---: | ---: |
| `is_email` | 32.24 | 31.01 |
| `is_uuid` | 24.35 | 41.06 |
| `is_url` | 35.72 | 27.99 |
| `is_ipv4` | 10.72 | 93.31 |
| `is_date_iso` | 7.69 | 130.12 |
| `is_rfc3339` | 15.17 | 65.90 |
| `is_semver` | 14.89 | 67.15 |
| `trim` | 3.35 | 298.28 |
| `to_lower_into` | 5.60 | 178.58 |

Single-object JSON (161 B, 9 fields, same payload and struct):

| Row | ns/op | MB/s |
| --- | ---: | ---: |
| `parse_json_into` (0-alloc) | 1307 | 117.45 |
| `parse_json` (allocator path) | 1387 | 110.69 |
| `validate_json_into` (0-alloc rules) | 1297 | 118.37 |
| `validate_json_into` bad payload, collect-all | 1312 | 90.13 |
| `validate_json_into` bad payload, `.Fail_Fast` | 130.5 | 906.13 |
| `njson.unmarshal` (arena baseline) | 1230 | 124.84 |

In-memory zero-alloc: `validate_into` 176.2 ns/op (5.68 M ops/s);
`parse_kv_into` 419.9 ns/op (2.38 M ops/s).

Multicore sweep (`pool = nil` vs default `v.Pool`, speedup):

| Items | `validate_batch` | `parse_ndjson_batch` | `parse_json_array_batch` |
| ---: | ---: | ---: | ---: |
| 64 | 0.98x | 1.00x | 1.01x |
| 128 | 1.31x | 1.65x | 1.56x |
| 256 | 2.14x | 2.60x | 2.12x |
| 1024 | 2.94x | 3.35x | 2.73x |
| 65536 | 3.63x | 3.88x | 2.85x |

All three ops first beat single-core at 128 items (4 shards); 64 items stay on
the single-core path by threshold.

## Targets

Native `linux_amd64`, `windows_amd64`, and `darwin_arm64`, plus `js_wasm32` for
the pure layers (`just check-wasm`). Layer 2 OS-thread pooling is native-only.
