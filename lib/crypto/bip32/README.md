# onaz:crypto/bip32

BIP-32 hierarchical deterministic keys with BIP-44 paths, over
`onaz:crypto/secp256k1` (secret/public tweaks, key creation and
verification) and `core:crypto/hmac` with SHA-512. Extended keys
serialize to the 78-byte payload and its Base58Check `xprv`/`xpub`
string form (mainnet version bytes) through `onaz:encoding/base58`.
Fingerprints are HASH160 (SHA-256 then RIPEMD-160) through the shared
`onaz:crypto/ripemd160` package.

Import it as `import "onaz:crypto/bip32"` with `-collection:onaz=.`.
A secp256k1 context from `onaz:crypto/secp256k1` is passed explicitly to
every proc that needs curve operations.

## Example

```odin
import secp "onaz:crypto/secp256k1"
import bip32 "onaz:crypto/bip32"

ctx, _ := secp.context_create(false)
defer secp.context_destroy(&ctx)
master, err := bip32.master_from_seed(&ctx, seed) // seed: 16..64 bytes
account, err := bip32.derive_path(&ctx, master, "m/44'/60'/0'/0/0")
xpub := bip32.to_string(account) // caller frees
```

Run `odin run crypto/bip32/example -collection:onaz=.` for a runnable
program showing the high-level calls and the same result through
`parse_path` + `derive_child`.

## API

High level:

- `master_from_seed(ctx, seed) -> (Extended_Key, Error)` — HMAC key
  `"Bitcoin seed"`; seed must be 16..64 bytes.
- `derive_path(ctx, key, path) -> (Extended_Key, Error)` — paths like
  `m/44'/60'/0'/0/0`; `'`, `h` and `H` all mark hardened indices.
- `evm_account_key(ctx, seed, index) -> ([32]u8, Error)` — the secret at
  `m/44'/60'/0'/0/index`. The caller owns the returned secret and should
  wipe it with `mem.zero_explicit`.
- `to_string(key, allocator) -> string` (caller frees; "" on allocation
  failure) and `from_string(ctx, s) -> (Extended_Key, Error)` (no
  persistent allocation) — mainnet xprv/xpub through Base58Check.

Low level:

- `derive_child(ctx, key, index) -> (Extended_Key, Error)` — one CKD
  step. `I_L >= n` or a zero child key is `.Invalid_Key` (the spec says
  to move to the next index); hardened from a public parent is
  `.Hardened_From_Public`; depth 255 cannot derive (`.Depth_Overflow`).
- `neuter(ctx, key)`, `public_key_of(ctx, key)`, `secret_of(key)`.
- `fingerprint(ctx, key)`, `fingerprint_of_pubkey(pubkey)`.
- `parse_path(path, out) -> (n, Error)`.
- `serialize(key) -> [78]u8`, `deserialize(ctx, data)` — deserialize
  rejects the BIP-32 test-vector-5 invalid forms (see below).
- `to_string_buf(dst, key) -> (n, Error)` — non-allocating string form.
- `key_wipe(&key)` — zero a (private) extended key in place.
- Types/constants: `Extended_Key{key, chain_code, depth,
  parent_fingerprint, child_number, is_private}`, `HARDENED`,
  `VERSION_PRIVATE`, `VERSION_PUBLIC`, `SERIALIZED_LEN`, and `Error`
  (`None`, `Invalid_Seed_Length`, `Invalid_Key`, `Invalid_Path`,
  `Hardened_From_Public`, `Depth_Overflow`, `Invalid_Serialization`,
  `Invalid_Checksum`, `Buffer_Too_Small`, `Crypto_Failed`).

All fallible or allocating procs are `@(require_results)`. Every
intermediate secret (HMAC output, tweak inputs, parent secrets,
serialized payload copies) is wiped with `mem.zero_explicit` on all
exit paths; no secret is logged or included in an error. Note
`Extended_Key` is passed by value throughout, so callee frames hold
copies of the caller's key material that only the caller's own
`key_wipe` discipline (plus stack reuse) clears — keep the number of
live copies small and wipe each one.

## Files

| File | Purpose |
| --- | --- |
| `bip32.odin` | `Extended_Key`, master key, `derive_child`, `neuter`, fingerprints. |
| `path.odin` | `parse_path`, `derive_path`, `evm_account_key`. |
| `serialize.odin` | 78-byte serialization, `to_string`/`from_string`. |
| `bip32_test.odin` | Official vectors, path/error cases, Anvil EVM accounts. |
| `vectors_test.odin` | Official BIP-32 vectors 1-5, extracted verbatim. |
| `example/main.odin` | Runnable high-level then low-level demo. |

## Tests

`odin test crypto/bip32 -collection:onaz=.` covers BIP-32 test vectors
1-4 (DES/auth-style leading-zero seeds included) and every invalid
serialization in test vector 5 — version/key mismatch, bad key prefixes,
zero-depth inconsistencies, unknown versions, zero and `n` private keys,
an invalid public point, and the bad-checksum entry — plus path parsing
(including `h`/`H` suffixes and overflow), hardened-from-public and
depth-overflow errors, public/private derivation agreement, and the
Anvil accounts: with the seed pinned from the `test ... junk` mnemonic
(PBKDF2-HMAC-SHA512, empty passphrase,
`9dfc3c64...8322ccc0`), indexes 0, 1 and 2 at `m/44'/60'/0'/0/index`
give the well-known Anvil secrets and addresses (`0xf39F...2266`,
`0x7099...79C8`, `0x3C44...93BC`, addresses checked through
`onaz:chain/evm/types`).

Vectors: BIP-32 specification test vectors 1-5 (bitcoin/bips). The
`I_L >= n` / zero-child rejection is exercised through the secp256k1
tweak-add failure path. RIPEMD-160 itself lives in `onaz:crypto/ripemd160` (with the
designers' published vectors, including the 8x"1234567890" case).

Reference ideas: BIP-32 itself, and the edge-case handling of
coins-bip32 / bitcoin-rust (path parsing, TV5 rejection rules).
