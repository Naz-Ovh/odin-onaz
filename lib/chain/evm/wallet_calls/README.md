# onaz:chain/evm/wallet_calls

Origin-bound EIP-5792 request router joining `onaz:chain/evm/client` with
`onaz:chain/evm/eip5792`. The package owns no sockets, files, clocks or OS
APIs.

## Router

`Router` borrows a `^client.Client` and a `^eip5792.Wallet_Calls_Handler`
(create with `router_init`). Optional hooks carry user pointers:

- `approve(user, Batch_View) -> bool` decides the exact origin, resolved
  account, chain, atomic requirement, calls, values and capabilities.
  A nil hook rejects with 4001.
- `submit(user, Batch_View, id) -> Submit_Result` submits the approved batch
  exactly once. `Submitted` and `Unknown` leave the batch Pending and return
  its id; `Unknown` is never resubmitted. `Not_Sent` marks the batch Failed
  and returns an error. A nil hook refuses `wallet_sendCalls` with 4200
  before approval is requested.
- `show_status(user, origin, id)` presents a known batch in the host UI.
  A nil hook refuses `wallet_showCallsStatus` with 4200.

`handle_request_from(router, caller, method, params_json, allocator)` handles
`wallet_getCapabilities`, `wallet_sendCalls`, `wallet_getCallsStatus` and
`wallet_showCallsStatus`; every other method is forwarded unchanged to
`client.wallet_handle_request_from`. Result ownership and errors match that
client entry point.

## Asynchronous router

`Async_Router_State` and `async_router_*` expose the same four methods plus
forwarded EIP-1193 client methods as sans-I/O steps. `async_router_start`
returns the first action; `async_router_begin`/`async_router_begin_host`,
`async_router_on_sent`, `async_router_on_reply`, `async_router_approve` and
`async_router_on_submit` advance it. `Async_Router_Request_Table` stores
many pending requests in one bounded allocation; `async_router_table_fail_origin`
and `async_router_table_fail_all` fail matching/all slots in one call, and ids
carry a slot generation so stale ids never reach a new request.

| Action | Host does |
| --- | --- |
| `Send` | Begin the forwarded RPC step, send it, call `async_router_on_sent`, then `async_router_on_reply` when the adapter event arrives. |
| `Approve` | Show `async_router_approval_view(token)` (client request or exact `Batch_View`), then call `async_router_approve(token, approved)`. |
| `Submit` | Submit the approved batch once under `batch_id`, then call `async_router_on_submit(action, Submitted/Unknown/Not_Sent)`. Cancel/fail/destroy during Submit returns `Unknown` with an owned `batch_id` so the app can resolve it later. |
| `Prepare` | Recovery only: save, register and arm through `async_router_recovery_*`; send the returned raw Send once. |
| `Done` / `Cancelled` / `Unknown` | Reply to the dapp; `Unknown` carries `tx_hash` (raw send) or owned `batch_id` (registered submit) and is never sent again. `async_router_table_fail_origin`/`fail_all`/`destroy` take `[]Async_Router_Outcome` (id, outcome, tx_hash, owned batch_id, host request_id); extra active requests stay active for the next call. |

```odin
st: wallet_calls.Async_Router_State
defer wallet_calls.async_router_destroy(&st)
act, err := wallet_calls.async_router_start(&router, &st, caller,
	eip5792.WALLET_SEND_CALLS_METHOD, params)
// Approve: show exact batch, then approve(true) -> Submit action.
// Submit: send exactly once, then on_submit(act, .Submitted) -> Done result.
```
## Policy and authority

The caller's permission store and the handler's own authorizations must both
authorize the same origin and account; neither widens the other, and origin
always comes from `Wallet_Caller`. `wallet_getCapabilities` omits unconfigured
requested chains without error and reports the handler's real `atomic` status.
`wallet_sendCalls` order is authorize, validate, chain/capability/atomic
policy, duplicate id and capacity, approve, register Pending, submit once.
Rejection leaves no registered trace. After `approve` returns, the router
re-checks caller permission, resolved account, chain policy, capacity and
duplicate id before registration. Batch ids are unique per origin.

## Files

- `router.odin` - `Router`, hook types and the four method handlers.
- `encode.odin` - bounded two-pass JSON encoders for sendCalls ids and
  getCallsStatus results.
- `async_router.odin`, `async_router_client.odin`, `async_router_table.odin` -
  asynchronous state machine, forwarded client steps and bounded multi-origin
  request table.
- `router_test.odin`, `send_test.odin`, `status_test.odin` - unit tests,
  including malformed params, origin/account mismatches, re-entrant approve
  changes, all submit results, forwarding and allocation-failure sweeps.
