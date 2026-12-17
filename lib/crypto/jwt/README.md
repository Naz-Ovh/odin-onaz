# onaz:crypto/jwt

Pure-Odin, WASM-safe JWT (RFC 7519), JWS (RFC 7515), and JWKS (RFC 7517)
signing and verification built on `core:crypto` and the zero-allocation
`onaz:encoding/njson` `Cursor`. The verify hot path performs no heap
allocations: header and signature decode into fixed stack buffers, and JSON
claims are read directly from the decoded payload buffer.

## Supported algorithms

| Family | Algorithms | Key variant |
| --- | --- | --- |
| HMAC-SHA2 | `HS256`, `HS384`, `HS512` | `Hmac_Key` |
| Ed25519 | `EdDSA` | `Ed25519_Private` / `Ed25519_Public` |
| ECDSA | `ES256` (P-256), `ES384` (P-384) | `Ecdsa_Private` / `Ecdsa_Public` |
| RSASSA-PKCS1-v1_5 | `RS256`, `RS384`, `RS512` | `Rsa_Private` / `Rsa_Public` |
| RSASSA-PSS | `PS256`, `PS384`, `PS512` | `Rsa_Private` / `Rsa_Public` |

HMAC keys are `Hmac_Key{secret = slice}`. Wrap stdlib key structs by pointer,
for example `Key(Ed25519_Public{key = &pub})` or `Key(Rsa_Private{key = &priv})`.
Verify accepts either the private or public variant where both exist.

## Quick start

```odin
import jwt "onaz:crypto/jwt"

secret := transmute([]u8)"my-hmac-secret-key-0123456789abcdef"
key := jwt.Key(jwt.hmac_key_prepare(secret))
tok, err := jwt.sign_claims(.HS256, key, jwt.Claims{
	iss = "issuer",
	sub = "user-1",
	exp = 2000000000,
	has_exp = true,
}, "kid-1")
if err != .None { /* handle */ }
defer delete(tok)

opts := jwt.DEFAULT_VERIFY_OPTIONS
opts.now_unix = 1700000000
opts.issuer = "issuer"

vt, verr := jwt.verify(tok, .HS256, key, opts)
if verr != .None { /* handle */ }
defer jwt.verified_token_destroy(&vt)
// vt.header, vt.claims, vt.payload_json are owned by vt.
```

## Zero-allocation hot path

```odin
tok_buf: [512]u8
n, serr := jwt.sign_into(tok_buf[:], .HS256, key,
	transmute([]u8)`{"sub":"user-1","exp":2000000000}`, "kid-1")

payload_buf: [512]u8
hdr, claims, payload_json, verr := jwt.verify_into(
	string(tok_buf[:n]), .HS256, key, payload_buf[:], opts)
```

`verify_into` returns `hdr.typ`, `hdr.kid`, escaped claim strings, and
`payload_json` as views into `payload_buf`; keep that buffer alive while using
them. Provide slack after the decoded payload for header/escaped strings
(typically a 512-byte buffer is ample). Oversized headers (>512 bytes) return
`Buffer_Too_Small`; `verify` allocates a larger buffer when needed.
`sign_into` writes directly into `dst` and needs no heap allocations.

`hmac_key_prepare` precomputes the SHA-256 ipad/opad states in `Hmac_Key`,
avoiding two extra SHA-256 blocks per HS256 sign/verify while staying
allocation-free. Unprepared `Hmac_Key{secret = ...}` values still work.
On CPUs with SHA extensions the implementation delegates HS256 to the
hardware-accelerated `core:crypto/sha2` path.

## Custom claims

```odin
My_Claims :: struct {
	sub: string `json:"sub"`,
	exp: i64    `json:"exp"`,
}
claims: My_Claims
hdr, err := jwt.verify_unmarshal(tok, .HS256, key, &claims, opts)
// hdr.typ and hdr.kid are allocator-owned; decoded strings use the context allocator.
```

## JWKS

```odin
jwks, perr := jwt.jwks_parse(json_bytes)
defer jwt.jwks_destroy(&jwks)
if jwk, found := jwt.jwks_find_kid(&jwks, "kid-1"); found {
	key, alg, kerr := jwt.jwk_to_verify_key(jwk)
	// use key and alg with verify_into; key borrows storage owned by jwks
}
```

Supported JWK key types: `oct`, `OKP` (Ed25519), `EC` (P-256 and P-384), and
`RSA`. Base64url members are decoded strictly; `alg` selects the returned
algorithm when present, otherwise it is inferred from the key type/curve.

## Security model

* `alg: "none"` is always rejected.
* Callers must pass `expected_alg`; a header algorithm mismatch returns
  `Algorithm_Mismatch`, and key families are checked against the algorithm to
  prevent algorithm-confusion attacks.
* MAC tags are compared in constant time.
* Base64url decoding rejects padding, invalid characters, and non-canonical
  trailing bits.
* Signature verification runs before the payload is decoded or claims parsed.
* `exp`, `nbf`, `iss`, `aud` (string or JSON array of strings), and `sub` are
  validated with `leeway_sec`; `DEFAULT_VERIFY_OPTIONS` checks `exp`/`nbf`
  whenever present and `now_unix == 0` uses the current clock.
* `require_exp` rejects tokens without an `exp` claim.

## Files

| File | Responsibility |
| --- | --- |
| [types.odin](types.odin) | Public types, algorithm/key tables, JWK/JWKS structs, `hmac_key_prepare`. |
| [b64url.odin](b64url.odin) | Strict unpadded base64url encode/decode with lookup table. |
| [sign.odin](sign.odin) | `sign_into`, `sign_payload`, `sign_claims`, header/claims serialization, fast SHA-256/HMAC-SHA256. |
| [verify.odin](verify.odin) | `verify_into`, `verify`, `verify_unmarshal`, header/claim cursor parsing and validation. |
| [jwks.odin](jwks.odin) | JWKS/JWK parsing, lookup, destroy, and key conversion. |
| [jwt_test.odin](jwt_test.odin) | Algorithm round-trips, RFC vectors, attacks, claims, JWKS, zero-alloc/leak tests. |

## Targets & tests

Non-test code is pure Odin with no `core:os`/`core:net`; tests are tagged
`#+build !freestanding` and `#+build !js`. Run:

```sh
odin test lib/crypto/jwt -collection:onaz=lib -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```
