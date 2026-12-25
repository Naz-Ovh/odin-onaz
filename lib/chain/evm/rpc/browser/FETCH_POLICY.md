# Optional Fetch_Policy wrapper

`fetch_policy.odin` / `fetch_policy_internal.odin` add an opt-in, caller-driven
reliability wrapper that drives `rpc.Async_Policy` over caller-owned
`Fetch_Adapter` endpoints. Existing `fetch.odin`, `adapter.odin`, `bridge.odin`,
`host.js`, default adapter behavior and the JS bridge ABI are unchanged. The
wrapper adds no imports, exports, globals, clocks, timers, polling, queues or
heap storage; unused code is dead-stripped from default WASM modules.

## API

```odin
Fetch_Policy_Clock_Proc :: proc(user: rawptr) -> u64
Fetch_Policy_Deadline_Proc :: proc(user: rawptr, deadline: u64, has_deadline: bool)
Fetch_Policy_Event_Proc :: proc(user: rawptr, event: Fetch_Policy_Event)

Fetch_Policy_Event :: struct {
	logical_id, group_id, attempt: u64,
	retry_index: u32,
	endpoint_index: int,
	transport_id: u64,
	reason: rpc.Async_Policy_Reason,
	result: string,
	err: rpc.Error,
}
Fetch_Policy_Request :: struct {
	method, params_json_raw: string,
	group_id: u64,
	attempt_timeout, operation_timeout: u64,
	max_retries: u32,
}
Fetch_Policy_Endpoint :: struct {
	adapter: ^Fetch_Adapter,
	policy: ^Fetch_Policy, index: int,
	attached_state: ^Fetch_State,
	saved_user: rawptr, saved_on_event: Adapter_Event_Proc,
	attached: bool,
}
Fetch_Policy_Binding :: struct {
	logical_id, attempt: u64,
	endpoint_index: int,
	transport_id: u64,
	method, params_json_raw: string,
}
Fetch_Policy_Options :: struct {
	policy: rpc.Async_Policy_Options,
	slots: []rpc.Async_Policy_Slot,
	bindings: []Fetch_Policy_Binding,
	endpoints: []Fetch_Policy_Endpoint,
	clock: Fetch_Policy_Clock_Proc, clock_user: rawptr,
	user: rawptr, on_event: Fetch_Policy_Event_Proc,
	on_deadline: Fetch_Policy_Deadline_Proc, deadline_user: rawptr,
}
Fetch_Policy :: struct { /* stable, move-free caller storage */ }

fetch_policy_init(policy: ^Fetch_Policy, options: Fetch_Policy_Options) -> rpc.Async_Policy_Status
fetch_policy_destroy(policy: ^Fetch_Policy)
fetch_policy_submit(policy: ^Fetch_Policy, request: Fetch_Policy_Request, now: u64) -> (u64, rpc.Error)
fetch_policy_advance(policy: ^Fetch_Policy, now: u64) -> (rpc.Async_Policy_Action, rpc.Async_Policy_Status)
fetch_policy_cancel(policy: ^Fetch_Policy, logical_id: u64) -> (rpc.Async_Policy_Action, rpc.Async_Policy_Status)
fetch_policy_cancel_group(policy: ^Fetch_Policy, group_id: u64) -> (rpc.Async_Policy_Action, rpc.Async_Policy_Status)
fetch_policy_next_deadline(policy: ^Fetch_Policy) -> (u64, bool)
```

`slot`/`binding`/`endpoint`/`policy` storage is caller-owned and fixed. Zero
`slots`, `bindings` and `Fetch_Policy_Endpoint` runtime fields before init;
`len(bindings) >= len(slots)` and `len(endpoints) == len(options.policy.endpoints)`
are required. Each endpoint adapter must be a live, distinct `Fetch_Adapter`.
`Fetch_Policy` must stay at a stable address while active because endpoints
reference it and adapters hold a trampoline pointer. Init rejects an adapter
with any live session request, an adapter whose callback is already the policy
trampoline (second policy attach), duplicate adapter pointers, or copied
`Fetch_Adapter` values sharing one `Fetch_State`. Once attached, adapters are
exclusively owned by the policy and must not be used through direct adapter
APIs. Init attaches a callback trampoline to each adapter, preserving its prior
`user`/`on_event`; the endpoint records are restored on destroy only when the
adapter still points at the same attached `Fetch_State`.

`clock` and `on_event` are required; `on_deadline` is optional. Init performs no
allocation, dispatch or clock read. A zero `Fetch_Policy` is inert and safe to
destroy.

## Dispatch and deadline contract

