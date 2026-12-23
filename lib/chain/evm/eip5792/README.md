# onaz:chain/evm/eip5792

Sans-I/O EIP-5792 v2.0.0 codecs, atomicity policy checks, bounded
origin-scoped batch registry, and a caller-driven wallet-side handler.
The package owns no sockets, clients, clocks, files or OS APIs.

## Files

- calls.odin - `wallet_send_calls_params_json`, `validate_send_calls_policy`,
  `wallet_send_calls_result`, `send_calls_result_destroy`, and
  `Batch_Registry` (`batch_registry_init`, `batch_registry_register`,
  `batch_registry_lookup`, `batch_registry_destroy`).
- status.odin - `wallet_get_calls_status_params_json`,
  `wallet_show_calls_status_params_json`, `wallet_get_calls_status_result`,
  `wallet_get_calls_status_verify`, `calls_status_result_destroy`.
- wallet_handler.odin - `Wallet_Calls_Handler`, `wallet_handler_init`,
  `wallet_handler_destroy`, `handle_get_capabilities`, `handle_send_calls`,
  `handle_get_calls_status`, `handle_show_calls_status`, lifecycle
  transitions `mark_confirmed`/`mark_failed`/`mark_reverted`/
  `mark_partial_revert`, and explicit `Batch_Approval` helpers.
- wallet_handler_recovery.odin - deterministic `export_recovery` and
  atomic `import_recovery` snapshot helpers.
- calls_test.odin, status_test.odin, wallet_handler_test.odin - unit tests.

## Requests and results

`wallet_send_calls_params_json(params, allocator)` validates and encodes
`[{...}]` version `"2.0.0"`. `from` is optional (`Maybe(types.Address)`):
omitted when nil, explicit zero rejected. Capabilities are
`Capability`/`Capability_Request` with optional bounded `payload_json`
object metadata (strict JSON, no reserved `optional` key) merged cleanly
with `"optional": true`. Returned strings are caller-owned.

`wallet_send_calls_result` strictly decodes bounded `id` and optional
`capabilities`. `wallet_get_calls_status_params_json` and
`wallet_show_calls_status_params_json` encode `["<escaped id>"]`.
`wallet_get_calls_status_result` strictly decodes required `version`,
`id`, `chainId`, `status`, `atomic`, optional `receipts`/`capabilities`;
terminal on-chain statuses (200, 500, 600) require non-empty `receipts`.
`wallet_get_calls_status_verify(result, expected_id, expected_chain_id,
expected_atomic_required)` rejects id/chain mismatches, atomic downgrades
and invariant violations. Release results with their destroy procs.

## Policy, errors and registry

`validate_send_calls_policy` keeps `atomic_required` strict: chain false
-> 5710; `atomicRequired=true` with `.Supported` passes, `.Ready` needs
`atomic_upgrade_approved` else 5750, `.Unsupported`/`.Absent` -> 5760;
`atomicRequired=false` rejects `.Absent` -> 5760. Non-optional
capabilities must be configured supported else 5700. `rpc_error_code`
maps `.Unauthorized` -> 4100, `.User_Rejected` -> 4001, standard
5700/5710/5720/5730/5740/5750/5760, `.Alloc_Failed` -> -32603, and
validation errors -> -32602.

`batch_registry_register` keys duplicates by `(origin, from, id)` (5720),
enforces fixed capacity (5740), and `batch_registry_lookup` requires
exact origin/from/chain/id binding (5730 on mismatch).

## Wallet handler

`Wallet_Calls_Handler` holds explicitly configured chains/capabilities
and authorized `(origin, account)` pairs. Unauthorized origin/account
returns `.Unauthorized` (4100) before capability disclosure or batch
acceptance. `handle_get_capabilities` advertises only configured chains
and supported capabilities filtered by optional known chain list.
`handle_send_calls` enforces authorization, chain/capability/atomicity
policy, exact `Batch_Approval` binding, duplicate ids and bounded storage,
then registers one Pending batch (preserving bounded id or generating a
unique bounded id). `handle_get_calls_status`/`handle_show_calls_status`
enforce exact origin/id binding (5730 otherwise) and return owned
status results with real `atomic` and receipts. No OS/file I/O exists
inside the package; hosts persist `export_recovery` bytes crash-safely
and validate them with `import_recovery` (corrupt input leaves state
unchanged).

## Limits

Calls 256, capabilities 64, capability payload 64 KiB, id 4096 bytes,
request 1 MiB, result 64 KiB, JSON depth 32; status results 256 KiB,
256 receipts, 2048 logs, 256 topics/log. Wallet handler supports up to
64 chains, 1024 authorizations, batch capacity 1..4096, snapshots up to
64 MiB. No JSON-RPC transport, signing, bundler submission or authority
is provided.
