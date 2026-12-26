# onaz:id/nanoid

Pure-Odin, WASM-safe NanoID generator. The core maps caller-supplied
entropy to IDs without allocating and without modulo bias; OS helpers read
entropy from the CSPRNG into a fixed stack buffer.

## Core API

```odin
import "onaz:id/nanoid"

alpha, err := nanoid.alphabet_init(nanoid.DEFAULT_ALPHABET)
dst: [21]u8
id, err := nanoid.from_entropy_into(dst[:], entropy)
custom: [10]u8
id, consumed, err := nanoid.from_entropy_custom_into(custom[:], alpha, entropy)
step := nanoid.recommended_step(64, 21)
ok := nanoid.is_valid_default(id)
ok = nanoid.is_valid_custom(id, alpha)
```

- Default alphabet is the 64-char URL-safe set (`_-0-9a-zA-Z`) with SIMD
  16-byte mapping/validation fast paths when `core:simd` has hardware SIMD,
  and scalar fallbacks otherwise.
- `alphabet_init` accepts `2..256` unique-or-repeated byte characters,
  precomputes a bitmask and a power-of-two flag. Power-of-two alphabets use
  direct masking; others use unbiased, branchless rejection sampling.
- `from_entropy_custom_into` returns the exact number of entropy bytes
  `consumed`. Power-of-two alphabets need `len(dst)` entropy bytes and
  return `.Insufficient_Entropy` with no prefix when short; non-power-of-two
  alphabets may return a written prefix with `.Insufficient_Entropy`.
- `is_valid_default` and `is_valid_custom` reject empty strings.

## OS API

Requires `!js` and `!freestanding`. Entropy comes from `core:crypto.rand_bytes`.

```odin
id, err := nanoid.new()                    // 21 chars, allocated
id, err = nanoid.new_len(64)               // custom length, allocated
id, err = nanoid.new_custom(16, alpha)     // custom alphabet, allocated
fixed := nanoid.new_fixed()                // [21]u8 on the stack
buf: [128]u8
id, err := nanoid.generate_into(buf[:])    // zero allocations
id, err := nanoid.generate_custom_into(buf[:], alpha)

// Caller-owned CSPRNG pool: zero-init valid, refills 4096 bytes at a time.
pool: nanoid.Rng_Pool
id, err = nanoid.pool_new(&pool)
id, err = nanoid.pool_generate_into(&pool, buf[:])
id, err = nanoid.pool_generate_custom_into(&pool, buf[:], alpha)
fixed = nanoid.pool_new_fixed(&pool)
```

`new*` allocate exactly `size` bytes with the given allocator and reject
`size <= 0` with `.Invalid_Length`. Long IDs are generated in stack-buffer
chunks, so `generate_into`, `generate_custom_into`, and the `pool_*` helpers
never allocate.

## Tests

Tests live in `nanoid_test.odin` (`#+build !freestanding`, `#+build !js`) and
cover alphabet masks, power-of-two and rejection paths, 256-char alphabets,
deterministic uniform distribution without modulo bias, validators, OS
wrappers, and a `mem.Tracking_Allocator` zero-allocation proof.
