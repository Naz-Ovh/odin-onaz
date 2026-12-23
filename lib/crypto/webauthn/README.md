# onaz:crypto/webauthn

Opt-in, defensive WebAuthn ES256 (P-256/SHA-256) assertion verification. It
verifies one assertion for a caller-pinned credential. Registration,
attestation, CBOR/COSE parsing, account storage, challenge storage and signing
belong to the caller. The package stores no keys and grants no EVM authority.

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
- Unsupported: registration/attestation, COSE/CBOR key import, X.509,
  non-ES256 algorithms and authenticator extensions (the `ED` flag is
  rejected). Unknown bounded clientDataJSON fields are strictly parsed and
  ignored; `crossOrigin`/`topOrigin` are rejected.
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
