# onaz:chain/solana/rpc

Solana JSON-RPC 2.0 client in pure Odin, layered on `onaz:net/jsonrpc` for
transports, request/envelope handling and WebSocket subscriptions and on
`onaz:chain/solana/core` for `Pubkey`, `Signature`, `Hash`, messages and
transactions. It never handles secrets: signing stays in `chain/solana/core`
and this package only sends serialized transaction bytes. Transports are the
generic tagged union from `net/jsonrpc` (HTTP, WebSocket, offline mock table
or custom callback), so there are no vtables or global state.

Import it as `import rpc "onaz:chain/solana/rpc"` with `-collection:onaz=lib`
(package name `sol_rpc`).
Cluster constants `MAINNET_BETA_URL`, `DEVNET_URL` and `TESTNET_URL` are
provided; any custom URL can be passed to `http_transport_init` or
`ws_transport_init`.

## Example

```odin
import rpc "onaz:chain/solana/rpc"

c := rpc.client_init(rpc.http_transport_init(rpc.DEVNET_URL))
defer rpc.client_destroy(&c)

bh, err := rpc.get_latest_blockhash(&c)
if err != nil {
    return
}
// build and sign a core.Transaction with bh.value.blockhash, then:
sig, send_err := rpc.send_transaction(&c, tx, rpc.Send_Transaction_Options{skip_preflight = true})
```

A complete runnable mock program is in `example/main.odin`: it fetches a
blockhash, builds a System transfer with `chain/solana/core`, signs it, sends
it through `Mock_Transport`, and repeats the send through the low-level param
writers, `client_call_raw` and `decode_result_signature`.

## API

### High-level

- `Client`, `client_init(transport, allocator) -> Client`,
  `client_destroy(c)` — wraps `net/jsonrpc`'s client and takes ownership of
  the transport. `client_next_id(c)`, `client_call_raw(c, method, params,
  allocator) -> raw_result`, `client_batch_send(c, request_bytes, allocator)`.
- `Commitment` (`Processed`, `Confirmed`, `Finalized`) and
  `DEFAULT_COMMITMENT`. Every method that accepts a commitment uses it.
- Accounts and balances: `get_balance(c, pubkey, commitment)` ->
  `Balance_Result{ctx, value}`, `get_account_info(c, pubkey, commitment)` ->
  `Account_Info_Result` (base64 data decoded into bytes; `value` is an unset
  `Maybe` for a missing account), `get_multiple_accounts(c, pubkeys,
  commitment)` -> `Multiple_Accounts_Result`.
- Blockhash, fees, rent: `get_latest_blockhash(c, commitment)`,
  `get_fee_for_message(c, message_or_bytes, commitment)`,
  `get_minimum_balance_for_rent_exemption(c, data_len, commitment)`.
- Status and transactions: `get_signature_statuses(c, signatures,
  search_transaction_history)`, `get_transaction(c, signature, encoding,
  commitment)` (`Transaction_Encoding.Json` or `.Base64`; returns
  `Maybe(Transaction_Info)`), `get_slot(c, commitment)`,
  `get_block_height(c, commitment)`, `get_recent_prioritization_fees(c,
  accounts)`.
- SPL token helpers: `get_token_accounts_by_owner(c, owner,
  Token_Account_Filter{mint=...} or {program_id=...}, commitment)` (jsonParsed
  decoding), `get_token_account_balance(c, token_account, commitment)`.
- Sending: `request_airdrop(c, pubkey, lamports, commitment)`,
  `simulate_transaction(c, tx_or_bytes, commitment, options)` returning
  `Simulate_Transaction_Result{ctx, value{err, logs, units_consumed}}`, and
  `send_transaction(c, tx_or_bytes, options)` returning a `core.Signature`.
  `Send_Transaction_Options` carries `skip_preflight`,
  `preflight_commitment` and `max_retries`; `Simulate_Transaction_Options`
  carries `sig_verify` and `replace_recent_blockhash`.
- Confirmation: `confirm_transaction(c, signature, commitment, timeout,
  poll)` polls `getSignatureStatuses` until the commitment level is reached
  and returns `Confirm_Error.Timeout` or `Confirm_Error.Transaction_Failed`
  on failure; `send_and_confirm(c, tx, options, commitment, timeout, poll)`
  combines send and confirmation.
- WebSocket subscriptions (require a `Ws_Transport`):
  `account_subscribe(c, pubkey, commitment)`,
  `signature_subscribe(c, signature, commitment)`,
  `logs_subscribe(c, filter, commitment)` (`Logs_Filter` all or
  mentions), `slot_subscribe(c)`; `account_next`, `signature_next`,
  `logs_next`, `slot_next` decode the next notification into
  `Account_Update`, `Signature_Update`, `Logs_Update` or `Slot_Update`;
  `unsubscribe(c, &sub)` and `subscription_destroy(&sub)`. Decoded updates
  have matching `*_update_destroy` helpers for owned err/log strings.

### Low-level

- Transports re-exported from `net/jsonrpc`: `Transport`,
  `Http_Transport` / `http_transport_init`, `Mock_Transport` /
  `Mock_Entry`, `Custom_Transport`, `Ws_Transport` / `Ws_Frame_Source` /
  `ws_transport_init` / `ws_transport_init_frames`, `transport_destroy`,
  `transport_send`, `parse_response`, `parse_batch_responses`,
  `batch_response_find`, `batch_responses_destroy`.
