# onaz:crypto/blowfish

Pure Odin Blowfish (Schneier) and Eksblowfish (Provos-Mazières) with no
OS dependencies and no C bindings. It exists because Odin's
`core:crypto` has no Blowfish implementation, and `onaz:crypto/bcrypt_pbkdf`
needs Eksblowfish for OpenSSH key derivation.

Import it as `import "onaz:crypto/blowfish"` with `-collection:onaz=.`.

## Example

```odin
import "onaz:crypto/blowfish"

cipher: blowfish.Cipher
defer blowfish.reset(&cipher)
err := blowfish.init(&cipher, key) // or init_salted(&cipher, key, salt)
block: [8]u8
blowfish.encrypt_block(&cipher, block[:], block[:])
blowfish.decrypt_block(&cipher, block[:], block[:])
```

## API

- Constants: `BLOCK_SIZE` (8), `MIN_KEY_SIZE` (1), `MAX_KEY_SIZE` (72).
- `Error`: `None`, `Invalid_Key_Size`, `Invalid_Salt_Size`, `Buffer_Too_Small`.
- `Cipher`: P-array, four S-boxes, `initialized` flag; zero-init is valid and
  `reset` wipes sensitive state with `crypto.zero_explicit`.
- `init(&cipher, key)` and `init_salted(&cipher, key, salt)` load the pi
  tables and run the Blowfish or salted Eksblowfish schedule.
- `expand_key(&cipher, key, salt)` runs one Eksblowfish expansion step;
  an empty salt is an unsalted expansion.
- `encrypt_block` / `decrypt_block` process one big-endian 8-byte block and
  support `dst == src`. `encrypt_u32_pair` / `decrypt_u32_pair` expose the
  32-bit Feistel step for higher-level construction.

Salt is any non-empty byte stream. Standard bcrypt uses 16 bytes, but
`bcrypt_pbkdf` supplies the 64-byte SHA-512 digests of password and salt,
so `init_salted` accepts every non-empty length instead of forcing 16.

## Files

| File | Purpose |
| --- | --- |
| `blowfish.odin` | Tables, `Cipher`, key schedules, block and pair operations. |
| `blowfish_test.odin` | Official vectors, key-size limits, in-place and reset tests. |

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | Schneier official vectors, key sizes 1/8/56/72 |
| `odin check` | pass 2026-12-17 | pass 2026-12-17 | pass 2026-12-17 | `-target:windows_amd64`, `-target:darwin_arm64` |
| Benchmark vs reference | not run | not run | not run | |
| Fuzz | not run | not run | not run | |
