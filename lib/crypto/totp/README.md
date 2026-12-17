# onaz:crypto/totp

Pure-Odin RFC 4226 HOTP and RFC 6238 TOTP with constant-time verification,
`otpauth://` URI support and Base32 secret helpers. It imports only
`core:crypto`, `core:crypto/hash`, `core:crypto/hmac`, `core:mem` and
`base:runtime`, so it is WASM-safe and has no OS or network dependency.

## Hot paths

`hotp_number`, `totp_number`, `hotp_code`, `totp_code`, `format_code`,
`verify_hotp`, `verify_totp`, `decode_base32_secret` and `encode_base32_secret`
run entirely on the stack and perform zero heap allocations. Generation writes
into caller-owned buffers.

`verify_totp` and `verify_hotp` evaluate the complete skew/lookahead window
without an early exit and compare formatted codes with
`crypto.compare_constant_time`.

## Defaults and errors

- `DEFAULT_OPTIONS` is SHA1, 6 digits and a 30-second period.
- In `Options`, zero `digits` means 6 and zero `period` means 30. Accepted digit
  counts are 6 through 8.
- Empty secrets return `Error.Invalid_Secret`.
- Negative `unix_time` values return `Error.Invalid_Period`.
- `verify_*` returns `Error.Invalid_Code` for a wrong-length or non-digit code.
  A well-formed mismatch returns `(0, false, Error.None)`.
- `matched_step` in `verify_totp` is the matched time counter
  (`unix_time / period`), not a timestamp.

## Base32 secrets

`decode_base32_secret` accepts uppercase or lowercase RFC 4648 Base32 plus
spaces, hyphens and optional correct `=` padding. It rejects unknown
characters, misplaced padding and malformed lengths. `encode_base32_secret`
emits uppercase Base32 without padding.

## otpauth URIs

`parse_uri(uri, allocator)` decodes the label, query issuer, secret, algorithm,
digits, period/counter and returns an `Otp_Auth_Uri`. The `issuer`, `account`
and `secret` fields are allocated from `allocator`; release them with
`uri_destroy(&uri, allocator)`. `format_uri` allocates a canonical URI from the
same allocator and percent-encodes the issuer, account and query values;
release the result with `delete(text, allocator)`.

Supported parameters are `secret`, `issuer`, `algorithm` (`SHA1`, `SHA256`,
`SHA512`), `digits`, `period` and `counter`. A label issuer prefix and a query
issuer must agree when both are present. HOTP requires `counter`.

## Example

```odin
import "onaz:crypto/totp"

code_buf: [8]u8
secret := transmute([]u8)string("12345678901234567890")
code, err := totp.totp_code(code_buf[:], secret, 59, totp.Options{
	algorithm = .SHA1,
	digits    = 8,
	period    = 30,
})
// code == "94287082"

matched, ok, verr := totp.verify_totp(secret, code, 59, totp.Options{
	algorithm = .SHA1,
	digits    = 8,
	period    = 30,
}, 1)
```
