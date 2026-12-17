# onaz:encoding/base58

Pure-Odin Bitcoin-alphabet Base58 and Base58Check codec (the encoding
behind Bitcoin addresses and BIP-32 extended keys). Leading zero bytes
encode to leading `1`s exactly, and vice versa. Conversion works on
little-endian `u32` limbs, five Base58 digits at a time (`58^5` in `u64`
carries), not a byte-wise bignum loop. Used by `onaz:crypto/bip32`;
Solana and Bitcoin code can reuse it as-is.

Import it as `import "onaz:encoding/base58"` with `-collection:onaz=.`.

## Example

```odin
import "onaz:encoding/base58"

encoded := base58.encode(transmute([]u8)string("hello world")) // StV1DL6CwTryKyV, caller frees
defer delete(encoded)
decoded, err := base58.decode(encoded) // caller frees
```

Run `odin run encoding/base58/example -collection:onaz=.` for a runnable
program showing the high-level calls and the same result through the
low-level `*_into` procs.

## API

High level (allocating; caller frees with `delete`):

- `encode(data, allocator) -> string` ("" on allocation failure; empty
  input encodes to "").
- `decode(s, allocator) -> ([]u8, Error)`.
- `check_encode(payload, allocator) -> string` — payload plus the 4-byte
  double-SHA256 checksum, Base58 encoded.
- `check_decode(s, allocator) -> ([]u8, Error)` — verifies the checksum
  before returning the payload.

Low level (caller buffers, no persistent allocation; scratch comes from
`context.temp_allocator` and is wiped):

- `encode_into(dst, data) -> (n, Error)`, `decode_into(dst, s) -> (n, Error)`
  — write into `dst`, return the exact length written;
  `.Buffer_Too_Small` if `dst` is short.
- `check_encode_into(dst, payload)`, `check_decode_into(dst, s)` — the
  Base58Check forms of the above.
- `encoded_len_max(data_len)`, `decoded_len_max(s_len)` — safe upper
  bounds for sizing caller buffers.
- `ALPHABET` — the Bitcoin alphabet string.
- `Error` — `None`, `Invalid_Character`, `Buffer_Too_Small`,
  `Invalid_Checksum`, `Invalid_Length`, `Alloc_Failed`.

All fallible or allocating procs are `@(require_results)`.

## Files

| File | Purpose |
| --- | --- |
| `base58.odin` | Alphabet, length bounds, limb conversion, `encode`/`decode` and `*_into`. |
| `check.odin` | Base58Check: double-SHA256 checksum and the four check procs. |
| `base58_test.odin` | Bitcoin Core vectors, invalid characters, leading zeros, round trips. |
| `example/main.odin` | Runnable high-level then low-level demo. |

## Tests

`odin test encoding/base58 -collection:onaz=.` covers every case in
Bitcoin Core's `src/test/data/base58_encode_decode.json` (MIT License,
Bitcoin Core developers), plus the `0`/`O`/`I`/`l` invalid characters,
empty input, leading `1`s, buffer-too-small results, and Base58Check
round trips with checksum corruption. The Base58Check address vector is
the well-known `00 || 010966776006953d5567439e5e39f86a0d273bee` payload.

Reference ideas: Bitcoin Core's Base58 codec and test data (MIT).
