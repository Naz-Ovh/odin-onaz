# onaz:chain/evm/rpc

Ethereum JSON-RPC 2.0 client in pure Odin, modelled on alloy's
provider/transport split and alloy-rpc-types semantics. It never handles
secrets: it only sends signed raw transaction bytes. Transports are a
tagged union with no vtables and no global state, so the same client works
over HTTP, a WebSocket (`ws://`/`wss://`) connection, an offline mock table,
or a custom callback (WASM fetch or an EIP-1193 bridge). The WebSocket
transport also provides `eth_subscribe` pub/sub with a bounded notification
queue and no hidden threads: the caller drives every read.

Import it as `import rpc "onaz:chain/evm/rpc"` with `-collection:onaz=lib`
(package name `evm_rpc`).

## Example

```odin
import "core:fmt"
import "core:strings"
import rpc "onaz:chain/evm/rpc"

mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
    {
        method = "eth_chainId",
        params = "[]",
        response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
    },
}}
// Live HTTP alternative:
//   c := rpc.client_init(rpc.http_transport_init("https://eth.llamarpc.com"))
c := rpc.client_init(mock)
defer rpc.client_destroy(&c)

cid, err := rpc.chain_id(&c)
if err != nil {
    return
}
fmt.println("chain id", cid)
```

A complete runnable program is in `example/main.odin`; it shows the
high-level call and then the same request through the low-level builder,
`transport_send`, and `parse_response`, plus a mocked WebSocket subscription
through an in-memory frame source, `parse_subscription_notification` and
`Subscription_Queue`.

WebSocket subscriptions:

```odin
// Live: c := rpc.client_init(rpc.ws_transport_init("wss://node.example"))
sub, err := rpc.subscribe_new_heads(&c)
if err != nil { return }
defer rpc.subscription_destroy(&sub)
event, nerr := rpc.subscription_next(&c, &sub)
if nerr == nil {
    // event is Block_Header, Log or types.Hash depending on the subscription
    rpc.subscription_event_destroy(&event)
}
_ = rpc.unsubscribe(&c, &sub)
```

## API

### High-level

- `Client`, `client_init(transport, allocator) -> Client`,
  `client_destroy(c)` — owns transport resources.
- `chain_id(c) -> u64`, `block_number(c) -> u64`.
- `get_balance(addr, block) -> U256`,
  `get_transaction_count(addr, block) -> u64`.
- `gas_price(c) -> U256`,
  `max_priority_fee_per_gas(c) -> U256`.
- `fee_history(block_count, newest, percentiles) -> Fee_History`.
- `estimate_gas(call) -> u64`, `call(call, block) -> []u8`.
- `send_raw_transaction(raw) -> Hash`.
- `get_transaction_receipt(hash) -> Maybe(Receipt)`,
  `get_transaction_by_hash(hash) -> Maybe(Transaction_Info)`,
  `get_block_by_number(tag, full_txs=false) -> Maybe(Block_Header)`.
- `get_logs(filter) -> []Log`, `get_code(addr, block) -> []u8`,
  `get_storage_at(addr, slot, block) -> U256`.
- `client_batch_send(request_bytes, allocator) -> []Rpc_Response` —
  sends a batch and parses the response array; match by id with
  `batch_response_find`.
- Subscriptions (require a `Ws_Transport`):
  `subscribe_new_heads(c) -> (Subscription, Error)`,
  `subscribe_logs(c, filter) -> (Subscription, Error)`,
  `subscribe_pending_txs(c) -> (Subscription, Error)`;
  `subscription_next(c, &sub, allocator) -> (Subscription_Event, Error)`;
  `unsubscribe(c, &sub) -> Error`. `subscription_destroy` releases a
  handle and `subscription_event_destroy` releases a `Block_Header` or `Log`
  event.

Types: `Block_Tag` (`u64` or `Block_Tag_Name`), `Call_Request` (all
`Maybe` fields), `Log`, `Log_Filter`, `Receipt`, `Transaction_Info`,
`Block_Header`, `Fee_History`, `Access_List_Entry`, `Subscription`,
`Subscription_Kind`, `Subscription_Event` (`Block_Header` | `Log` |
`types.Hash`).

### Low-level

- `Transport :: union { Http_Transport, Mock_Transport, Custom_Transport,
  Ws_Transport }`.
