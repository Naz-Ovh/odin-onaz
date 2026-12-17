# onaz:crypto/slip10

SLIP-0010 hierarchical deterministic keys for the Ed25519 curve, over
HMAC-SHA-512 from `core:crypto/hmac` and `core:crypto/ed25519` for
public keys. It takes the same seed as `onaz:crypto/bip39` (64 bytes)
and mirrors the API shape and naming of `onaz:crypto/bip32`, so the
two packages feel like one family. Solana, Sui and Hedera wallets use
it for Ed25519 accounts.

Ed25519 derivation is hardened-only: a non-hardened index is an error.
The public key is the raw 32-byte Ed25519 key, plus the 33-byte SLIP-10
form with a `0x00` prefix. The secp256k1 curve of SLIP-0010 is
identical to BIP-32 for that curve, so it is not duplicated here - use
`onaz:crypto/bip32`. NIST P-256 is not supported.

Fingerprints are HASH160 (first 4 bytes of RIPEMD-160(SHA-256(...)))
of the 33-byte SLIP-10 public key form, through the shared
`onaz:crypto/ripemd160` package, exactly as the official SLIP-0010
vectors list them (for example vector 1 `m` has fingerprint
`ddebc675`, recorded as the parent fingerprint of `m/0H`).

Import it as `import "onaz:crypto/slip10"` with `-collection:onaz=.`.

## Example

```odin
import slip10 "onaz:crypto/slip10"

master, err := slip10.master_from_seed(seed) // seed: 16..64 bytes
account, err := slip10.derive_path(seed, "m/44'/501'/0'/0'")
secret, pub, err := slip10.solana_account(seed, 0)
pub33 := slip10.public_key_slip10(account) // 0x00 || pub
slip10.key_wipe(&account)
```

Run `odin run crypto/slip10/example -collection:onaz=.` for a runnable
program showing the high-level calls and the same result through
`parse_path` + `derive_child`.

## API

High level:

- `master_from_seed(seed) -> (Key, Error)` - HMAC key `"ed25519 seed"`;
  seed must be 16..64 bytes.
- `derive_path(seed, path) -> (Key, Error)` - seed to key in one call,
  paths like `m/44'/501'/0'/0'`; `'`, `h` and `H` all mark hardened
  indices. All components must be hardened.
- `solana_account(seed, account) -> (secret, pubkey, Error)` - the
  secret and raw public key at `m/44'/501'/account'/0'`.
- `sui_account(seed, account) -> (secret, pubkey, Error)` - the secret
  and raw public key at `m/44'/784'/account'/0'/0'`.
  The returned secret is owned by the caller: wipe it with
  `mem.zero_explicit` when done.

Low level:

- `derive_child(key, index) -> (Key, Error)` - one hardened CKD step.
  A non-hardened index is `.Not_Hardened`; depth 255 cannot derive
  (`.Depth_Overflow`).
- `public_key(key) -> [32]u8`, `public_key_slip10(key) -> [33]u8`
  (0x00 prefix).
- `parse_path(path, out) -> (n, Error)` - same rules and rejects as
  `crypto/bip32` (reimplemented here; see below).
- `fingerprint(key) -> [4]u8`, `fingerprint_of_pubkey([33]u8) -> [4]u8`.
- `is_hardened(index) -> bool`.
- `key_wipe(&key)` - zero a key in place.
- Types/constants: `Key{secret, chain_code, depth,
  parent_fingerprint, child_number}`, `HARDENED`, and `Error`
  (`None`, `Invalid_Seed_Length`, `Invalid_Path`, `Invalid_Index`,
  `Not_Hardened`, `Depth_Overflow`, `Buffer_Too_Small`,
  `Crypto_Failed`).

All fallible procs are `@(require_results)`. Every intermediate secret
(HMAC output, child-derivation data, parent keys between steps) is
wiped with `mem.zero_explicit` on all exit paths; no secret is logged
or included in an error. Note `Key` is passed by value throughout, so
callee frames hold copies of the caller's key material that only the
caller's own `key_wipe` discipline (plus stack reuse) clears — keep
the number of live copies small and wipe each one.

Shared with `crypto/bip32` by design, reimplemented rather than
imported (the brief's reuse-nothing-by-copy rule): the path parser and
its `slash_count` helper, the HMAC-SHA-512 one-liner, and the general
master/child/wipe shape. RIPEMD-160/HASH160, by contrast, is genuinely
shared code and lives in the common `onaz:crypto/ripemd160` package,
used by both derivation packages.

## Files

| File | Purpose |
| --- | --- |
| `slip10.odin` | `Key`, master key, `derive_child`, public keys, fingerprints. |
| `path.odin` | `parse_path`, `derive_path`, `solana_account`, `sui_account`. |
| `vectors_test.odin` | Official SLIP-0010 Ed25519 vectors 1 and 2. |
| `slip10_test.odin` | Vector checks, test-mnemonic Solana/Sui accounts, path and error cases. |
| `example/main.odin` | Runnable high-level then low-level demo. |

## Tests

`odin test crypto/slip10 -collection:onaz=.` covers:

- SLIP-0010 Ed25519 test vectors 1 and 2, every node: private key,
  chain code, public key (raw and 0x00-prefixed forms), and own and
  parent fingerprints (HASH160).
- The Solana and Sui accounts for the mnemonic
  `test test test test test test test test test test test junk`:
  the seed is pinned from PBKDF2-HMAC-SHA512 with empty passphrase
  (`9dfc3c64...8322ccc0`, the same seed as crypto/bip32's Anvil test).
  Solana accounts 0-2 and Sui accounts 0-1 secrets and public keys are
  pinned from an independent computation with Python (`hashlib`
  PBKDF2 and HMAC, `cryptography` Ed25519 for the public keys), so
  account 0's Solana public key
  (`0bf32b9f...77e83c22d`) is verified independently of this package.
- Path parsing (`h`/`H` suffixes, overflow, buffer limits, bad
  paths), non-hardened indices, bad paths, short and long seeds,
  account index overflow, depth overflow, and `key_wipe`.

Vectors: SLIP-0010 specification test vectors 1 and 2
(satoshilabs/slips, SLIP-0010). Solana/Sui account values as above.

Reference ideas: SLIP-0010 itself; the API shape, path rules and
error handling of the sibling `crypto/bip32` package (which follows
coins-bip32 / bitcoin-rust conventions).
