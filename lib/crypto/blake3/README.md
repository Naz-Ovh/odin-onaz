# onaz:crypto/blake3

BLAKE3 in pure Odin, bit-exact with the official implementation. One-shot,
keyed, derive-key, streaming and extendable output (XOF) with seek. No C, no
allocation, no hidden threads.

## API

```odin
import blake3 "onaz:crypto/blake3"

digest := blake3.hash(data)                      // [32]u8
keyed  := blake3.keyed_hash(key, data)           // key: [32]u8
derived := blake3.derive_key("ctx string", data) // [32]u8

blake3.hash_xof(data, out)                       // caller-sized XOF
blake3.hash_xof(data, out, seek)                 // seek in bytes
blake3.keyed_hash_xof(key, data, out, seek)
blake3.derive_key_xof("ctx string", data, out, seek)

ctx: blake3.Context    // zero value is a valid empty unkeyed message
blake3.init(&ctx)      // optional reset
blake3.init_keyed(&ctx, key)
blake3.init_derive_key(&ctx, "ctx string")
blake3.update(&ctx, part1)
blake3.finalize(&ctx, out, seek) // does not consume ctx
blake3.finalize_digest(&ctx)     // [32]u8
blake3.reset(&ctx)
```

- `Digest` is `[32]u8`, `Key` is `[32]u8`.
- `DIGEST_SIZE` (32), `KEY_SIZE` (32), `BLOCK_SIZE` (64), `CHUNK_SIZE` (1024).
- `finalize` does not consume the state, so more input may follow and
  repeated calls return the same output. `nil` contexts are ignored.
- One-shot calls take a direct path without a Context: a single chunk chains
  its blocks directly, and larger inputs use `compress_subtree_to_parent_node`
  and emit root output from the parent node, like the official `hash()`.

## CPU features

- **x86-64**: 8-lane AVX2 `hash_many` and 4-lane 128-bit `hash_many`, selected
  at run time with `core:sys/info.cpu_features()` (CPUID and XGETBV). Single
  block compression uses an SSE4.1 row-wise path when available, then the
  portable SSSE3/NEON/WASM row-wise path, else scalar.
- **arm64 / arm32**: 4-lane NEON when `core:simd` hardware SIMD is enabled
  (ARMv8 NEON baseline); scalar otherwise.
- **WASM**: 4-lane 128-bit when built with `simd128` enabled (for example
  `-target-features:simd128`), scalar otherwise.
- **Other targets**: scalar fallback.

Dispatch uses compile-time `when` branches and runtime capability checks, no
procedure-pointer tables, and no `foreign` code. Writes are endian-correct on
big-endian targets; SIMD acceleration of raw byte loads is little-endian only.

## Files

| File | Purpose |
| --- | --- |
| `blake3.odin` | Context, chunk/tree logic, update, finalize, reset. |
| `api.odin` | One-shot hash, keyed, derive-key and XOF entry points. |
| `compress.odin` | Scalar compression, message schedule, endian helpers. |
| `row128.odin` | Portable 4-lane row-wise single-block compression. |
| `row128_x86.odin` | x86 SSSE3/SSE4.1 row-wise single-block compression. |
| `simd128.odin` | Portable 4-lane `hash_many` (SSE2/NEON/WASM). |
| `avx2.odin` | 8-lane AVX2 `hash_many` (`#+build amd64`). |
| `avx2_rows.odin` | Row-wise AVX2 for 2-input tails (`#+build amd64`). |
| `dispatch.odin` | Runtime feature detection and backend selection. |
| `blake3_vectors_test.odin` | Official 1.8.9 test vectors (SHA-256 named). |
| `blake3_test.odin` | Scalar reference differential, splits, XOF seek, lanes. |

The official test vectors come from BLAKE3 1.8.9
(`test_vectors/test_vectors.json`, SHA-256
`dcb91ea8accc77e6d6e632af7cdc1a99a9f3ae78cf648da595c7d064db32f624`).
