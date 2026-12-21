# simulation_test

Isolated opt-in `js_wasm32` regression suite for
`rpc.eth_call_params_write` through the default browser `Fetch_Adapter` and
`Provider_Adapter`. It builds its own strict WASM module with a generated
test-file overlay and uses deterministic fake fetch/provider channels; no
existing example module, adapter or `host.js` is modified.

Run from the repository root:

```sh
node examples/evm_browser/simulation_test/run_node.cjs
```

Coverage:
- Exact Geth wire params for state overrides, block overrides, block selector
  numbers/tags, `null` placeholder when only block overrides are present, zero
  quantities, empty bytes/state/stateDiff/accessList, and empty override
  objects, asserted on both fetch raw body and provider `request(args)`.
- Result propagation and JSON-RPC revert error code/message/data parity across
  fetch and provider adapters.
- All builder validation failures (fees, block selector, block gasLimit,
  state/stateDiff conflict, duplicate accounts/slots, nil builder) return their
  `Simulation_Error` with zero fetch/provider requests and zero callbacks.
- Typed helper entry points (`fetch_adapter_begin_simulation` and
  `provider_adapter_begin_simulation`) preserve mapped validation errors,
  exact wire params, borrowed-param lifetime, RPC error propagation, and OOM
  allocation failures with zero dispatch or pending slots. A five-account /
  five-slot fixture exercises both validation-scratch and request-allocation
  failure points through `rpc.simulate_call_begin` and the existing adapter
  dispatch cleanup path.

Limits:
- Browser adapters expose only method + raw params-array entry points, not
  prebuilt request bytes or explicit ids. The fixture builds the params array
  with `eth_call_params_write`, then the default adapter validates/re-encodes
  the envelope with its own session id, so custom ids/envelopes and adapter
  byte-level send paths are not exercised.
- Validation is client-side only; nodes still enforce fork/gas/precompile
  rules. The suite uses a fake provider and fake fetch, no live chain or HTTP.
- Provider cancellation cannot abort the underlying wallet promise; the suite
  only exercises one request/response or rejection per call.

Contract needed for better adapter ergonomics:
- Add default adapter entry points accepting a prebuilt `eth_call` params/body
  (or a shared request builder that assigns the session id and calls
  `eth_call_params_write` directly), so callers avoid re-validation/re-encoding
  and can reuse the committed checked writer without manually wrapping params
  arrays.
- Keep id registration, capacity checks, stale-id rejection and atomic failure
  rollback inside that entry point, with the same error/callback semantics as
  the existing adapters.
