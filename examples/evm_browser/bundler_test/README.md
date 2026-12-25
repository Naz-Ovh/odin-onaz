# bundler_test

Opt-in Node + `js_wasm32` regression suite for the ERC-4337 bundler client
through the real browser Fetch and EIP-1193 provider adapters and the Fetch
retry policy against a loopback fixture.

Run from the repository root:

```sh
node examples/evm_browser/bundler_test/run_node.cjs
```

Native type check:

```sh
odin check examples/evm_browser/bundler_test -collection:onaz=lib -vet -vet-style \
  -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized \
  -vet-atomic-access -disallow-do -warnings-as-errors
```

Coverage:

- `eth_supportedEntryPoints` discovery, strict list decoding, RPC errors with
  data, malformed entries and oversized result limits over Fetch and provider.
- `eth_estimateUserOperationGas` for v0.7, v0.8 (paymaster AA94) and EIP-7702
  envelopes, including RPC errors with data, missing/duplicate/wrong-type and
  oversized results.
- `eth_sendUserOperation` for v0.7, v0.8 and pre-verified EIP-7702 fixtures,
  including structured rejection, wrong returned hash, malformed envelopes,
  wrong response ids and adapter/result size caps.
- `Bundler_Tracker` receipt tracking to success, revert and timeout
  (deadline and `max_polls`), identity/decode failures, RPC errors with data,
  stale ids and cancellation, over Fetch and provider.
- Cancellation and stale late replies at discovery, estimate, send, receipt
  tracking and policy steps; concurrent out-of-order replies on both adapters.
- `Fetch_Policy` retry limits: `eth_sendUserOperation` is never retried on
  transient failure, HTTP status, RPC rejection, attempt timeout or cancel;
  every case observes exactly one wire request.

The suite uses the pre-verified `Bundler_7702_Authorization` fixture from
`aa_test` and never runs key recovery. It also keeps every allocation inside
`mem.Tracking_Allocator` and asserts zero leaks and bad frees at shutdown.
