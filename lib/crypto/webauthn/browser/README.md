# onaz:crypto/webauthn/browser

Optional, dependency-free browser WebAuthn assertion helper. It is generic
passkey/WebAuthn code: it imports no wallet or blockchain package, reads no
ambient browser globals, stores nothing and makes no verification claim.

## API

`passkey_assertion.js` is a UMD script (CommonJS, AMD-free browser global
`onazPasskeyAssertion`) exporting `LIMITS`, `STATUS` and `get_assertion`.

Call `get_assertion({ credentials, challenge, credentialId, rpId, signal?,
extensionDefaultRpId? })` where `credentials` is a CredentialsContainer-like
object with `get(request)`.

- `rpId` is required and validated as a strict ASCII hostname (`localhost` or
  a dot-separated label with at least two labels, excluding all-numeric input).
- `challenge` is 16..256 bytes; `credentialId` is 1..1024 bytes.
- `userVerification` is always `"required"` and the credential is pinned with
  `allowCredentials`.
- `signal` is an optional AbortSignal; an already-aborted signal resolves
  `{ status: STATUS.CANCELLED }`.
- Extension pages may opt in with `extensionDefaultRpId: true` and omit `rpId`
  so Chromium applies its extension-origin default. Supplying `rpId` in that
  mode, or a non-boolean flag, resolves `INVALID_PARAMS`. Callers must pin the
  expected extension origin and RP-ID hash independently.
- Returned `clientDataJSON`, `authenticatorData`, `signature` and `userHandle`
  are bounded copies. Errors map to explicit `STATUS` values; nothing throws
  across the promise boundary.

The helper never generates or stores challenges, credentials or keys. Callers
must issue fresh CSPRNG challenges, verify assertions server-side (for example
with `onaz:crypto/webauthn`) and handle replay protection.

## Tests and example

```sh
node lib/crypto/webauthn/browser/passkey_assertion_test.cjs
node examples/webauthn_browser/build_wasm.cjs --check --strict
node examples/webauthn_browser/run_brave.cjs --opt-in
```

`passkey_assertion_test.cjs` runs 11 deterministic dependency-free unit tests.
`examples/webauthn_browser` is an opt-in real Brave loopback plus MV3 extension
integration test using the Odin `onaz:crypto/webauthn` verifier.