- `ws_transport_init(url, options := WS_TRANSPORT_DEFAULT, allocator) ->
  Ws_Transport` — lazily dials one `onaz:net/ws` connection, sends each
  request as a text frame and matches responses by JSON-RPC id. Notifications
  arriving while waiting for a response go into the bounded queue.
  `Ws_Transport_Options{connect: ws.Connect_Options, queue_capacity}`
  controls connect/socket timeouts (including `read_timeout`), message size
  cap and queue bound (default `DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY` = 64).
  `ws_transport_init_frames(source, options, allocator)` drives the same
  transport from a custom `Ws_Frame_Source{user, send_text, recv_text}` for
  embedding or offline tests; `ws_transport_destroy` closes it. Queue
  overflow returns `Transport_Error.Subscription_Queue_Full`; WebSocket
  wire/connect failures return `Transport_Error.Ws_Failed`. There is no
  hidden reader thread: only `transport_send` and `subscription_next` read.
  `onaz:net/ws` only exposes a socket timeout at connect time
  (`ws.Connect_Options.read_timeout`), so per-call timeout is not exposed.
- `http_transport_init(url) -> Http_Transport`,
  `http_transport_destroy`, `transport_destroy`,
  `transport_send(transport, request_bytes, allocator) -> ([]u8, Error)`.
  `Http_Transport` posts JSON through `onaz:net/http` and reuses
  keep-alive connections via its `http.Pool`; `Mock_Transport` matches
  `method` + exact params JSON against `Mock_Entry{method, params,
  response}` (`params == ""` is a wildcard) and rewrites the response's
  top-level id; `reverse_batch` returns batch replies out of order.
  `Custom_Transport` calls `send(user, request, allocator)`.
- Request builder on a `strings.Builder`: `request_begin(b, id, method)`,
  `request_end`, `batch_begin`, `batch_end`, and param writers
  `param_quantity_u64`, `param_quantity_u256`, `param_address`,
  `param_hash`, `param_bytes`, `param_block_tag`, `param_call_object`,
  `param_log_filter`, `param_percentiles`, `param_string`,
  `param_bool`, `param_null`, `param_raw`. They write JSON directly
  with no intermediate allocations.
- Strict parsing: `parse_quantity_u256`, `parse_quantity_u64`,
  `parse_data_bytes`, `parse_data_address`, `parse_data_hash`.
  QUANTITY accepts `0x0` and minimal hex, rejecting `0x` and leading
  zeros; DATA requires a 0x prefix and an even digit count.
- Subscription primitives: `parse_subscription_notification(data,
  allocator) -> (sub_id, result_raw, Error)` parses one
  `eth_subscription` notification (owned strings; release with
  `subscription_notification_destroy`), and `Subscription_Queue` is the
  bounded FIFO: `subscription_queue_init(capacity, allocator)`,
  `subscription_queue_len`, `subscription_queue_push` (returns
  `Subscription_Queue_Full` when at capacity and takes ownership on
  success), `subscription_queue_pop`, `subscription_queue_destroy`. The zero
  queue is valid and uses the default capacity on first push.
- Responses: `parse_response(data, allocator) -> (Rpc_Response, Error)`
  exposes the raw `result` JSON text or `Rpc_Error{code, message, data}`;
  `parse_batch_responses`, `batch_response_find`,
  `batch_responses_destroy`, `rpc_response_destroy`.
- Destruction helpers for owned results: `log_destroy`,
  `logs_destroy`, `receipt_destroy`, `transaction_info_destroy`,
  `block_header_destroy`, `fee_history_destroy`, `error_destroy`.
- `client_next_id(c) -> u64` and the public `Client.max_response_bytes`
  cap (default `DEFAULT_MAX_RESPONSE_BYTES`, 4 MiB).

### Optional deadlines and retries

`Async_Policy` coordinates individual requests using caller-owned slots.
It never sends a request or starts a timer. Keep one stable endpoint list
for its lifetime and mark an endpoint verified only after checking its live
chain ID. Use the same monotonic time unit throughout.

1. Call `async_policy_init` with slot storage and verified endpoints. Submit
   the actual RPC method and timeout durations to `async_policy_submit`.
   Zero disables a timeout. Keep the original method and parameters stable
   for every attempt associated with the returned logical ID.
2. For `.Start_Attempt`, build a request with `async_begin` on the selected
   endpoint. Before sending it, call `async_policy_mark_started` with the
   logical ID, attempt, new session request ID and current time. Send only on
   status `.Ok` and action `.None`. Otherwise cancel the newly built session
   request and release its bytes. Cancel the logical operation if building
   the request failed.
3. Capture the three IDs with the transport callback. Pass them and the
   transport outcome to `async_policy_on_event` before consuming a session
   entry. Ignore `.Stale`. On a timely successful transport completion,
   call `async_complete` to validate and decode the response. A successful
   transport can still carry an RPC error.
4. For `.Retry_Scheduled`, release the old attempt on the returned endpoint.
   The next `.Start_Attempt` selects the next verified endpoint. Only
   allowlisted reads can retry after attempt timeout or HTTP/WebSocket
   transport failure. RPC errors, unknown methods and writes never retry.
