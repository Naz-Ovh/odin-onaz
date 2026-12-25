# ens_test

Opt-in `js_wasm32` Node fixture for asynchronous ENS resolution through the
browser Fetch adapter.

Run from the repository root:

```sh
node examples/evm_browser/ens_test/run_node.cjs
```

The runner builds a temporary strict `js_wasm32` module with a generated test
overlay, starts a loopback HTTP JSON-RPC fixture, and drives the Fetch adapter
against it. It checks exact `eth_call` wire calldata and block tags for
`async_resolve_address`, `async_get_text` and `async_lookup_address`, known
answers for address, text and confirmed reverse resolution, the forward-check
mismatch rejection, shared resolver and block tag across reverse and forward
steps, malformed ABI rejection, JSON-RPC revert delivery, and that only
`eth_call` is sent.

Pass an already-built module with `--wasm /path/to/module.wasm`.
