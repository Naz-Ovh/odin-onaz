# wallet_browser/passkey_test

Isolated opt-in real Brave WebAuthn integration test for the committed
`lib/chain/wallet/browser/passkey_assertion.js` helper and the Odin
`crypto/webauthn` assertion verifier.

## Run

```sh
node examples/wallet_browser/passkey_test/build_wasm.cjs --check --strict
node examples/wallet_browser/passkey_test/run_brave.cjs --opt-in
```

Requires `brave-browser` on `PATH`. `run_brave.cjs` requires `--opt-in`,
creates a fresh disposable profile, temp key material and a temp Odin verifier
WASM build, serves only a loopback `http://localhost` page (committed
`passkey_assertion.js`, `page.js` and an HTML shell), launches headless Brave
with remote debugging enabled, and removes the temp directory on success or
failure. `build_wasm.cjs` builds the js_wasm32 verifier module with strict vet
flags, release LTO flags, a generated test-file overlay and an exact export-set
check; output defaults to the OS temp directory.

## Checks

- Configures a CDP virtual authenticator (`ctap2`, `usb`, resident key, user
  verification available/verified, automatic presence simulation) and adds a
  dummy P-256 credential from a generated dummy registration keypair.
- Calls committed `passkey_assertion.js` through actual
  `navigator.credentials` with `userVerification: "required"` and an
  `AbortSignal`.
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
- Adapter raw output bounds are broader than the Odin ES256 verifier
  intentionally; the Odin verifier enforces strict ES256 policy.
- Reports/prints only booleans, flags, counter and lengths; no assertion bytes,
  private key or secrets are logged. The temporary profile/build is removed.
