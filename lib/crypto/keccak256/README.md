# onaz:crypto/keccak256

Ethereum Keccak-256 (original Keccak padding `0x01`, not NIST SHA-3) in
pure Odin. The permutation is Keccak-f[1600] with XKCP's `bebigokimisa`
lane complementing, 8-NOT chi formulas, in-place theta/rho/pi/chi rounds
through one temporary lane, and four-round unrolling; absorption uses
whole 64-bit lanes through `core:encoding/endian`, so big-endian targets
stay correct through `u64le` loads/stores. No C, no allocation and no
external dependency.

## API

```odin
import keccak256 "onaz:crypto/keccak256"

digest := keccak256.hash(data)
multi  := keccak256.hash_multi(part1, part2)

ctx: keccak256.Context        // zero value is valid: empty message
keccak256.update(&ctx, part1)
keccak256.update(&ctx, part2)
out: keccak256.Digest
keccak256.final(&ctx, &out)   // pads, writes digest, wipes ctx
```

- `DIGEST_SIZE` (32), `BLOCK_SIZE` (136), `Digest` (`[32]u8`).
- `hash(data)`, `hash_multi(parts..)`.
- `Context`, `init`, `update`, `final`.

## Zero-init and wiping rules

- A zero `Context` is valid and starts an empty message; `init` is
  optional and clears/resets an existing context.
- `final` pads the message, writes the digest, and wipes the entire
  `Context` with `core:crypto.zero_explicit`. The context is left as a
  valid zero value, so it can be reused for a new message. Pass `nil`
  for `out` to discard the digest while still wiping state.
- One-shot `hash`/`hash_multi` use stack state and wipe it before return.

## Files

| File | Purpose |
| --- | --- |
| `keccak256.odin` | Context, `init`/`update`/`final`, `hash`, `hash_multi`, lane absorption. |
| `keccak_f1600.odin` | Keccak-f[1600] permutation (lane-complemented, fused round). |
| `keccak256_test.odin` | Vectors, legacy differential over 0..600 bytes, chunked streaming, zero-init and wipe checks. |
