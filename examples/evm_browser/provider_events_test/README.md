# provider_events_test

Dedicated opt-in JS/WASM regression suite for explicit EIP-1193 provider events.
It builds its own `js_wasm32` module with `-define:EVM_PROVIDER_EVENTS=true`
using a generated test-file overlay, then drives it with the optional
`provider_events_host.js` wrapper and a dummy provider. The wrapper uses the
existing `host.js` bridge. The default example builds independently.

Run from the repository root:

```sh
node examples/evm_browser/provider_events_test/run_node.cjs
```

The runner removes its temporary build directory after the run. To test an
already-built opt-in module instead:

```sh
node examples/evm_browser/provider_events_test/run_node.cjs --wasm /path/to/events_test.wasm
```

Coverage includes all five event kinds, mask selection and empty masks, bounded
message serialization (UTF-8, escaping, cycles, hostile getters, depth and
oversized strings), visible invalid/oversize/reentrant/allocation failure
notifications, transfer-bounds failure with transfer free, explicit-provider
requirement with no global fallback, reentrant close/reopen, stale retained
listener containment, adapter destroy cleanup, missing/throwing provider event
methods, no recursive callback delivery, and opt-in WASM/heap/JS memory
measurements.
