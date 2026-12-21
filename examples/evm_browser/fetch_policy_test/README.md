# fetch_policy_test

Dedicated opt-in JS/WASM regression suite for the optional browser
`Fetch_Policy` wrapper in `lib/chain/evm/rpc/browser/fetch_policy*.odin`.

It builds its own `js_wasm32` module with `-o:speed`, strict flags and a
generated test-file overlay, then drives it with
`lib/chain/evm/rpc/browser/host.js`, a fake monotonic clock and deterministic
fake fetch promises. Existing default modules, adapter sources
and `host.js` are not modified by this suite.

Run from the repository root:

```sh
node examples/evm_browser/fetch_policy_test/run_node.cjs
```

To run an already-built test module:

```sh
node examples/evm_browser/fetch_policy_test/run_node.cjs --wasm /path/to/fetch_policy_test.wasm
```

The runner is split into support/context/basic/lifecycle/measure modules,
reports sizes, allocation parity and release ABBA latency (warmup, matched
callback sinks, several thousand paired ops), and removes its temporary build
directory after the run.
