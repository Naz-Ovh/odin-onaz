# onaz:chain/hedera/mirror

Read-only client for the Hedera Mirror Node REST API (`/api/v1/...`)
over `onaz:net/http`, using the types from `onaz:chain/hedera/core`
(`Account_Id`, `Transaction_Id`, `Timestamp`, public keys). Field
names follow the hiero-mirror-node OpenAPI spec
(`rest/api/v1/openapi.yml`, Apache-2.0). The transport split mirrors
`chain/evm/rpc`: a tagged `Transport` union with no vtables and no
global state — an HTTP transport over a keep-alive pool, an offline
mock table, or a custom callback — so the same client runs live or
in tests with no network.

Import it as `import mirror "onaz:chain/hedera/mirror"` with
`-collection:onaz=.` from `packages/onaz`. Dependencies:
`onaz:chain/hedera/core`, `onaz:net/http`, `onaz:encoding/njson`.

## Example

```odin
import mirror "onaz:chain/hedera/mirror"

c := mirror.http_client_init(mirror.TESTNET_BASE_URL)
defer mirror.client_destroy(&c)

info, err := mirror.account_info(&c, "0.0.2")
if err != nil {
	return
}
defer mirror.account_info_destroy(&info)
// info.balance (tinybars), info.key, info.memo,
// info.evm_address, info.auto_renew_period

rates, _ := mirror.exchange_rate(&c)
txs, _ := mirror.transactions_all(&c, mirror.Transaction_Filter{limit = 25}, 4)
defer mirror.transactions_destroy(&txs)
```

Run `odin run chain/hedera/mirror/example -collection:onaz=.` for
the same flow over the mock transport, plus the low-level
path → transport → decode path producing the same result.

## API

### [high] Whole-endpoint calls (`client.odin`)

- `http_client_init(base_url, allocator) -> Client` — a live client
  for `MAINNET_BASE_URL` / `TESTNET_BASE_URL` /
  `PREVIEWNET_BASE_URL` or any custom mirror base.
- `account_info(c, id_or_alias_or_evm, allocator) -> Account_Info` —
  balance (tinybars) and tokens, key, memo, evm_address,
  auto-renew period, timestamps, ethereum nonce.
- `account_balance(c, ref, allocator) -> Balance` — one entry of
  `GET /balances?account.id=...`.
- `token_balances(c, ref, allocator)` (first page) and
  `token_balances_all(c, ref, max_pages, allocator)` — paged
  `accounts/{ref}/tokens`.
- `transactions(c, filter, allocator)` (first page) and
  `transactions_all(c, filter, max_pages, allocator)` — filter by
  account, transaction type, result, balance type, timestamp
  gte/lte range, limit (1..100) and order.
- `transaction_by_id(c, tid, allocator) -> Transaction` for a
  `core.Transaction_Id`.
- `exchange_rate(c)`, `network_fees(c)`,
  `network_nodes(c)` / `network_nodes_all(c, max_pages)` (node
  account ids and service endpoints).
- `contract_call(c, to, data, from?, estimate=false, allocator) ->
  []u8` — EVM call simulation via `POST /contracts/call`; returns
  the decoded result bytes.

Paging follows `links.next` through `Paginator`
(`paginator_init`/`paginator_path`/`paginator_advance`/
`paginator_destroy`); every `*_all` call takes an explicit
`max_pages` bound (0 = `DEFAULT_MAX_PAGES`) and fails with
`Decode_Error.Too_Many_Pages` past it. Single-page forms are
`token_balances_page`, `transactions_page`, `network_nodes_page`.

### [low] Building blocks

- `Transport`: `Http_Transport` (`http_transport_init(url)` +
  `http_transport_destroy`), `Mock_Transport{entries =
  []Mock_Entry{method, path, request_body, response, status}}`
  (empty method/path/body fields are wildcards; status 0 means
  200), `Custom_Transport{send(user, method, path, body,
  allocator)}`. `transport_send(t, method, path, body, allocator)
  -> (Transport_Response{status, body}, Error)` and
  `transport_destroy`. Requests are `(method, path, body)` triples;
  non-2xx statuses come back for the client layer to turn into a
  `Mirror_Error`. The HTTP transport retries an idempotent GET once
  on a fresh connection when a pooled keep-alive connection fails
  (the public mirror front-end drops idle connections silently);
  POSTs are never retried.
- URL/query builder: `build_url_path(path, []Query_Param)`,
  `account_info_path`, `balances_path`, `token_balances_path`,
  `transactions_path(filter)`, `transaction_by_id_path(tid)`,
  `account_ref_validate`, `account_ref_from_id(id)`.
