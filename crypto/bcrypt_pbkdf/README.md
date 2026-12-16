# onaz:crypto/bcrypt_pbkdf

Pure Odin OpenSSH `bcrypt_pbkdf` key derivation built on
`onaz:crypto/blowfish` and `core:crypto/sha2`. It implements the
striped output layout and XOR accumulation across rounds used by
OpenSSH private keys, with zero allocation in the low tier.

Import it as `import "onaz:crypto/bcrypt_pbkdf"` with `-collection:onaz=.`.

## Example

```odin
import "onaz:crypto/bcrypt_pbkdf"

// Low tier: caller-owned buffer, no allocation.
key: [48]u8
err := bcrypt_pbkdf.derive_into(key[:], passphrase, salt, rounds)

// High tier: allocates with the given allocator.
derived, derr := bcrypt_pbkdf.derive(passphrase, salt, rounds, 48)
defer delete(derived)
```

## API

- `Error`: `None`, `Empty_Passphrase`, `Empty_Salt`, `Invalid_Rounds`,
  `Invalid_Output_Length`.
- `MAX_KEY_LEN`: 1024 bytes, matching OpenSSH compatibility limits.
- `derive_into(out, passphrase, salt, rounds)`: zero-allocation derivation
  into `out`; input validation matches OpenSSH (non-empty passphrase and
  salt, rounds >= 1, output length 1..1024).
- `derive(passphrase, salt, rounds, key_len, allocator := context.allocator)`:
  allocates the output and calls `derive_into`; free with `delete(key, allocator)`.

Temporary SHA-512 digests, accumulators and the Eksblowfish state are wiped
with `crypto.zero_explicit` before return.

## Files

| File | Purpose |
| --- | --- |
| `bcrypt_pbkdf.odin` | `derive_into`, `derive`, private `bcrypt_hash` and helpers. |
| `bcrypt_pbkdf_test.odin` | OpenSSH/Go golden vectors, key lengths, errors. |

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | OpenSSH/Go golden vectors, 16/32/48/64-byte keys, rounds 3/4/8/12/16 |
| `odin check` | pass 2026-12-17 | pass 2026-12-17 | pass 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` |
| Interop: OpenSSH key | not run | not run | not run | vectors cross-checked against Python `bcrypt.kdf` and Go `x/crypto` |
| Benchmark vs reference | not run | not run | not run | |
