# onaz:crypto/webauthn

Opt-in, defensive WebAuthn ES256 (P-256/SHA-256) assertion verification and
"none"-attested registration verification. It verifies one assertion for a
caller-pinned credential or one registration and returns the canonical P-256
public key. Other attestation formats, account storage, challenge storage and
signing belong to the caller. The package stores no keys and grants no EVM
authority.

## Browser adapter

`browser/passkey_assertion.js` is an optional, dependency-free WebAuthn
assertion helper for browser callers. It is independent of any wallet or
blockchain package; see `browser/README.md`.

## Trust boundary

- Pin one uncompressed P-256 public key (`0x04 || X || Y`) per trusted
  account/credential. Import it with `core:crypto/ecdsa.public_key_set_bytes`;
  never accept the key from the assertion.
- Keep server-side trust records binding account ID, credential ID, RP ID hash,
  exact origin and pinned public key. Only pass those trusted values in
  `Assertion_Options`; `clientDataJSON` values are checked against them and
  never establish trust.
- Issue each challenge from a CSPRNG (16..256 bytes), store it with the trusted
  account, origin and expiry, and atomically consume it once (compare-and-delete
  or mark-used transaction) before accepting an assertion. Reject missing,
  expired, reused or mismatched challenges.
- On success, update the stored signature counter only after verification.
  `.Reject_Rollback` rejects decreases, repeats and nonzero-to-zero resets while
  accepting 0/0; `.Require_Increase` requires strict growth. Prefer updating the
  counter in the same transaction that consumes the challenge.
- User verification is required by default. Set
  `user_verification = .Optional` only as an explicit opt-out; user presence is
  always required.
- Unsupported: non-`none` attestation statement verification, general
  COSE/CBOR key import (only the registration P-256 credential key is parsed),
  X.509, non-ES256 algorithms and authenticator extensions (the `ED` flag is
  rejected). Unknown bounded clientDataJSON fields are strictly parsed and
  ignored. The assertion verifier accepts `crossOrigin: false` and rejects
  `crossOrigin: true` or any `topOrigin`; the registration verifier accepts
  cross-origin fields only when `allow_cross_origin = true`.
- A passkey assertion authenticates WebAuthn for the RP. It is not an Ethereum
  secp256k1 signature, key or signing authorization. Use a separate EVM signer
  or smart-account ERC-1271/ERC-6492 verification for Ethereum signing.

## Usage

```odin
package main

import "core:crypto/ecdsa"
import "onaz:crypto/webauthn"

verify_stored_assertion :: proc(
	pinned_uncompressed: [65]u8,
	trusted_rp_id: string,
	trusted_origin: string,
	trusted_credential_id: []u8,
	trusted_challenge: []u8,
	stored_sign_count: u32,
	response: webauthn.Assertion_Response,
) -> (webauthn.Assertion_Result, webauthn.Assertion_Error) {
	pub: ecdsa.Public_Key
	pinned_bytes := pinned_uncompressed
	if !ecdsa.public_key_set_bytes(&pub, .SECP256R1, pinned_bytes[:]) {
		return {}, .Invalid_Public_Key
	}
	options := webauthn.Assertion_Options{
		public_key          = &pub,
		rp_id_hash          = webauthn.rp_id_hash(trusted_rp_id),
		origin              = trusted_origin,
		challenge           = trusted_challenge,
		credential_id       = trusted_credential_id,
		previous_sign_count = stored_sign_count,
		counter_policy      = .Reject_Rollback,
		user_verification   = .Required,
	}
	return webauthn.verify_assertion_es256(options, response)
}
```

Call the verifier only after atomically consuming the pending challenge record.
If it returns `.None`, persist `result.sign_count` in the post-success update;
do not update the counter or grant application/EVM authority on failure.

## Registration (attestation: none)

`verify_registration_none(options, response)` verifies one "none"-attested
registration and returns `(Registration_Result, Assertion_Error)`.
`verify_registration` is the same check under the default name. It is
stateless, stores no keys or counters, performs no signing and allocates
nothing.

- `Registration_Options` carries the caller-trusted `rp_id_hash` (32 bytes),
  `origin`, `challenge` (16..256 bytes), `user_verification` (`.Required` by
  default; `.Optional` is an explicit opt-out) and `allow_cross_origin`.
  Assertion `counter_policy` and both verifiers' `user_verification` values
  reject out-of-range enum values with `.Invalid_Params` before any signature or
  client-data checks.
- `Registration_Response` borrows `client_data_json` and `authenticator_data`.
  The verifier checks type `"webauthn.create"`, challenge, origin and strict
  JSON; `authenticator_data` must carry the `AT` flag, match `rp_id_hash`,
  require user presence, honor the UV policy, reject the `ED` flag and reject
  `BS` without `BE`.
- `Registration_Result` returns `credential_id` (borrowed from
  `authenticator_data`), the uncompressed P-256 `public_key` (`0x04 || X || Y`
  as `[65]u8`), `aaguid`, flags, `sign_count` and decoded boolean flags. The key
  must parse as a valid SECP256R1 point from the ES256 COSE key. Storing and
  pinning it are the caller's responsibility.

`parse_p256_spki(der)` decodes a canonical 91-byte DER SubjectPublicKeyInfo
P-256 key with no allocation, returning `(public_key, ok)`; on any failure it
returns a zero key and `false`.

Scope limit: this is "none" attestation only. The package does not verify any
attestation statement, authenticator provenance or hardware trust, and does not
turn registration into signing or EVM authority.
