# onaz:encoding/codec

Shared reflection, struct-tag, nullable-unwrapping, numeric narrowing,
map-entry, hook-lookup, and error-path helpers for onaz format codecs.
Both [`encoding/toml`](../toml/README.md) and
[`encoding/yaml`](../yaml/README.md) import this package; format packages keep
their own public options, error enums, and strongly typed hook callbacks.

## Files

| File | Responsibility |
| --- | --- |
| [mar_errors.odin](mar_errors.odin) | `Unmarshal_Error` and `Unmarshal_Error_Kind`, inline zero-alloc `Path_Stack`, `unmarshal_error_path`, and `format_error_path`. |
| [mar_reflect.odin](mar_reflect.odin) | `Field_Cache` / `Struct_Field_Meta`, `parse_field_tag`, nullable and emptiness checks, sequence/map views, checked integer writes, and bit-set extraction. |
| [mar_hooks.odin](mar_hooks.odin) | Generic `find_hook_index` for format-specific hook entry slices. |

## API

```odin
import "onaz:encoding/codec"
```

### Errors and paths
- `Unmarshal_Error_Kind`: `None`, `Parse_Error`, `Io_Error`,
  `Invalid_Target`, `Type_Mismatch`, `Integer_Overflow`,
  `Unknown_Field`, `Unsupported_Type`, `Out_Of_Memory`.
- `Unmarshal_Error{kind, line, column, message, path_buf, path_len}`;
  `unmarshal_error_path(&err)` returns the inline path.
- `Path_Stack`, `path_push_key`, `path_push_index`, `path_pop`, and
  `format_error_path` build paths such as `mirrors[1].weight` without
  allocating.

### Reflection and struct tags
- `Field_Cache` (`field_cache_init`, `field_cache_destroy`,
  `field_cache_get`) caches resolved fields per `typeid` for the lifetime of
  one marshal or unmarshal operation. Each `Struct_Field_Meta` carries
  `name`, FNV-1a `hash`, `offset`, `ti`, and `omit_empty`.
- `parse_field_tag(raw_tag, key, default_name)` handles tags such as
  `yaml:"name,omitempty"` / `toml:"name,omitempty"` and `"-"`; embedded
  `using` structs are flattened while collecting fields.
- `unwrap_nullable` dereferences pointers and active union/`Maybe` variants;
  `is_empty_any` checks zero/empty values; `sequence_raw_view` exposes slice,
  dynamic-array, and fixed-array storage.

### Numbers, maps, and hooks
- `read_any_int` / `write_int_checked` read and narrow all signed/unsigned
  integer widths without truncation, returning `.Integer_Overflow` or
  `.Unsupported_Type` when needed.
- `read_bit_set_bits` reads a bit-set backing integer as `u128`.
- `collect_map_entries` extracts string-, cstring-, and integer-keyed map
  entries into `Map_KV` (with preformatted integer keys and optional sorting);
  `map_kv_key_str` returns the key text.
- `find_hook_index(entries, id)` finds the first custom-hook entry whose
  `id` matches and whose `fn` is non-nil. Format packages keep their own
  `Custom_Marshaler` / `Custom_Unmarshaler` callback signatures and entry
  structs, so the helper is monomorphized for each format's slice type.

## Allocator ownership

All helpers operate on caller-provided allocators or caller-owned structs;
`Field_Cache` owns only its temporary field lists and is destroyed with
`field_cache_destroy` before the owning operation returns. Error-path
formatting never allocates.
