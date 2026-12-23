# nsecp256k1

Pure Odin implementation of secp256k1 over the 64-bit field/scalar/group
arithmetic in this package. It covers the same public surface as
`onaz:crypto/secp256k1`: secret/public key handling, BIP-32 tweak addition,
deterministic RFC 6979 low-S ECDSA, Ethereum-style recoverable signatures,
and ECDH (SHA-256 of the compressed shared point).

## Differences from the C binding

- No C archive or foreign calls; the package is flat Odin.
- `Context` is a plain value holding the fixed-base blinding state and a
  ready flag. There is no heap allocation. `Context{}` is valid to destroy
  and reports `.Context_Invalid` from operations.
- `context_create(randomize = true)` blinds from `core:crypto.rand_bytes`;
  `context_randomize` derives new blinds with RFC 6979 HMAC-SHA256 chained
  from the previous state, matching upstream.
- Names, signatures, default arguments, byte results and errors match
  `lib/crypto/secp256k1/secp256k1.odin`, so callers can switch by changing
  the import path.
- Scratch arithmetic is provided by the sibling files in this package
  (field, scalar, group, multiplications); this package adds the public API,
  ECDSA/recovery core, key encoding, tweaks, RFC 6979 and ECDH hashing.

## Status: pre-alpha

Tested against libsecp256k1 for identical results, but without an independent
security audit, so do not protect real funds with it yet. The C binding in
`lib/crypto/secp256k1` stays available and supported. The checks are:

- `tools/secp_compare`: same bytes as C, Wycheproof vectors, speed and size
- `tools/nsecp256k1_ct`: timing leaks in the compiled code
