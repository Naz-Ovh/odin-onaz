# onaz:id/ulid

Pure-Odin, WASM-safe ULID implementation: a 48-bit Unix millisecond
timestamp plus 80-bit entropy, encoded as 26 Crockford Base32 characters.
Core operations are zero-allocation and never touch an OS API; only
`to_string` allocates.

## Usage

```odin
import "onaz:id/ulid"

u, err := ulid.new()                    // CSPRNG + current Unix ms
if err != .None {
	// handle error
}
buf: [ulid.ENCODED_LEN]u8
text, ferr := ulid.encode_into(u, buf[:])
parsed, perr := ulid.parse(text)

g: ulid.Generator
next, gerr := ulid.gen_new(&g)          // monotonic across calls
```

## Layout and ordering

Bytes `0..5` are the 48-bit big-endian Unix millisecond timestamp; bytes
`6..15` are the 80-bit big-endian randomness. `from_parts` rejects
timestamps above `MAX_TIMESTAMP_MS` with `.Clock_Overflow`. `from_bytes`
and `to_bytes` convert raw 16-byte values for UUID interop. `compare`
orders by big-endian bytes, matching the lexicographic order of encoded
strings.

## Encoding and parsing

Encoding uses the Crockford Base32 `ALPHABET`, so `NIL` encodes as
`"00000000000000000000000000"` and `MAX` as
`"7ZZZZZZZZZZZZZZZZZZZZZZZZZ"`. Both parsers reject wrong lengths
(`.Invalid_Length`), unknown characters (`.Invalid_Character`), and a
first value above `7` (`.Overflow`).

On hardware-SIMD targets (`simd.HAS_HARDWARE_SIMD`), encoding and parsing
use portable `core:simd` nibble-table and bit-pack fast paths; a scalar LUT
fallback remains for other targets. `compare`, `timestamp_ms`, `from_parts`,
and `gen_next` use `u128be` register arithmetic, with a single-byte
increment fast path in `gen_next`.

- `parse` accepts uppercase, lowercase, and `I`/`i`/`L`/`l` as `1`,
  `O`/`o` as `0`.
- `parse_strict` accepts only exact uppercase `ALPHABET` characters.

## Monotonic generation

`gen_next(g, unix_ms, rand_bytes)` starts a fresh ULID when the generator
has no prior value or `unix_ms` moves forward. On the same millisecond or
a clock rollback, it increments the previous ULID's 80-bit entropy by one
in big-endian order. If all entropy bytes are `0xff`, it returns
`.Overflow` without mutating `g.last`. `new` and `gen_new` in `os.odin`
supply the CSPRNG bytes and current Unix milliseconds.

For high-throughput callers, `Rng_Pool` buffers 4096 CSPRNG bytes and
refills on demand. Its zero value is valid. `pool_new(&pool)` and
`pool_gen_new(&pool, &g)` amortize system entropy calls without allocating.

## Tests

Tests live in `ulid_test.odin` (`#+build !freestanding`, `#+build !js`)
and cover layout, spec vectors, strict and tolerant Crockford parsing,
monotonic carry and overflow, clock rollback, lexicographic ordering, OS
helpers, exhaustive SIMD-vs-scalar byte/character equivalence, `Rng_Pool`,
and a `mem.Tracking_Allocator` zero-allocation proof for all hot paths.