5. After each transition, use `async_policy_next_deadline` to arm one host
   timer or disarm it when no deadline remains. On expiry drain
   `async_policy_advance` at the current tick until status `.None`.
   The overall deadline takes precedence over a simultaneous attempt timeout.

`async_policy_cancel` ends one logical operation. To cancel a group, call
`async_policy_cancel_group` until status `.None`. Abort outstanding transport
work for each cancelled or timed-out request. A timed-out broadcast can
still reach the network. Discard old callbacks and timers before reinitializing
the policy, since logical IDs restart at one.

### Errors and ownership

`Error :: union { Transport_Error, Rpc_Error, Decode_Error }`. A
`Transport_Error` means no usable response was produced (including
`Response_Too_Large` past the response cap, `Ws_Failed` for WebSocket
failures, and `Subscription_Queue_Full` when the notification queue is
full); `Rpc_Error` carries the server's JSON-RPC error object;
`Decode_Error` marks malformed or unexpected payloads. `Rpc_Error.message` and `Rpc_Error.data` are owned:
call `error_destroy(&err, allocator)` when done with a returned error
(and `rpc_response_destroy` for a parsed `Rpc_Response`). Returned bytes
from `call`/`get_code` are deleted by the caller; `Maybe` results own
their slices after unwrapping and are released with the matching destroy
proc. `Call_Request` and `Log_Filter` borrow caller memory.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | Error union, response and typed result structs, block tag, filters, destroy proc |
| `json_write.odin` | JSON escaping, request/batch builder, param writers |
| `json_parse.odin` | Raw JSON envelope scanner, strict QUANTITY/DATA parsing, response/batch parsing |
| `transport.odin` | Transport union, HTTP pool transport, mock table, custom callback |
| `ws_transport.odin` | Compatibility adapters for generic WebSocket transports and frame sources |
| `subscription.odin` | Subscription compatibility wrappers and Ethereum event decoding |
| `client.odin` | Client lifecycle and the typed eth_* call wrappers |
| `decode.odin`, `decode_results.odin` | JSON-to-type decoding with partial-result cleanup |
| `live_test.odin` | Optional live test behind `#config(EVM_RPC_URL, "")` |
| `live_ws_test.odin` | Optional live WebSocket subscription test behind `#config(EVM_WS_URL, "")` |
| `example/main.odin` | Runnable high-level and low-level example |
| `protocol_test.odin` | Request/response/batch/error/cap/transport tests |
| `calls_test.odin` | Offline typed-call tests with recorded geth/anvil-style JSON |
| `subscription_test.odin` | Offline notification parsing, queue overflow, interleaved response/notification, unsubscribe and frame-source transport tests |

## Tests

```
odin check chain/evm/rpc -collection:onaz=. -no-entry-point -vet ...
odin test chain/evm/rpc -collection:onaz=. -vet ... -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run chain/evm/rpc/example -collection:onaz=.
```

All default tests are offline: `Mock_Transport` and `Custom_Transport` for
typed calls, and an in-memory `Ws_Frame_Source` for the WebSocket transport
(no real sockets). They use recorded-style geth/anvil JSON for every typed
call and recorded-style geth `eth_subscription` notifications for `newHeads`,
`logs` and `newPendingTransactions`. They cover QUANTITY/DATA edge cases
(including `0x`, leading zeros and overflow), null receipts/transactions,
batch replies with out-of-order ids, RPC error objects with revert bytes
`data`, per-call method/params matching, the response size cap, notification
parsing, interleaved response/notification ordering, bounded-queue overflow,
unsubscribe (including a `false` result), and zero leaks including error
paths. Live HTTP runs only with `-define:EVM_RPC_URL=http://127.0.0.1:8545`
and live WebSocket only with `-define:EVM_WS_URL=wss://...`; both are skipped
when empty.

## Credits

Semantics follow the JSON-RPC 2.0 and Ethereum JSON-RPC specifications
and Paradigm's alloy-rs / alloy-rpc-types and `PubSubFrontend`
(`subscribe_blocks` / `subscribe_logs`) design (MIT / Apache-2.0). This
is an original Odin implementation written against those public specs; no
upstream code is copied. WebSocket framing and transport reuse the
repository's own `onaz:net/ws` package (RFC 6455).

The chain-independent transports, request and batch writers, response envelopes, and WebSocket notification queue live in [`net/jsonrpc`](../../../net/jsonrpc/). Existing `rpc` names remain available through aliases or compatibility wrappers; Ethereum methods, value writers, decoders and subscription event types remain here.

Compatibility limitation: `Ws_State` now aliases the generic state, so its `io` field has type `jsonrpc.Ws_Frame_Source`; direct assignment from `rpc.Ws_Frame_Source` no longer compiles. Use `rpc.ws_transport_init_frames` for the original callback signature.
