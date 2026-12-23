# onaz:chain/evm/eip5792

Sans-I/O EIP-5792 v2.0.0 codecs, atomicity policy checks and a bounded
origin-scoped batch registry. The package owns no sockets, clients or clocks.
Callers drive all JSON-RPC transport, signing and persistence.

## Files

- calls.odin - `wallet_send_calls_params_json`, `validate_send_calls_policy`,
  `wallet_send_calls_result`, `send_calls_result_destroy`, and
  `Batch_Registry` (`batch_registry_init`, `batch_registry_register`,
  `batch_registry_lookup`, `batch_registry_destroy`).
- status.odin - `wallet_get_calls_status_params_json`,
  `wallet_show_calls_status_params_json`, `wallet_get_calls_status_result`,
  `calls_status_result_destroy`, and status/receipt types.
- calls_test.odin, status_test.odin - unit tests (no network or clock access).

## Requests and results

`wallet_send_calls_params_json(params, allocator)` validates `Send_Calls_Params`
and returns `[{...}]` with version `"2.0.0"`. Call entries (`Call`) use borrowed
slices; capability entries are `Capability{name, optional}`. The returned string
is caller-owned; release it with `delete(out, allocator)`.

`wallet_send_calls_result(raw, allocator)` strictly decodes a result object with
required bounded `id` and optional raw `capabilities` object. Unknown fields are
skipped. Release the result with `send_calls_result_destroy(&result, allocator)`,
which frees `id` and `capabilities` and zeroes the struct.

`wallet_get_calls_status_params_json` and `wallet_show_calls_status_params_json`
encode `["<escaped id>"]`; the string is caller-owned. Status is defined by
`Calls_Status_Code` (100 Pending, 200 Confirmed, 400 Failed, 500 Reverted,
600 Partial_Revert). `wallet_get_calls_status_result` requires `version`, `id`,
`chainId`, `status` and `atomic`; `receipts` and `capabilities` are optional.
Decoded receipts, logs and strings are allocator-owned; release everything with
`calls_status_result_destroy(&result, allocator)`. All destroy procs are safe on
nil and repeat calls.

## Policy and error codes

`validate_send_calls_policy(params, policy)` checks `Wallet_Policy` without
downgrading `atomic_required`:

- `chain_supported = false` returns `.Unsupported_Chain` (5710).
- With `atomic_required = true`: `.Supported` passes; `.Ready` requires
  `atomic_upgrade_approved` else `.Atomic_Upgrade_Rejected` (5750); `.Unsupported`
  and `.Absent` return `.Atomicity_Unsupported` (5760).
- With `atomic_required = false`: `.Absent` returns `.Atomicity_Unsupported`
  (5760); other states pass. Absent atomicity never implies batching support.
- Non-optional capabilities on the request or any call must appear in
  `supported_capabilities`, else `.Unsupported_Capability` (5700). Optional
  capabilities are not required.

`rpc_error_code(err)` maps package errors: `.Unauthorized` to 4100, standard
errors to 5700/5710/5720/5730/5740/5750/5760, `.Alloc_Failed` to -32603, and
local validation failures to -32602. The registry also returns `.Duplicate_Id`
(5720) for duplicate id within an origin, `.Unknown_Bundle_Id` (5730) on any
origin/from/chain mismatch, and `.Bundle_Too_Large` (5740) at capacity.

## Batch registry

`batch_registry_init(&registry, capacity, allocator)` allocates a fixed entry
slice (default 64, max 4096). `batch_registry_register` clones `origin` and `id`
and binds one `(origin, from, chain_id, id)` entry; `batch_registry_lookup`
requires an exact match. Release all owned storage with
`batch_registry_destroy(&registry, allocator)`.

## Limits and scope

Bounds: `SEND_CALLS_MAX_CALLS` 256, `SEND_CALLS_MAX_CAPABILITIES` 64,
`SEND_CALLS_MAX_ID_BYTES` 4096, request 1 MiB, result 64 KiB, JSON depth 32;
status results 256 KiB, 256 receipts, 2048 logs and 256 topics per log.
`Error` also includes `.Unauthorized` for caller-side mapping.

This package does not implement JSON-RPC transport, wallet behavior, bundler
submission, signing, capability-specific payloads or storage. It is not a
complete wallet/bundler and grants no authority.
