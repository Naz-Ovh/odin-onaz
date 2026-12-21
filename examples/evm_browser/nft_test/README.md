# nft_test

Dedicated opt-in `js_wasm32` regression suite for committed `async_nft` typed
reads over the default browser `Fetch_Adapter` and `Provider_Adapter`. It
builds its own strict WASM module with a generated test-file overlay and
drives it through local deterministic Fetch/Provider channels. The default
example builds independently and no production host code is modified.

Run from the repository root:

```sh
node examples/evm_browser/nft_test/run_node.cjs
```

To test an already-built WASM module:

```sh
node examples/evm_browser/nft_test/run_node.cjs --wasm /path/to/nft_test.wasm
```

Coverage:
- Exact request parity for ERC-721 `ownerOf`, `balanceOf`, `getApproved`, and
  `isApprovedForAll`, plus ERC-1155 `balanceOf` and `isApprovedForAll`, across
  both Fetch and Provider adapters, including default and explicit block tags.
- Typed scalar result decoding for addresses, U256 balances, and booleans on
  both adapters.
- Wrong result shape rejection for every typed decoder (short/long words,
  invalid address padding, invalid bool, invalid bool padding, and JSON null).
- Initialization dispatches no request, creates no pending slot, and performs
  no signing or dispatch method; the whole suite uses only `eth_call`.
