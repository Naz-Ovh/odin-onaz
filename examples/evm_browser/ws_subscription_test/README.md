# ws_subscription_test

Dedicated opt-in `js_wasm32` Node suite for browser WebSocket subscriptions
(`-define:EVM_WS_SUBSCRIPTIONS=true`). It builds its own strict WASM module
with a generated test-file overlay and drives it against a local loopback
WebSocket JSON-RPC fixture. No default sample or library source is modified.

Run from the repository root:

```sh
node examples/evm_browser/ws_subscription_test/run_node.cjs
```

To run an already-built module:

```sh
node examples/evm_browser/ws_subscription_test/run_node.cjs --wasm /path/to/ws_subscription_test.wasm
```

Coverage:

- `ws_adapter_set_notification_callback` setup, nil-adapter rejection and
  oversized limit overflow rejection.
- `eth_subscribe` `newHeads` notification parsed and delivered with the
  native test vector result; `ws_subscription_decode_new_heads` probe checks
  every header field.
- `eth_subscribe` `logs` notification delivered and decoded by
  `ws_subscription_decode_log` probe with native test vector fields.
- `eth_unsubscribe` request carries the exact subscription id, returns
  `true`, and the fixture stops delivering notifications after it.
- Valid-JSON malformed subscription payloads (wrong subscription id type)
  and oversized notifications report through the callback without closing
  the channel.
- Server close fails the pending request with `Ws_Failed`; the next request
  reconnects and re-subscribing still delivers notifications.
- Malformed raw frames (invalid JSON, id-less non-string method, id-less
  object without method, response with both result and error) fail the
  pending request with `Ws_Failed`, close/unregister the channel, and the
  next request reconnects cleanly.

The fixture binds `127.0.0.1` only and uses the public native subscription
vectors from `lib/chain/evm/rpc/browser/ws_subscription_test.odin`.
