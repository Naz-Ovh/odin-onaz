# aa_test

Standalone Node + `js_wasm32` regression suite for committed R8/R9/R10
codecs. It builds a release ThinLTO module with strict vet flags and exact
post-link exports, then runs deterministic assertions inside WASM under
`mem.Tracking_Allocator`.

Run from the repository root:

```sh
node examples/evm_browser/aa_test/build_wasm.cjs --strict
node examples/evm_browser/aa_test/run_node.cjs
```

To run an existing module:

```sh
node examples/evm_browser/aa_test/run_node.cjs --wasm /path/to/aa_test.wasm
```

Native type check:

```sh
odin check examples/evm_browser/aa_test -collection:onaz=lib -vet -vet-style \
  -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized \
  -vet-atomic-access -disallow-do -warnings-as-errors
```

Coverage:
- Async EIP-1271 and ERC-6492 requests, canonical decode, and malformed
  rejection.
- ERC-4337 v0.7/v0.8 packing and hashing, zero-heap `bundler_request`
  encoding, ERC-7769 gas/AA94, discovery, send result hash binding, receipt
  and byHash decoding.
- EIP-5792 capabilities (atomic Unsupported), sendCalls params/policy,
  calls status, and `Batch_Registry` duplicate/origin binding.
- R10 `evm_indexer` planner split/complete, cursor reorg/dedup, and live
  disconnect/backfill/streaming transitions.

No network requests, credentials, or production host code are involved.
Every in-WASM run asserts zero leaks and zero bad frees.
