# onaz:chain/sui/rpc

Sui legacy JSON-RPC 2.0 client in pure Odin, layered on
[`onaz:net/jsonrpc`](../../../net/jsonrpc/) and
[`onaz:chain/sui/core`](../core/). It provides typed read calls, dry run and
execution of signed BCS transactions, gas coin selection, a one-call
`pay_sui_and_execute` flow, and transaction waiting. Method names and JSON
shapes follow the Sui JSON-RPC OpenRPC specification and `@mysten/sui`'s
`SuiClient`.

Import it as `import rpc "onaz:chain/sui/rpc"` with `-collection:onaz=lib`
(package name `sui_rpc`).
Transports are a tagged union with no vtables and no global state: HTTP for a
live node, an offline mock table, or a custom callback. It never logs or
formats secrets; the local keypair copy inside `pay_sui_and_execute` is wiped
with `mem.zero_explicit` on every exit path.

## Example

```odin
import rpc "onaz:chain/sui/rpc"
import sui "onaz:chain/sui/core"

c := rpc.client_init(rpc.http_transport_init(rpc.TESTNET_RPC_URL))
defer rpc.client_destroy(&c)

owner, _ := sui.address_from_hex("0xa2d14fad...")
bal, err := rpc.get_balance(&c, owner)
if err != nil {
    rpc.error_destroy(&err)
    return
}
defer rpc.balance_destroy(&bal)

// One-call payment: reference gas price -> coin selection -> pay_sui ->
// dry run -> sign -> execute.
result, perr := rpc.pay_sui_and_execute(&c, keypair, recipient, 1_000_000)
if perr == nil {
    defer rpc.transaction_block_result_destroy(&result)
}
```

`example/main.odin` runs offline with the mock transport: it shows the
high-level `get_balance`, repeats the same call through the low-level
request writer, `transport_send`, `parse_response` and `decode_result_balance`,
then runs `pay_sui_and_execute` against mocked gas, coin, dry-run and execute
responses.

Network constants: `MAINNET_RPC_URL`, `TESTNET_RPC_URL`, `DEVNET_RPC_URL`,
`LOCALNET_RPC_URL`; defaults: `DEFAULT_COIN_TYPE` (`0x2::sui::SUI`),
`DEFAULT_GAS_BUDGET` (50,000,000 MIST), `GAS_COIN_PAGE_LIMIT` (50).

## API

### High-level (`[high]`)

- Client: `Client`, `client_init(transport, allocator) -> Client`,
  `client_destroy(c)` — owns transport resources; `client_next_id(c)`,
  `client_batch_send(request_bytes, allocator)` for low-level batches.
- Balances and coins:
  - `get_balance(c, owner, coin_type = DEFAULT_COIN_TYPE) -> Balance`
    (`suix_getBalance`; `total_balance` and optional
    `funds_in_address_balance` are strict `u128`).
  - `get_all_balances(c, owner) -> []Balance` (`suix_getAllBalances`).
  - `get_coins(c, owner, coin_type = DEFAULT_COIN_TYPE, cursor = "",
    limit = 0) -> Coin_Page` (`suix_getCoins`; empty cursor / zero limit send
    JSON `null`).
- Objects and chain info:
  - `get_object(c, id, options = Object_Data_Options{}) -> Object_Response`
    (`sui_getObject`; a missing object is reported in `Object_Response.error`,
    not as an RPC error).
  - `multi_get_objects(c, ids, options = Object_Data_Options{}) ->
    []Object_Response` (`sui_multiGetObjects`).
  - `get_reference_gas_price(c) -> u64` (`suix_getReferenceGasPrice`),
    `get_latest_checkpoint_sequence_number(c) -> u64`
    (`sui_getLatestCheckpointSequenceNumber`), `get_chain_identifier(c) ->
    string` (`sui_getChainIdentifier`).
