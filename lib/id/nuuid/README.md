# onaz:id/nuuid

Pure-Odin, WASM-safe RFC 9562 / 4122 UUID package. Core construction,
inspection, parsing and formatting run on the stack with zero heap allocations;
only `to_string` allocates through the caller-supplied allocator.

Formatting and parsing use portable `core:simd` fast paths (branchless hex
conversion, hyphen shuffles, and vector validation) on hardware-SIMD targets,
with table/scalar fallbacks for WASM and non-SIMD builds. `compare`,
`timestamp_ms` and v7 composition use `u128be`/`u64be` register ops.

## Usage

```odin
import "onaz:id/nuuid"

u4 := nuuid.new_v4()
u5 := nuuid.v5(nuuid.NS_DNS, transmute([]u8)string("www.example.com"))
u7, err := nuuid.new_v7()

g: nuuid.V7_Generator
next, gerr := nuuid.v7_gen_new(&g) // strictly monotonic

buf: [nuuid.CANONICAL_LEN]u8
text, ferr := nuuid.format_into(u5, buf[:])
parsed, perr := nuuid.parse(text)
```

## API

- **Versions:** `v4_from_bytes` (version 4), `v5` (SHA-1 namespace UUID,
  version 5), `v7_from_bytes` / `v7_gen_next` (48-bit Unix ms, version 7),
  and `v8` (custom bytes, version 8). `NIL` and `MAX` are package constants;
  `NS_DNS`, `NS_URL`, `NS_OID` and `NS_X500` are the standard namespaces.
- **Inspectors:** `version`, `variant`, `is_nil`, `is_max`, `timestamp_ms`
  (v7 only) and `compare` (big-endian lexicographic order).
- **Formatting:** `format_into` (lowercase canonical), `format_upper_into`,
  `format_compact_into` (32 chars), `format_urn_into` (`urn:uuid:` prefix),
  `format_braced_into` (38 chars) and allocating `to_string`. Each
  `*_into` proc checks the destination length and returns `.Buffer_Too_Small`.
- **Parsing:** `parse` accepts 36-char canonical, 32-char compact, 38-char
  `{...}` and 45-char `urn:uuid:...` forms with case-insensitive hex and URN
  prefix. `parse_canonical` accepts only the 36-char canonical form. Malformed
  input returns `.Invalid_Length`, `.Invalid_Syntax` or `.Invalid_Hex`.
- **Monotonic v7:** `V7_Generator` uses the 12-bit `rand_a` counter to stay
  strictly monotonic across equal or backwards timestamps. On 12-bit rollover
  it increments the timestamp and resets the counter; a 48-bit timestamp
  overflow returns `.Clock_Overflow`.
- **OS helpers (`os.odin`):** `new_v4`, `new_v7` and `v7_gen_new` use
  `core:crypto.rand_bytes` and `core:time.now()`; this file is excluded from
  `js` and `freestanding` builds. `core:time.now()` and CSPRNG access live
  only there, keeping the rest of the package WASM-safe. `Rng_Pool` (zero-init
  valid) buffers 4 KiB of CSPRNG bytes for amortized bulk generation through
  `pool_new_v4`, `pool_new_v7` and `pool_v7_gen_new` with no heap allocation.

## Tests

`nuuid_test.odin` (`#+build !freestanding`, `#+build !js`) covers RFC 9562 v5
vectors, v4/v8 stamping, v7 layout and 48-bit overflow, monotonic v7 rollover
and overflow, formatting bounds, all parse forms and errors, deterministic
roundtrip fuzz and garbage rejection, OS helper smoke tests, and a
`mem.Tracking_Allocator` zero-allocation proof for the core hot paths.
