# nft_test

Dedicated opt-in `js_wasm32` regression suite for committed `async_nft`,
`async_nft_batch`, `async_token_metadata` and `async_permit` typed reads over
the default browser `Fetch_Adapter` and `Provider_Adapter`. It builds its own
strict WASM module with a generated test-file overlay and drives it through
local deterministic Fetch/Provider channels. The default example builds
independently and no production host code is modified.

Run from the repository root:

```sh
node examples/evm_browser/nft_test/run_node.cjs
```

To test an already-built WASM module:

```sh
node examples/evm_browser/nft_test/run_node.cjs --wasm /path/to/nft_test.wasm
```

Coverage:
- Exact request parity across Fetch and Provider for ERC-721 `ownerOf`,
  `balanceOf`, `getApproved`, and `isApprovedForAll`; ERC-1155 `balanceOf`,
  `isApprovedForAll`, and `balanceOfBatch`; ERC-20 `name`, `symbol`,
  `decimals`, `totalSupply`; ERC-721 `tokenURI`; ERC-1155 `uri`; permit
  `nonces`; and `DOMAIN_SEPARATOR`, including default and explicit block tags.
- Typed result decoding for addresses, U256 balances and arrays, booleans,
  metadata strings, decimals, and EIP-2612 nonces and domain separators.
- Failure verification for wrong shapes, scalar/array length bounds, oversized
  string length words, truncated/trailing payloads, invalid padding, overflow,
  and malformed hex.
- Bounded calldata and report lengths; every request uses only `eth_call`,
  initialization is idle, and no signing, dispatch, or broadcast method runs.