- Transactions:
  - `dry_run_transaction_block(c, tx_bytes) -> Dry_Run_Result`
    (`sui_dryRunTransactionBlock`; effects status, gas used, balance changes
    and events).
  - `execute_transaction_block(c, tx_bytes, signatures, options =
    Transaction_Options{}, request_type = .Wait_For_Local_Execution) ->
    Transaction_Block_Result` (`sui_executeTransactionBlock`; digest and
    optional effects/balance changes/events).
  - `get_transaction_block(c, digest, options = Transaction_Options{}) ->
    Transaction_Block_Result` (`sui_getTransactionBlock`).
  - `query_events(c, filter, cursor = Event_Id{}, limit = 0,
    descending_order = false) -> Event_Page` (`suix_queryEvents`).
  - `wait_for_transaction(c, digest, timeout = 60s, poll = 1s) ->
    Transaction_Block_Result` — polls `get_transaction_block` until found;
    retries RPC "not found" errors, returns other errors immediately and
    `Operation_Error.Wait_Timeout` on expiry.
- Payment flow:
  - `select_gas_coins(c, owner, budget) -> []sui.Object_Ref` — pages SUI coins
    until their summed balance covers `budget`; returns
    `Operation_Error.Insufficient_Balance` when exhausted.
  - `pay_sui_and_execute(c, keypair, recipient, amount, gas_budget =
    DEFAULT_GAS_BUDGET)` — composes reference gas price, coin selection,
    core `pay_sui`, BCS encoding, dry run (failure returns
    `Operation_Error.Dry_Run_Failed`), signing and execution.
- Request option/type values: `Object_Data_Options`, `Transaction_Options`
  (all fields `Maybe(bool)`; omitted when nil), `Request_Type`
  (`.Wait_For_Effects_Cert`, `.Wait_For_Local_Execution`), `Event_Filter`
  (`Event_Filter_All`, `_Sender`, `_Transaction`, `_Move_Module`,
  `_Move_Event_Type`, `_Move_Event_Module`).
- Result types and destructors: `Balance`, `Coin`, `Coin_Page`,
  `Object_Data`, `Owner` (`Owner_Address`, `Owner_Object`, `Owner_Shared`,
  `Owner_Immutable`, `Owner_Consensus_Address`), `Object_Response`,
  `Object_Response_Error`, `Execution_Status`, `Gas_Used`, `Balance_Change`,
  `Transaction_Effects`, `Dry_Run_Result`, `Transaction_Block_Result`,
  `Event_Id`, `Event`, `Event_Page`. Release owned results with
  `balance_destroy`, `balances_destroy`, `coin_destroy`, `coin_page_destroy`,
  `object_data_destroy`, `object_response_destroy`, `object_responses_destroy`,
  `balance_changes_destroy`, `transaction_effects_destroy`,
  `dry_run_result_destroy`, `transaction_block_result_destroy`,
  `event_id_destroy`, `event_destroy`, `event_page_destroy`.

### Low-level (`[low]`)

- Transports: `Transport :: union { Http_Transport, Mock_Transport,
  Custom_Transport }`; `http_transport_init(url)` / `http_transport_destroy`,
  `Mock_Entry` / `Mock_Transport`, `Custom_Transport{user, send}`,
  `transport_send(t, request_bytes, allocator)`, `transport_destroy`.
- Request building on `strings.Builder`: `request_begin`, `request_end`,
  `batch_begin`, `batch_end`, `write_json_string`, `write_object_key`, and
  generic `param_raw`, `param_null`, `param_bool`, `param_string`, `param_int`,
  `param_uint`, `param_array_begin/end`, `param_object_begin/end`.
  Sui writers: `param_address`, `param_address_array`, `param_digest`,
  `param_string_array`, `param_u64_string`, `param_base64_bytes`,
  `param_object_options`, `param_transaction_options`, `param_event_id`,
  `param_event_filter`, `param_request_type`.
- Strict parsing: `parse_u64_string`, `parse_u128_string`,
  `parse_i128_string` (canonical decimal strings only; leading zeroes, signs
  where unsupported, whitespace and overflow are rejected),
  `parse_address`, `parse_object_digest` (Base58 → 32 bytes),
  `parse_base64_bytes` (strict padded Base64).
- Result decoders: `decode_result_balance`, `decode_result_all_balances`,
  `decode_result_coins`, `decode_result_object`, `decode_result_objects`,
  `decode_result_u64`, `decode_result_chain_identifier`,
  `decode_result_dry_run`, `decode_result_transaction_block`,
  `decode_result_events`.
