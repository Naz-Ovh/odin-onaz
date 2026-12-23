# wallet_browser/passkey_test

Isolated opt-in real Brave WebAuthn integration test for the committed
`lib/chain/wallet/browser/passkey_assertion.js` helper and the Odin
`crypto/webauthn` assertion verifier.

## Run

```sh
node lib/chain/wallet/browser/passkey_assertion_test.cjs
node examples/wallet_browser/passkey_test/build_wasm.cjs --check --strict
node examples/wallet_browser/passkey_test/run_brave.cjs --opt-in
```

Requires `brave-browser` on `PATH`. `run_brave.cjs` requires `--opt-in`,
creates a fresh disposable profile, temp key material, a temp Odin verifier
WASM build and a temporary MV3 extension directory, serves only a loopback
`http://localhost` page plus the local extension page, launches headless Brave
with remote debugging enabled, and removes the temp directory on success or
failure. `build_wasm.cjs` builds the js_wasm32 verifier module with strict vet
flags, release LTO flags, a generated test-file overlay and an exact export-set
check; output defaults to the OS temp directory.

## Loopback checks

- Configures a CDP virtual authenticator (`ctap2`, `usb`, resident key, user
  verification available/verified, automatic presence simulation) and adds a
  dummy P-256 credential from a generated dummy registration keypair.
- Calls committed `passkey_assertion.js` through actual
  `navigator.credentials` with explicit `rpId: "localhost"`,
  `userVerification: "required"` and an `AbortSignal`.
- Browser side verifies with WebCrypto and checks exact credential ID,
  `clientDataJSON` type/challenge/origin/crossOrigin, `authenticatorData`
  RP-ID hash, UP/UV flags and ECDSA P-256 signature.
- Node separately builds trusted expected values (RP-ID hash, origin, fresh
  challenge, registration credential ID, previous counter `0`, UV required,
  default `Reject_Rollback` policy) and the pinned registration public key, then
  feeds those separately alongside the raw dummy assertion fields (including
  the returned assertion credential ID independently) to actual Odin WASM
  `verify_assertion`. Requires success with UP/UV and counter handling,
  rejection of a mismatched expected challenge, rejection of a mutated
  signature, and rejection of a mutated returned credential ID with exact
  error codes.

## Extension-page checks

- Writes a temporary MV3 extension with a pinned test-only manifest public key
  and deterministic extension ID; the manifest private key is not present or
  needed. Brave loads it with `--load-extension` and
  `--disable-extensions-except`.
- On the real extension page (`chrome-extension://<id>/page.html`), performs
  `navigator.credentials.create` with `rp.id` intentionally omitted, so
  Chromium applies its extension-page default. The page reports registration
  checks and the SHA-256 of `AuthenticatorAttestationResponse.getPublicKey()`
  (DER SPKI), not its private key.
- Pins the registration response's `getPublicKey()` DER SPKI and `rawId`
  directly; no CDP credential retrieval or private key material is used. Node
  validates the exact P-256 SPKI shape, extracts the uncompressed public point
  and imports the public JWK with WebCrypto, and uses the registration `rawId`
  as the pinned credential ID for assertion and Odin verification.
- Calls committed `passkey_assertion.js` with explicit
  `extensionDefaultRpId: true` and no `rpId` property. The helper omits
  `publicKey.rpId` and still requires `userVerification: "required"`. Unit
  tests keep `rpId` required by default and reject ambiguous combinations such
  as extension mode with `rpId` supplied or a non-boolean flag.
- Browser side verifies with WebCrypto that the returned assertion has the
  exact credential ID, correct `clientDataJSON` type/challenge/origin, and an
  `authenticatorData` RP-ID hash equal to the independently pinned
  SHA-256 of `chrome-extension://<id>`, with UP/UV flags and a valid signature
  under the registration-response public key.
- Node independently builds the pinned extension origin and RP-ID hash, feeds
  trusted values and the raw extension assertion separately to actual Odin WASM
  `verify_assertion`, requires success with UP/UV and counter handling, and
  requires exact-code rejection of a mismatched challenge, mutated signature
  and mutated returned credential ID. Registration `rawId` pins the expected
  credential ID; assertion `signCount` is checked against the authenticatorData
  counter with previous count `0`.
- Adapter raw output bounds are broader than the Odin ES256 verifier
  intentionally; the Odin verifier enforces strict ES256 policy.
- Reports/prints only booleans, flags, counter and lengths plus the fixed test
  extension ID/origin; no assertion bytes, private key or secrets are logged.
  The temporary profile/extension/build is removed.

## Unsupported limits

- Only Chromium/Brave desktop MV3 extension pages loaded locally with a
  simulated CDP virtual authenticator are covered. This does not test Chrome
  Web Store packaging, extension update/sync flows, background service-worker
  WebAuthn, Firefox/Safari, branded Google Chrome, hardware/real platform
  authenticators, user-prompts, counter persistence across sessions/devices,
  or attestation statement trust (`attestation: "none"`).
- Only the extension's own default RP ID (`chrome-extension://<id>`) is tested.
  Extension host-permission claims for web RP IDs, enterprise WebAuthn policies
  and `webAuthenticationProxy` are out of scope.
- The manifest key is fixed test-only public material. The fixture makes no
  production key-management, storage, challenge-generation or replay-protection
  claim for callers of `passkey_assertion.js`.
