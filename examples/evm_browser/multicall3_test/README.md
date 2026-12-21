# multicall3_test

Opt-in `js_wasm32` Node fixture for typed asynchronous Multicall3 requests and
results through both browser Fetch and EIP-1193 provider adapters.

Run from the repository root:

```sh
node examples/evm_browser/multicall3_test/run_node.cjs
```

The runner builds a temporary strict `js_wasm32` module with a generated test
overlay, starts a loopback HTTP fixture, and drives the Fetch and provider
adapters. It checks exact aggregate3 request wire bytes, mixed success/failure
results, retained failed-call payload data after callback exit, allowFailure
policy rejection, result-count rejection, and that only `eth_call` is sent
(no broadcast or signing methods).

Pass an already-built module with `--wasm /path/to/module.wasm`.
