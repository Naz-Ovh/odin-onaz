# onaz:crypto/keccak256

Ethereum Keccak-256 (original Keccak padding `0x01`, not NIST SHA-3).
The permutation is Keccak-f[1600] with XKCP's `bebigokimisa` lane
complementing. No C, no allocation, no external dependency.

## Targets and code paths

- **amd64**: `keccak_f1600_amd64.odin` runs the 24 rounds in one
  `#force_no_inline` Odin `asm` template (`keccak_f1600_asm`): 14 general
  registers (no 25-lane register set), one plane of chi at a time, theta D
  computed in place, two unrolled rounds per loop, and a second 200-byte
  stack buffer in `Keccak_Workspace`. `keccak_absorb_blocks` reads unaligned
  u64 blocks in plain Odin and complements the six lanes once around the
  whole batch; `keccak_f1600` and `keccak_absorb_blocks` are the private
  target interface with the same contract as on other targets.
  `Context` is always `{st, pos}` with plain lanes. Public calls wipe all
  secret state exactly once before returning, in one combined wipe.
- **arm64 and js_wasm32**: `keccak_f1600.odin` keeps the in-place Odin
  permutation with 8-NOT chi and four-round unrolling; lanes stay plain.
  `keccak_absorb_blocks` uses that permutation per block.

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
- One-shot `hash`/`hash_multi` use one combined stack state/workspace and
  wipe it before return. On amd64 `update` wipes the workspace only after a
  permutation, and `final` wipes context and workspace with one fence.

## Files

| File | Purpose |
| --- | --- |
| `keccak256.odin` | Context, `init`/`update`/`final`, `hash`, `hash_multi`, lane absorption. |
| `keccak_f1600_amd64.odin` | amd64 asm permutation, plain-Odin block absorption, toggles, workspace helpers. |
| `keccak_f1600.odin` | Non-amd64 in-place Odin permutation and no-op workspace helpers. |
| `keccak256_test.odin` | Vectors, streaming, wipe checks, reference permutation, 10,000 chained states, live-register call test. |