`fetch_policy_submit` reserves policy/binding storage, creates request bytes
with `rpc.async_begin` on the selected adapter session **without dispatching**,
reads the injected monotonic clock immediately before
`rpc.async_policy_mark_started`, and only then calls `bridge_fetch_start`. The
same fresh handoff clock is used for retries in `fetch_policy_advance`, so the
attempt timeout starts at the real handoff tick rather than the stale submit or
advance tick. After that injectable clock returns, the wrapper revalidates
`ep.adapter.state == state` before touching the captured session/allocator; if
a clock callback destroyed only the adapter, request bytes are released and the
operation fails via `Not_Configured` without dereferencing freed state. An
expired handoff (`mark_started` returns Terminal `Operation_Timeout`) cancels
the session id, deletes request bytes, frees the binding and delivers one
Terminal timeout without any JS call. A synchronous dispatch failure cancels
the unused id and reads the injected clock fresh again before
`rpc.async_policy_on_event`; a clock tick advanced during dispatch can
therefore expire the operation instead of scheduling a retry, and writes still
reach Terminal without retry. Params are validated by `rpc.async_begin` per
attempt; the wrapper adds no duplicate JSON validation pass. A local build
failure on the first attempt returns `(0, err)` with no callback/leaked slot.

`method` and `params_json_raw` are borrowed and must remain immutable until the
logical operation's Terminal callback returns. The wrapper has no builder entry
point and never replays caller code; each retry builds a fresh request from the
same borrowed strings on the policy-selected endpoint. On a retry, a local
`async_begin` failure becomes one Terminal `Failed` event.

`fetch_policy_advance` is called by the caller at `now`; it applies one due
policy action per call: Start_Attempt dispatches with mark-before-dispatch,
Retry_Scheduled aborts the old pending fetch/clears the binding transport,
Terminal cancels any pending fetch and delivers one terminal timeout event.
Call it repeatedly at the same tick until status `None`. Events arriving from
adapters use the injected `clock(clock_user)` tick; deadlines are enforced by
`rpc.async_policy_on_event` (operation deadline before attempt deadline before
event result). A late timer after an event, or a late response after a timer,
never duplicates a Terminal callback.

The host owns the single timer. `fetch_policy_next_deadline` reports the
earliest finite tick or `(0, false)` when idle and still scans on demand; when
no `on_deadline` callback is subscribed the wrapper skips internal deadline
scans entirely. `on_deadline` (optional) is called only when the earliest
deadline changes so the host can arm or clear its timer. The wrapper never wakes or polls by itself. Destroy disarms a previously
notified deadline exactly once by invoking `on_deadline(..., 0, false)` before
returning; it clears the notified flag first so repeated/reentrant destroy does
not clear twice and a normal terminal clear is not duplicated. The host timer
therefore never remains armed after destroy.