- Strict parsers/formatters: `timestamp_parse` / `timestamp_format`
  ("1234567890.123456789" → seconds + nanos, fraction right-padded
  to 9 digits), `transaction_id_parse` / `transaction_id_format`
  ("0.0.123-1234567890-000000001", optional HIP-15 checksum segment
  shape-checked), `parse_entity_id`, `parse_evm_address` /
  `evm_address_format`, `decode_hex_bytes`.
- Response decoders (`onaz:encoding/njson`, strict RFC 8259):
  `decode_account_info`, `decode_account_balance`,
  `decode_token_balances_page`, `decode_transactions_page`,
  `decode_transaction_value`, `decode_exchange_rate_set`,
  `decode_network_fees`, `decode_network_nodes_page`,
  `decode_contract_call_result`, `decode_mirror_error`. Tinybar
  amounts are strict i64 (JSON integer or decimal string; floats and
  integers above i64 are rejected). `decode_transaction_value` keeps
  its core `json.Value` parameter for compatibility.
- `contract_call_body(to, data, from, estimate, allocator) -> []u8`
  builds the exact POST JSON.
- `Client.max_response_bytes` caps every response body (default
  `DEFAULT_MAX_RESPONSE_BYTES`, 4 MiB).
- One `*_destroy` per owning type, plus `error_destroy` for
  `Mirror_Error` messages.

### Errors and ownership

`Error :: union {Transport_Error, Mirror_Error, Decode_Error}`. A
`Mirror_Error` carries the HTTP status and the owned
`_status.messages` entries (message/detail/data); release with
`error_destroy` (safe on every error value). Returned structs own
their strings and slices (release with the matching destroy proc
and the same allocator); filters, paths' refs, mock entries and
custom-transport callbacks borrow caller memory. No secrets are
handled: this is a read-only client and keys appear only as public
keys decoded from responses.

## Files

| File | Contents |
|---|---|
| `mirror.odin` | Base URLs, caps, `Error` union, `Mirror_Error`, order/result filter enums |
| `types.odin` | Result structs (`Account_Info`, `Balance`, `Transaction`, nodes, fees, pages), destroys, `Transaction_Filter` |
| `parse.odin` | Timestamp / transaction-id / entity-id / EVM-address / hex parse + format, i64-strict helpers |
| `url.odin` | Query builder and the five endpoint path builders |
| `transport.odin` | `Transport` union, HTTP pool transport, mock table, custom callback |
| `json_parse.odin` | njson document wrapper, duplicate-key check, scalar/field/links helpers |
| `json_decode.odin` | Account/balance/token/key decoders |
| `json_value.odin` | `decode_transaction_value` core json.Value bridge |
| `decode_tx.odin` | `_status` error decoder, transaction decoders and page |
| `decode_net.odin` | Exchange rate, network fees, network nodes, contract-call result decoders |
| `client.odin` | `Client`, `Paginator`, `[high]` endpoint calls, `contract_call_body` |
| `client_test.odin` | Offline endpoint tests over recorded-style JSON |
| `parse_test.odin` | Timestamp / tx-id / entity parsing edge cases |
| `decode_test.odin` | Allocation-failure, missing/null field and strict JSON tests |
| `live_test.odin` | Optional live test behind `#config(HEDERA_MIRROR_URL, "")` |
| `example/main.odin` | Runnable mock-transport demo, high-then-low |

## Tests

```
odin check chain/hedera/mirror -collection:onaz=. -no-entry-point -vet ...
odin test chain/hedera/mirror -collection:onaz=. -vet ... -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run chain/hedera/mirror/example -collection:onaz=.
```

All default tests are offline (21 tests, 0 leaks): recorded-style
testnet JSON (real response shapes, long arrays trimmed) for every
endpoint — account info with key/balance/evm/auto-renew, balances,
token balances, transactions by filter and by id, exchange rate,
network fees and nodes — plus paging across two pages for tokens,
transactions and nodes, the `max_pages` bound, a 404
`_status.messages` error, response-cap and mock-miss transport
errors, strict float-balance and malformed-timestamp JSON
rejections, and the timestamp/transaction-id parser edge cases
(fraction scaling, >9 digits, overflow, leading zeros, checksum
forms, round-trips). A live check runs only with
`-define:HEDERA_MIRROR_URL=<base>` and is skipped when empty.

## Credits

Endpoint paths, query parameters and JSON field names: the
hiero-mirror-node OpenAPI spec (`rest/api/v1/openapi.yml`,
Apache-2.0) and recorded testnet mirror responses. The transport
split follows this repository's `chain/evm/rpc` (itself modelled on
alloy-rs, MIT/Apache-2.0). Original Odin implementation; no
upstream code is copied.