- Response envelopes and errors: `Error :: union { Transport_Error,
  Rpc_Error, Decode_Error, sui.Error, Operation_Error }`,
  `parse_response`, `parse_batch_responses`, `batch_response_find`,
  `batch_responses_destroy`, `rpc_response_destroy`, `error_destroy`,
  `Client.max_response_bytes` (default 4 MiB), `DEFAULT_MAX_RESPONSE_BYTES`.

### Errors and ownership

`Transport_Error` means no usable response was produced (including
`Response_Too_Large` past the cap); `Rpc_Error` carries the server's error
object whose `message` and `data` are owned — call `error_destroy(&err,
allocator)` when done; `Decode_Error` marks malformed or unexpected payloads;
`sui.Error` carries core failures (bad BCS, signing, allocation);
`Operation_Error` covers local workflow failures. All returned result strings
and slices are owned by the caller and released with the matching destroy proc
or `delete`. Request options, filters and filter strings are borrowed for the
duration of the call.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | URL/default constants, error union, request/result types and destroy procs |
| `transport.odin` | Transport union, HTTP/mock aliases, custom callback and send/destroy |
| `json_write.odin` | Sui parameter writers (addresses, options, events, Base64, request type) |
| `parse.odin` | Strict numeric/address/digest/Base64 parsers, response wrappers, JSON helpers |
| `decode.odin` | JSON field decoders for strings, bools, u64/u128/i128 and owners |
| `decode_results_a.odin` | Balance, coin page, object and chain-identifier decoders |
| `decode_results_b.odin` | Effects, balance changes, dry run, transaction block and event decoders |
| `client.odin` | Client lifecycle and typed Sui JSON-RPC methods |
| `flow.odin` | Gas coin selection, `pay_sui_and_execute` and `wait_for_transaction` |
| `protocol_test.odin` | Strict number/address/digest/Base64 tests, request builder and response envelope |
| `calls_test.odin` | Offline typed-call tests with recorded Sui responses, paging, missing object, RPC error, exact execute params and dry-run failure |
| `flow_test.odin` | Gas selection paging/insufficient balance, payment flow, dry-run failure and transaction waiting |
| `live_test.odin` | Optional live test behind `#config(SUI_RPC_URL, "")` |
| `test_data_test.odin` | Trimmed recorded Sui response fixtures and shared addresses |
| `example/main.odin` | Offline mock demo: balance high/low level and `pay_sui_and_execute` |

## Tests

```sh
odin check chain/sui/rpc -collection:onaz=. -no-entry-point \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref \
  -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin test chain/sui/rpc -collection:onaz=. \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref \
  -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run chain/sui/rpc/example -collection:onaz=.
```

All default tests are offline over `Mock_Transport` / `Custom_Transport`,
using trimmed real responses recorded in the Sui OpenRPC examples for every
typed call. Coverage includes strict u64/u128/i128 string edges, Base58 digest
and Base64 parsing, coin and event paging cursors, a missing object reporting
`notExists` in `SuiObjectResponse.error`, JSON-RPC error objects, an execute
request whose params contain the exact Base64 transaction bytes and serialized
signature produced by a core-signed `pay_sui`, a failed dry-run status,
gas-coin paging and insufficient balance, successful and failing payment
flows, immediate/retried/timed-out `wait_for_transaction`, and zero leaks.
Live HTTP runs only with `-define:SUI_RPC_URL=https://...` and is skipped when
empty.

## Credits

Method names, parameters, JSON shapes and the trimmed response fixtures follow
the Sui JSON-RPC OpenRPC specification (version 1.81.1) from
[MystenLabs/sui](https://github.com/MystenLabs/sui) and the `SuiClient`
behavior of [MystenLabs/ts-sdks](https://github.com/MystenLabs/ts-sdks)
(`@mysten/sui`), both Apache-2.0. The JSON-RPC 2.0 specification informed the
envelope handling. Transport, request building and envelope parsing reuse the
repository's own `onaz:net/jsonrpc`; Sui addresses, BCS transactions, signing
and digests reuse `onaz:chain/sui/core`. This is an original Odin
implementation written against those public specifications; no upstream source
code was copied.
