# contract_test

Opt-in `js_wasm32` Node fixture for the committed typed `contract_function`
API through real Fetch and EIP-1193 provider adapters. It reuses the existing
`examples/evm_browser/fixture_server.cjs` and `fixture_evm.cjs` fixtures.

Run from the repository root:

```sh
node examples/evm_browser/contract_test/run_node.cjs
```

Coverage includes selector parity, exact `balanceOf(address)` call wire for
Fetch and provider adapters, borrowed callback-result lifetime with calldata
released immediately after begin, malformed result rejection, decoded
`client.Revert` handling, retained typed `U256` results, and no broadcast or
signing methods. Pass `--wasm /path/to/module.wasm` to test a prebuilt module.