- Request builders on a `strings.Builder` (usable with any `net/jsonrpc`
  client): `request_begin`, `request_end`, `batch_begin`, `batch_end`,
  `param_string`, `param_int`, `param_uint`, `param_bool`, `param_null`,
  `param_raw`, `param_array_begin/end`, `param_object_begin/end`,
  `write_object_key`. Solana param writers: `param_pubkey`, `param_hash`,
  `param_signature`, `param_base64_bytes`, `param_pubkeys`,
  `param_signatures`, `param_commitment`, `param_commitment_config`,
  `param_account_config`, `param_token_accounts_config`,
  `param_signature_statuses_config`, `param_get_transaction_config`,
  `param_send_transaction_config`, `param_simulate_transaction_config`,
  `param_token_account_filter`, `param_logs_filter`,
  `param_rent_exemption_length`.
- Strict value parsers: `parse_pubkey`, `parse_signature`, `parse_hash`,
  `parse_commitment`, `parse_base64_bytes`.
- Result decoders taking raw JSON result text and returning this package's
  `Error`: `decode_result_balance`, `decode_result_account_info`,
  `decode_result_multiple_accounts`, `decode_result_latest_blockhash`,
  `decode_result_fee_for_message`, `decode_result_minimum_balance`,
  `decode_result_signature_statuses`, `decode_result_transaction` (plus
  `_json` / `_base64` convenience), `decode_result_slot`,
  `decode_result_block_height`, `decode_result_recent_prioritization_fees`,
  `decode_result_token_accounts_by_owner`,
  `decode_result_token_account_balance`, `decode_result_signature`,
  `decode_result_simulate_transaction`.
- Notification primitives: `parse_subscription_notification`,
  `parse_account_notification`, `parse_signature_notification`,
  `parse_logs_notification`, `parse_slot_notification`,
  `decode_account_update`, `decode_signature_update`, `decode_logs_update`,
  `decode_slot_update`, and the generic bounded `Subscription_Queue`
  (`subscription_queue_init/push/pop/take/len/destroy`,
  `Subscription_Notification`, `subscription_notification_destroy`).

### Errors and ownership

`Error :: union { Transport_Error, Rpc_Error, Decode_Error, Confirm_Error }`.
`Rpc_Error.message` and `.data` are owned; call `error_destroy(&err,
allocator)` when done with a returned error (and `rpc_response_destroy` for a
parsed `Rpc_Response`). Owned result slices/strings are released by the
matching `*_destroy` helper with the same allocator (`account_info_destroy`,
`multiple_accounts_result_destroy`,
`signature_statuses_result_destroy`, `transaction_info_destroy`,
`token_accounts_result_destroy`, `token_account_balance_result_destroy`,
`simulate_transaction_result_destroy`, `prioritization_fees_destroy`,
`subscription_destroy`) or `delete` for returned raw JSON. Request option
structs and filters borrow caller memory.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | Error unions, cluster URLs, Commitment, typed result/update structs and destroy helpers |
| `json_write.odin` | JSON request/param writers including Base58 keys, Base64 bytes and Solana config objects |
| `json_parse.odin` | Base64/Base58 parsers, error mapping and response/envelope wrappers |
| `transport.odin` | Transport union re-exports and `transport_send` |
| `ws_transport.odin` | WebSocket transport wrappers and frame-source adapter |
| `decode.odin` | JSON primitives, context/account decoding and simulate value decoding |
| `decode_results.odin` | Public result decoders for balances, blockhash, statuses, slots, fees and simulate |
| `decode_transaction.odin` | getTransaction JSON/base64 decoding, message decoding and prioritization fees |
| `decode_tokens.odin` | JSON-parsed SPL token account and token balance decoding |
| `decode_subscriptions.odin` | Notification update decoders for all four subscription kinds |
| `client.odin` | Client wrapper and typed RPC call wrappers |
| `confirm.odin` | Confirmation polling and send-and-confirm |
| `subscription.odin` | WebSocket subscribe/unsubscribe/next wrappers and notification parsing |
| `live_test.odin` | Optional live test behind `-define:SOLANA_RPC_URL=...` |
| `example/main.odin` | Runnable mock transfer send example (high- and low-level) |
| `*_test.odin` | Offline mock/scripted tests, confirmation polling and subscriptions |

## Tests

```
odin check chain/solana/rpc -collection:onaz=. -no-entry-point -vet ...
odin test chain/solana/rpc -collection:onaz=. -vet ... -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin check chain/solana/rpc/example -collection:onaz=. -vet ...
odin run chain/solana/rpc/example -collection:onaz=.
```

The 17 offline tests (18 total with the skipped-by-default live test) use
`Mock_Transport` with trimmed recorded-style Solana RPC JSON for every typed
call, plus scripted frame sources and custom transports (no real sockets).
They cover `context.slot` wrapping, base64
account data decoding, null account and null transaction values, an RPC error
object with `message`/`data`, a simulate error with logs, the exact base64 of
a `chain/solana/core` transfer transaction in `sendTransaction` params,
confirmation polling success/timeout/failed status, and one notification of
each subscription kind (account, signature, logs, slot). The live test runs
only with `-define:SOLANA_RPC_URL=https://...` and is skipped when empty.

## Credits

Method shapes and JSON response layouts follow the Solana JSON-RPC docs and
Agave's `solana-client` / `solana-rpc` crates (Apache-2.0), with
`@solana/kit` (MIT) consulted for client encoding conventions. Transports,
envelopes and subscription queues come from this repository's
`onaz:net/jsonrpc` package (whose transport design credits alloy-rs,
MIT/Apache-2.0). No upstream source code was copied; this is an original
Odin implementation against the public specifications.