Each accepted operation has one terminal event unless the host destroys the
policy first. Destruction suppresses outstanding callbacks. `Completed`
carries the borrowed raw JSON `result` with nil `err`; `Failed`,
`Retries_Exhausted` and `Endpoint_Unavailable` derived from failures may carry
the borrowed adapter or dispatch `err`; timeout and cancellation carry empty
result and nil `err`. `result`/`err` are borrowed for the callback only: never
store them or call `error_destroy` on a shallow `rpc.Error` copy (that would
double-free the original owner's Rpc_Error data). Deep-copy the message/data
into caller-owned memory before the callback returns if retention is needed.
Cancellation and timeouts abort the fetch but never assert that a request or
broadcast was not transmitted. `rpc.async_policy_method_retryable` remains the
strict read allowlist: writes, subscriptions, interactive and unknown methods
are single-attempt and never fail over.

## Endpoint + transport trampoline proof

`Fetch_Adapter` consumes the pending `Async_Session` id in
`async_complete`/`async_fail` before `adapter_emit` invokes the trampoline. The
trampoline therefore cannot consult the session to validate an event. Bindings
are keyed by **endpoint index and transport id** (`Fetch_Policy_Binding`), and
lookup rejects any pair that is not the binding's current active attempt.

Safety proof:

1. Within one `Fetch_State` lifetime, `Async_Session.next_id` is monotonic from
   1 to `ASYNC_SESSION_MAX_ID` and ids are never recycled. After a binding
   releases an old id, a new attempt on the same endpoint gets a strictly
   higher id; a duplicate callback for the old id cannot match the new attempt.
   The trampoline performs one transport lookup, captures the binding tuple
   (`logical_id`, `attempt`, `endpoint_index`, `transport_id`), and rechecks
   that captured tuple after the injectable clock read instead of scanning the
   binding table a second time.
2. Different adapters own separate sessions, so two first endpoints can both
   emit transport id 1. The endpoint index in the lookup key keeps them
   distinct; a stale equal-id event on the old endpoint cannot match the new
   endpoint's binding. `fetch_policy_test` injects exactly that stale event.
3. Destroy cancels active session ids and bridge fetches, restores prior
   adapter callbacks, clears bindings, disarms the notified deadline once and
   marks the wrapper inactive. Trampoline entry checks `policy.active`,
   `ep.attached`, binding identity and `ep.policy != nil`. Late JS promises and
   removed routes are dropped; no policy callback runs after destroy.
4. Reinitialization is rejected while any wrapper callback/dispatch frame is
   unwinding (`depth > 0` or `destroying`). Once unwound, reinit clears storage
   and logical ids restart at 1; an old adapter transport callback cannot match
   a new lifetime because the old session id was cancelled/consumed, new
   transport ids are monotonic on the same adapter, routes are restored before
   detach, and the binding key includes endpoint plus transport id.
5. Destroying/reinitializing an adapter while the policy is active is outside
   the contract; callers destroy the policy first. `attached_state` prevents
   destroy from restoring callbacks into a different adapter instance.
6. Adapter liveness checks compare both the captured `Fetch_State` address and
   its per-open JS channel handle. Destroying and reinitializing an adapter at
   the same heap address yields a new handle, so the old handoff attempt fails
   via `Not_Configured` without dispatching or cancelling the new adapter.

Synchronous failure handling is guarded by the full binding tuple
(`logical_id`, `attempt`, `endpoint_index`, `transport_id`) before and after
fresh clock reads. If a fetch dispatch hook or clock callback reentrantly
cancels or destroys the operation and reuses the binding storage, the stale
failure is ignored: it cannot clear the newer binding, cancel the newer
transport or emit a duplicate Terminal event. `fetch_policy_destroy` is
idempotent and safe reentrantly from a terminal callback, a deadline callback,
a clock callback or a synchronous fetch dispatch hook. The wrapper never
mutates or destroys `Adapter_Event.err`; `Async_Policy_Event.err` stays
borrowed.

## Memory, allocation and artifact measurements

Measured on `js_wasm32` by `examples/evm_browser/fetch_policy_test` (strict
release `-o:speed` build, test-file overlay): `Fetch_Policy=128 B`,
`Fetch_Policy_Endpoint=28 B`, `Fetch_Policy_Binding=48 B`,
`Fetch_Policy_Options=96 B`, `Fetch_Policy_Event=88 B`,
`Fetch_Policy_Request=48 B`. Budget one binding and one `Async_Policy_Slot`
per concurrent operation. A scenario including adapter
init/request/response/destroy measured exactly identical allocations, bytes and
peak against direct `Fetch_Adapter` use (success: 5 allocs / 213 B /
peak 208 B; terminal failure: 4 allocs / 231 B / peak 231 B). Each dispatched
attempt still uses the existing `rpc.async_begin` request-buffer
allocation/release and successful responses still use the existing
`async_complete` result allocation; those are adapter costs, not policy event
overhead. Host JS transfer allocations are unchanged.

The latency benchmark runs the test module built with `-o:speed`, 64 warmup ops
per timed run, 1024 measured ops per run, and 5 interleaved ABBA blocks
(`direct, policy, policy, direct`), with matched minimal callback sinks
(`report_sink`) for both paths. That is 10240 measured ops per arm (20480
paired) with sizes reported above. One final run measured direct ~12.4 us/op,
policy ~13.6 us/op, and paired overhead median ~1.6 us/op (paired block samples
0.4-7.2 us/op); repeated runs stay near the Node host/microtask noise floor.
Treat the paired samples as a regression signal rather than a browser latency
claim. The functional suite remains deterministic (fake clock, fake fetch,
fixed inputs); only the printed latency samples vary with host scheduling.

The strict `js_wasm32` default `examples/evm_browser` artifact remains the same
imports/exports and code/name section size; the only byte difference when
compared to a pre-change build is the embedded output filename in the WASM name
section (same filename builds are byte-identical). No `host.js` or bridge ABI
change is needed.

Adoption tradeoffs: one extra `on_deadline` callback and caller wiring for the
single timer; per-active-operation fixed binding storage plus endpoint runtime
fields; borrowed method/params lifetime obligation; and a documented destroy
order relative to adapters.

## Tests

Run the dedicated opt-in suite:

```sh
node examples/evm_browser/fetch_policy_test/run_node.cjs
```

It builds its own `js_wasm32` module with `-o:speed`, strict flags and the
test-file overlay, then drives it through `host.js` with a deterministic fake
clock and fake fetch promises. The runner is split across `support.cjs`,
`context.cjs`, `tests_basic.cjs`, `tests_lifecycle.cjs`, `tests_measure.cjs`
and `run_node.cjs`. It covers
mark-before-dispatch probing, handoff-clock and fresh dispatch-failure clock
reads (including no dispatch on expired handoff for first/retry attempts),
exact/expired deadline boundaries, operation over attempt precedence, delayed
timer races, retry/failover with equal transport ids on two endpoints and stale
old-endpoint injection, mutation single-attempt behavior, cancel/cancel_group
exact-once delivery, adapter exclusivity (live session, second policy, copied
state), reentrant cancel/binding-reuse stale failures, reentrant destroy from
callbacks/clock/fetch dispatch, destroy reinit blocking until unwind, stale
lifetime callback isolation, destroy-only adapter during handoff,
same-address adapter destroy/re-init during handoff, clock-adapter-state
revalidation, one-timer deadline disarming, no-callback
deadline getter, adapter callback restoration, validation/capacity, sizes,
allocation parity and the release ABBA latency benchmark with matched sinks.
