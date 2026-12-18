# Next-Wave Plan: Standard IDs, Cache, Deflate, Regex, HTML5, CBOR/WebAuthn & HTTP/2

Status: active build on `main` (starting with Wave A: ID packages). Created 2026-12-18.

## Core Rules

- **Collision-free naming (`n`-prefix):** Any package whose name collides with Odin `core:` (or is likely to) uses the `n` prefix per `.agents/memory/naming.md`:
  - `id/nuuid` (`core:encoding/uuid`), `text/nregex` (`core:text/regex`), `compress/ndeflate` (`core:compress/{deflate,gzip,zlib}`), `text/nhtml` (future-proof against `core:*/html`), `encoding/ncbor` (`core:encoding/cbor`).
- **Sans-I/O & zero-alloc hot paths:** Core generation, parsing, formatting, matching, and state machines use caller-owned buffers and explicit inputs (`now_ms`, `rng_bytes`), with thin convenience wrappers for OS CSPRNG/time behind `#+build !js` where needed.
- **WASM-safe where pure:** Register every pure package in `WASM_PKGS` (`tools/gate/main.odin`) and verify `just check-wasm`.
- **Two API tiers:** Low-level deterministic/caller-buffer procs (zero heap alloc) + high-level convenience helpers (OS CSPRNG/clock or allocator-backed).
- **Done bar:** Strict vet gate (`just check`), leak-free tests (`just test` with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), cross-checks (`just check-cross`), `just check-wasm` for pure packages, release (`-o:speed`) benchmarks beating stdlib/C/Rust baselines, and concise package `README.md`.

---

## Wave A — Standard ID Packages (`onaz:id/*`)

1. **`id/nuuid`** (`lib/id/nuuid`, `package nuuid`) — RFC 9562 / 4122 UUIDs (v4, v5, v7 monotonic, v8, Nil/Max).
   - 16-byte value type `Uuid :: [16]u8`; `Uuid{}` is valid Nil.
   - Zero-alloc canonical 36-byte (`xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`) & compact 32-byte hex formatting/parsing with SIMD/LUT hot paths (targeting faster than `core:encoding/uuid` and Rust `uuid`).
   - Explicit caller-owned `V7_Generator` (48-bit Unix ms + monotonic 12-bit sub-ms counter + random bits, clock-rollback safe) plus `v4_from_bytes`, `v7_from_bytes`, `v5(ns, name)`, `v8(data)`.
   - Native OS convenience wrappers (`new_v4`, `new_v7`) in `os.odin` (`#+build !js`), keeping the core 100% WASM-safe.
   - Raw 16-byte interoperability with `onaz:id/ulid`.
2. **`id/ulid`** (`lib/id/ulid`, `package ulid`) — ULID specification (48-bit Unix ms timestamp + 80-bit entropy, 26-char Crockford Base32).
   - 16-byte value type `Ulid :: [16]u8`; lexicographically sortable in both raw bytes and 26-char ASCII string form.
   - Zero-alloc SIMD/LUT Crockford Base32 encode/decode (canonical uppercase output; case-insensitive decode with `I/L->1`, `O->0` tolerant mode + strict mode; overflow validation on first char `<= '7'`).
   - Explicit caller-owned `Generator` for monotonic same-millisecond 80-bit increments with overflow error (never silent wrap).
   - Native OS convenience wrappers (`new`, `next`) in `os.odin` (`#+build !js`).
   - Direct 16-byte conversion helpers to/from UUID bytes (`from_bytes` / `to_bytes`).
3. **`id/nanoid`** (`lib/id/nanoid`, `package nanoid`) — URL-safe NanoID (default 21 chars from `_-0-9A-Za-z`) and custom-alphabet generator.
   - Unbiased bitmask rejection sampling (no modulo bias), single-pass fast path for power-of-two alphabets (including the 64-char default alphabet using SIMD/6-bit packing).
   - Zero-alloc caller-buffer API (`generate_into`, `generate_custom_into`) + deterministic entropy-slice API (`from_entropy`, `from_entropy_custom`) for sans-I/O and WASM.
   - Native OS convenience wrappers (`new`, `new_len`, `new_custom`) in `os.odin` (`#+build !js`).
4. **Benchmarks & Gate Wiring** — `tools/bench_id` comparing `nuuid`, `ulid`, `nanoid` against `core:encoding/uuid`, plus `WASM_PKGS` and root `README.md` updates.

---

## Wave B — Cache & Compression

5. **`cache`** (`lib/cache`, `package cache`) — Bounded-RAM S3-FIFO / W-TinyLFU in-memory cache.
   - Flat contiguous slot storage, generational handles, strict entry/byte ceiling, scan-resistant S3-FIFO eviction, caller-supplied monotonic TTLs (`now_ns`), zero allocations on hits, WASM-safe.
6. **`compress/ndeflate`** (`lib/compress/ndeflate`, `package ndeflate`) — Pure-Odin `libdeflate`-style SIMD raw Deflate, Zlib, and Gzip decoder & encoder.
   - Fast table-driven Huffman decode, SIMD matchfinder/hash-chain encoder, CRC32/Adler32 fast paths, WASM-safe core, benchmarked vs `core:compress/*` and `libdeflate`.

---

## Wave C — Text & Web Primitives

7. **`text/nregex`** (`lib/text/nregex`, `package nregex`) — Linear-time SIMD regex engine (RE2 / Rust `regex-automata` architecture).
   - Guaranteed `O(n)` matching (ReDoS-proof): SIMD literal prefilter + bounded-RAM lazy DFA + PikeVM fallback, zero-alloc match calls, WASM-safe.
8. **`text/nhtml`** (`lib/text/nhtml`, `package nhtml`) — Streaming HTML5 tokenizer, CSS selector rewriter (`lol-html` style), and XSS sanitizer.
   - Zero-DOM sans-I/O pull/callback tokenizer, safe allowlist sanitizer paired with `onaz:text/markdown` and `onaz:ono`, WASM-safe.

---

## Wave D — Binary Encoding, Passkeys & HTTP/2

9. **`encoding/ncbor`** (`lib/encoding/ncbor`, `package ncbor`) — Zero-copy streaming RFC 8949 CBOR cursor/encoder (deterministic canonical encoding for CTAP2/COSE, WASM-safe).
10. **`crypto/webauthn`** (`lib/crypto/webauthn`, `package webauthn`) — Sans-I/O FIDO2 / WebAuthn passkey registration & assertion verification over `encoding/ncbor` + `encoding/njson` + `core:crypto` (ES256, EdDSA, RS256), WASM-safe.
11. **`net/http2`** (`lib/net/http2`, `package http2`) — Sans-I/O HTTP/2 framing, HPACK header compression, flow control, and stream multiplexing + `net/loop` driver, laying the foundation for pure-Odin gRPC over `encoding/protobuf`.
