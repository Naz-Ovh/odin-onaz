# onaz:chain/evm/rpc

Ethereum JSON-RPC 2.0 client in pure Odin, modelled on alloy's
provider/transport split and alloy-rpc-types semantics. It never handles
secrets: it only sends signed raw transaction bytes. Transports are a
tagged union with no vtables and no global state, so the same client works
over HTTP, an offline mock table, or a custom callback (WASM fetch or an
EIP-1193 bridge).

Import it as `import "onaz:chain/evm/rpc"` with `-collection:onaz=.`.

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
`transport_send`, and `parse_response`.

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

Types: `Block_Tag` (`u64` or `Block_Tag_Name`), `Call_Request` (all
`Maybe` fields), `Log`, `Log_Filter`, `Receipt`, `Transaction_Info`,
`Block_Header`, `Fee_History`, `Access_List_Entry`.

### Low-level

- `Transport :: union { Http_Transport, Mock_Transport, Custom_Transport }`.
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
- Responses: `parse_response(data, allocator) -> (Rpc_Response, Error)`
  exposes the raw `result` JSON text or `Rpc_Error{code, message, data}`;
  `parse_batch_responses`, `batch_response_find`,
  `batch_responses_destroy`, `rpc_response_destroy`.
- Destruction helpers for owned results: `log_destroy`,
  `logs_destroy`, `receipt_destroy`, `transaction_info_destroy`,
  `block_header_destroy`, `fee_history_destroy`, `error_destroy`.
- `client_next_id(c) -> u64` and the public `Client.max_response_bytes`
  cap (default `DEFAULT_MAX_RESPONSE_BYTES`, 4 MiB).

### Errors and ownership

`Error :: union { Transport_Error, Rpc_Error, Decode_Error }`. A
`Transport_Error` means no usable response was produced (including
`Response_Too_Large` past the response cap); `Rpc_Error` carries the
server's JSON-RPC error object; `Decode_Error` marks malformed or
unexpected payloads. `Rpc_Error.message` and `Rpc_Error.data` are owned:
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
| `client.odin` | Client lifecycle and the typed eth_* call wrappers |
| `decode.odin`, `decode_results.odin` | JSON-to-type decoding with partial-result cleanup |
| `live_test.odin` | Optional live test behind `#config(EVM_RPC_URL, "")` |
| `example/main.odin` | Runnable high-level and low-level example |
| `protocol_test.odin` | Request/response/batch/error/cap/transport tests |
| `calls_test.odin` | Offline typed-call tests with recorded geth/anvil-style JSON |

## Tests

```
odin check chain/evm/rpc -collection:onaz=. -no-entry-point -vet ...
odin test chain/evm/rpc -collection:onaz=. -vet ... -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run chain/evm/rpc/example -collection:onaz=.
```

All tests are offline through `Mock_Transport` (plus one `Custom_Transport`
test) and use recorded-style geth/anvil JSON for every typed call. They
cover QUANTITY/DATA edge cases (including `0x`, leading zeros and
overflow), null receipts/transactions, batch replies with out-of-order
ids, RPC error objects with revert bytes `data`, per-call method/params
matching, the response size cap, and zero leaks including error paths.
The live test runs only with `-define:EVM_RPC_URL=http://127.0.0.1:8545`
and is skipped when the define is empty.

## Credits

Semantics follow the JSON-RPC 2.0 and Ethereum JSON-RPC specifications
and Paradigm's alloy-rs / alloy-rpc-types design (MIT / Apache-2.0). This
is an original Odin implementation written against those public specs; no
upstream code is copied.
