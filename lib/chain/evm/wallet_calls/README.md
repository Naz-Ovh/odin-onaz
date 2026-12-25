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
- `router_test.odin`, `send_test.odin`, `status_test.odin` - unit tests,
  including malformed params, origin/account mismatches, re-entrant approve
  changes, all submit results, forwarding and allocation-failure sweeps.
