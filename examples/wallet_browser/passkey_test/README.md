# wallet_browser/passkey_test

Isolated opt-in real Brave WebAuthn integration test for the committed
`lib/chain/wallet/browser/passkey_assertion.js` helper.

## Run

```sh
node examples/wallet_browser/passkey_test/run_brave.cjs --opt-in
```

Requires `brave-browser` on `PATH`. The runner requires `--opt-in`, creates a
fresh disposable temporary profile and temp key material, serves only a
loopback `http://localhost` page (committed `passkey_assertion.js`, `page.js`
and an HTML shell), launches headless Brave with remote debugging enabled, and
removes the temp directory on success or failure.

## Checks

- Connects over CDP to a page target and configures a virtual authenticator:
  `ctap2`, `usb`, resident key, user verification available and verified, with
  automatic presence simulation.
- Generates a dummy P-256 WebCrypto keypair and adds a dummy credential to the
  virtual authenticator with a fresh random challenge, credential ID and user
  handle. No real user, real credential, extension, storage or external site is
  used.
- Calls the committed helper in the page through the actual
  `navigator.credentials` API (`userVerification: "required"`,
  `AbortSignal` supplied). The page verifies:
  - returned credential ID matches the requested binary ID;
  - `clientDataJSON` has `type == "webauthn.get"`, the exact fresh challenge,
    exact `http://localhost:<port>` origin, and is not cross-origin;
  - `authenticatorData` starts with `SHA-256("localhost")` and has both UP and
    UV flags set;
  - the assertion signature validates with WebCrypto (`ECDSA` P-256
    `SHA-256`) over `authenticatorData || SHA-256(clientDataJSON)`, accepting
    DER or raw ECDSA signature encoding.
- Reports/prints only status, booleans, origin and byte lengths; no assertion
  bytes or private key are logged, and the temporary profile is removed.

The runner exits non-zero on any check failure or timeout, and always kills
Brave, closes the loopback server and cleans up the temporary directory.
