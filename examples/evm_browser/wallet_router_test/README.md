# wallet_router_test

Standalone `js_wasm32` Node suite for the asynchronous wallet request router
over the real Fetch and injected-provider browser adapters. It builds its own
strict WASM module with the test-file overlay and runs against a local
loopback JSON-RPC fixture (no live chain, no credentials).

Run from the repository root:

```sh
node examples/evm_browser/wallet_router_test/run_node.cjs
```

To run an existing module:

```sh
node examples/evm_browser/wallet_router_test/run_node.cjs path/to/wallet_router_test.wasm
```

Coverage:
- All EIP-1193 methods over Fetch: `eth_chainId`, `eth_accounts`,
  `eth_requestAccounts`, `personal_sign`, `eth_sign`, `eth_signTypedData_v4`
  with and without a domain chain id, `eth_sendTransaction`,
  `wallet_switchEthereumChain`, safe-read passthrough, and a provider-adapter
  `eth_blockNumber`.
- Two origins pending at once with independent approval views and results.
- Cancel and wallet lock (`async_router_table_fail_all`) at Send, Approve and
  Submit, including stale replies after a slot is released.
- Chain switch while a typed-data request waits for approval; the pending
  request fails its post-approval chain check without signing.
- All four EIP-5792 methods through `wallet_calls`, including Submitted,
  Unknown/Not_Sent, status lookup, show status and submit exactly once.
- In-WASM `mem.Tracking_Allocator` assertion of zero leaks and zero bad frees,
  plus Node fixture checks for exactly one raw send and provider calls.
