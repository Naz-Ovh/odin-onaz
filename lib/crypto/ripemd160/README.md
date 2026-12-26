# onaz:crypto/ripemd160

RIPEMD-160 (Dobbertin, Bosselaers, Preneel) in pure Odin, implemented
from the designers' published pseudo-code because Odin's `core:crypto`
has no RIPEMD-160. It also provides HASH160 (SHA-256 then RIPEMD-160),
the fingerprint hash used by `onaz:crypto/bip32` and
`onaz:crypto/slip10` — this package was moved out of `crypto/bip32`,
which held it as a private copy, so both derivation packages share one
implementation.

Import it as `import "onaz:crypto/ripemd160"` with `-collection:onaz=.`.

## Example

```odin
import ripemd160 "onaz:crypto/ripemd160"

digest := ripemd160.hash(data)       // RIPEMD-160(data)
fp_hash := ripemd160.hash160(pubkey) // RIPEMD-160(SHA-256(pubkey))

ctx: ripemd160.Context
ripemd160.init(&ctx)
ripemd160.update(&ctx, chunk1)
ripemd160.update(&ctx, chunk2)
ripemd160.final(&ctx, &digest)
```

Run `odin run crypto/ripemd160/example -collection:onaz=.` for a
runnable program showing the one-shot and streaming forms.

## API

High level:

- `hash(data) -> Digest` — one-shot RIPEMD-160.
- `hash160(data) -> Digest` — RIPEMD-160(SHA-256(data)).

Low level (streaming, shaped like the `core:crypto/hash` contexts):

- `Context{state, buffer, buffer_len, total_len}` — zero value is not
  valid; call `init` first. `final` ends the message; re-`init` to
  hash another.
- `init(&ctx)`, `update(&ctx, data)`, `final(&ctx, &out)`.
- Types/constants: `Digest` (`[20]u8`), `DIGEST_SIZE`, `BLOCK_SIZE`.

All procs are infallible and `@(require_results)` where they return a
value. Chunks may split a message anywhere, including mid-block.

## Files

| File | Purpose |
| --- | --- |
| `ripemd160.odin` | `Context`, `init`/`update`/`final`, `hash`, compression function. |
| `hash160.odin` | `hash160` (SHA-256 then RIPEMD-160). |
| `ripemd160_test.odin` | Official vectors, streaming/boundary equivalence, HASH160 pins. |
| `example/main.odin` | Runnable one-shot then streaming demo. |

## Tests

`odin test crypto/ripemd160 -collection:onaz=.` covers the designers'
published RIPEMD-160 vectors ("", "a", "abc", "message digest", the
alphabet, and 8×"1234567890"), streaming equivalence for chunk sizes
1/3/55/63/64 and every input length 0..<130 (0 through 129, crossing the 55/56-byte
padding and 64-byte block boundaries), and HASH160 pins for "", "abc"
and "message digest".

Vectors: Bosselaers' RIPEMD-160 test page (the designers' published
examples). HASH160 pins computed independently with Python `hashlib`
(SHA-256 + RIPEMD-160); the empty-string value is the well-known
Bitcoin HASH160 of the empty SHA-256.

Reference: Dobbertin, Bosselaers & Preneel, "RIPEMD-160: a strengthened
version of RIPEMD" (1996), pseudo-code and test vectors.
