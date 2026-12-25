# signing_test

Dedicated opt-in `js_wasm32` Node suite for browser runtime coverage of EVM
signing, EIP-191/EIP-712 hashing, SIWE, transaction envelopes, token write
calldata and the unlocked wallet path. It builds its own strict WASM module
with a generated test-file overlay; no default sample or library source is
modified.

Run from the repository root:

```sh
node examples/evm_browser/signing_test/run_node.cjs
```

To run an already-built module:

```sh
node examples/evm_browser/signing_test/run_node.cjs --wasm /path/to/signing_test.wasm
```

Coverage:

- EIP-191 `personal_sign_hash` and validator-data hashes against known
  native/spec vectors; Anvil #0 message signing with independent JS ECDSA
  verification and parity/recovery check.
- EIP-712 Mail encodeType, domain separator, hashStruct, JSON parse and
  signing hash; Anvil #0 `signer_sign_typed_data` signature verified in JS.
- SIWE EIP-4361 spec parse/format round-trip, parse error cases, Anvil #0
  format/sign/recover and `verify` happy path plus domain, nonce, scheme,
  chain, address, expiry and tamper mismatches.
- Legacy EIP-155 official unsigned/hash/signed-raw vector with recovery,
  plus an Anvil #0 Legacy sign/decode/recover round trip.
- EIP-2930 minimal hand-derived wire/hash known-answer test and a full access
  list sign/encode/decode/recover round trip.
- EIP-7702 hand-derived wire/hash known-answer test, authorization hash/sign/
  recover, and a full 4-account authorization/access-list round trip.
- ERC-20 transfer/approve/transferFrom, ERC-721 approve/setApprovalForAll/
  safeTransferFrom, and ERC-1155 safeTransferFrom/safeBatchTransferFrom write
  calldata and request builders against known ABI layouts.
- Unlocked imported-key wallet `sign_message` and `sign_transaction` happy
  paths; the EIP-1559 transaction bytes match the existing loopback fixture.

Known answers come from native library tests, EIP specifications, or
independent OpenSSL/Node computations; provenance is noted in `fixtures.cjs`.
The public Anvil test key #0 and EIP-155 spec test key are the only keys.
