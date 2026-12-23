# onaz:chain/evm/rpc/browser

Browser host adapters for the sans-I/O async RPC session in
`onaz:chain/evm/rpc` (`async.odin`). They support native `fetch`, native
`WebSocket`, and an optional injected EIP-1193 provider on `js_wasm32`.

The Odin package is `evm_rpc_browser`; all JS adapter files carry `#+build js`,
while the pure sans-I/O `ws_subscription.odin` helpers also compile on native
targets for offline tests.
`host.js` is the complete default dependency-free JS bridge; opt-in event
builds additionally load the pure `provider_events_codec.js` and
`provider_events_host.js` wrapper. The default bridge uses only `globalThis`,
`fetch`, `WebSocket`, `AbortController`, `TextEncoder` and `TextDecoder`, so it
also works in extension workers without DOM globals.
Neither the adapters nor `host.js` contain secrets. Keep endpoints and
credentials in application configuration, not in checked-in JS.

Import it with `-collection:onaz=lib`:

```odin
import browser "onaz:chain/evm/rpc/browser"
```

## Contract

Each adapter owns an `rpc.Async_Session` and one JS channel handle.

- `*_adapter_begin` / `*_adapter_begin_builder` build owned request bytes with
  `rpc.async_begin` / `async_begin_builder`, register the request id, and hand a
  borrowed view to the JS host. The host copies or consumes the bytes
  synchronously before returning; Odin frees them on every path.
- Requests are event-driven. JS calls exported Odin callbacks; the adapter
  routes responses through `rpc.async_complete`, transport failures through
  `rpc.async_fail`, and cancellation through `rpc.async_cancel`. There is no
  polling or tick procedure.
- `Adapter_Options.capacity` bounds in-flight requests; `max_response_bytes`
  bounds responses twice (JS before copying and `async_complete` after parsing);
  `max_pending_bytes` bounds WebSocket queued/buffered outbound bytes.
- Cancel marks the id stale before telling JS to abort/remove/ignore the host
  request. Ids never recycle, so late replies fail `async_complete`/`async_fail`
  with `Not_Found` and are dropped. JS also checks channel and pending-map
  identity around every promise/event.
- Destroy aborts fetch controllers, removes WebSocket listeners, closes the
  socket, drops pending host maps and unregisters the JS channel. If a fail-all
  fan-out callback destroys the adapter, the wrapper is zeroed at once and the
  heap state is released after the last callback; all old failures are still
  delivered, and reentrant new requests have higher monotonic ids and survive.
  Fan-out is allocation-free.
- Native JS string/stream memory is outside adapter control: browser
  `fetch`, `WebSocket` and EIP-1193 providers allocate response chunks,
  message strings, result objects and `JSON.stringify`/`TextEncoder` copies
  before the host bridge can bound or copy them. The bridge checks the JS
  string `.length` against `max_response_bytes` before UTF-8 encoding and then
  checks encoded bytes, but an in-cap string can still temporarily encode to
  up to roughly 3x its UTF-16 length, and provider serialization is created
  before that check. The adapter bounds its own copies and Odin storage, not
  the browser/Node allocator peak.
- Malformed WebSocket frames (invalid JSON, non-objects, malformed id-less
  objects, non-string notification methods, invalid ids, or responses without
  exactly one result/error) close and unregister the JS channel before failing
  pending requests. Only well-formed id-less notifications with a string
  `method` and no `result`/`error` are ignored.
- `Adapter_Event_Proc` receives `Adapter_Event{id, result, err}`. `result` is
  the raw JSON result on success and `err` is nil. On failure `result` is empty
  and `err` is set. Both are borrowed for the callback only; clone `result` or
  copy/destroy `err` to keep them. Do not destroy an adapter inside its callback.

## API

Common options and callback:

```odin
Adapter_Options :: struct {
	capacity:           int, // <= 0: default Async_Session capacity (16)
	max_response_bytes: u64, // 0: DEFAULT_MAX_RESPONSE_BYTES (4 MiB); <= max(i32)
	max_pending_bytes:  u64, // 0: DEFAULT_BROWSER_PENDING_BYTES (4 MiB, WS); <= max(i32)
	user:               rawptr,
	on_event:           Adapter_Event_Proc,
}
```

Each adapter is a move-only handle whose zero value is inert and safe to
destroy. Init allocates heap state and clones the URL; destroy releases it.
`max_response_bytes` and `max_pending_bytes` above `max(i32)` return
`Decode_Error.Overflow`, so every byte length crossing the JS bridge or Odin
callback fits i32 without truncation. The JS host also clamps its limits and
validates capacities to i32.

- `Fetch_Adapter`:
  `fetch_adapter_init(url, options := {}, allocator := context.allocator) -> (Fetch_Adapter, rpc.Error)`,
  `fetch_adapter_begin(adapter, method, params_json_raw := "") -> (u64, rpc.Error)`,
  `fetch_adapter_begin_builder(adapter, method, user, build) -> (u64, rpc.Error)`,
  `fetch_adapter_cancel(adapter, id) -> bool`,
  `fetch_adapter_pending(adapter) -> int`,
  `fetch_adapter_destroy(adapter)`.
  For deadlines, cancellation groups and retries of allowlisted reads across
  verified same-chain endpoints, see [Fetch policy](FETCH_POLICY.md).
- `Ws_Adapter`: same names with the `ws_adapter_` prefix and
  `ws_adapter_init(url, options, allocator)`. The adapter lazily reopens the
  JS WebSocket channel after a close/error event; in-flight ids fail with
  `Ws_Failed` (or `Response_Too_Large` for an oversized frame).
- `Provider_Adapter`: `provider_adapter_init(options, allocator)` plus
  `provider_adapter_begin`, `provider_adapter_begin_builder`,
  `provider_adapter_cancel`, `provider_adapter_pending`,
  `provider_adapter_destroy`. Init returns `Transport_Error.Not_Configured`
  when no provider is available.
  [EIP-6963 discovery](DISCOVERY.md) lets the user select a provider explicitly.

`begin` returns `(0, err)` and burns no pending slot when the host refuses a
synchronous start (for example `Subscription_Queue_Full` or
`Transport_Error.Not_Configured`). Cancellation is synchronous and returns
false for an unknown id.

### Error mapping

| Host result | Odin error |
| --- | --- |
| Fetch rejection / network / abort | `Transport_Error.Http_Failed` |
| Fetch non-2xx status | `Transport_Error.Http_Status` |
| Response over byte limit | `Transport_Error.Response_Too_Large` |
| WebSocket close/error/oversized frame | `Transport_Error.Ws_Failed` / `Response_Too_Large` |
| Host queue or buffer full | `Transport_Error.Subscription_Queue_Full` |
| Missing fetch/WebSocket/provider | `Transport_Error.Not_Configured` |
| JSON-RPC error object (including provider rejection) | `rpc.Rpc_Error` |
| Malformed JSON / invalid envelope | `Decode_Error` from `async_complete` |

Provider rejections are turned into a synthetic JSON-RPC error response with
the provider's numeric `code`, `message` and serializable `data`, then parsed
normally by `async_complete`.

Structured provider errors live in `onaz:chain/evm/rpc`:

```odin
Provider_Error_Kind :: enum u8 {
	Unknown, User_Rejected, Unauthorized, Unsupported_Method,
	Disconnected, Chain_Disconnected, Unrecognized_Chain, Internal,
}
Provider_Error :: struct {
	kind: Provider_Error_Kind, code: i64, message: string, data: string,
}
provider_error_parse(err: rpc.Error) -> (Provider_Error, bool)
```

`provider_error_parse` allocates nothing and borrows `message`/`data` from the
source `Rpc_Error` while it is alive. It classifies EIP-1193 codes 4001, 4100,
4200, 4900, 4901, 4902 and -32603; any other RPC code is preserved with
`kind == .Unknown`. Nil, transport and decode errors return `false`.

### Provider events (explicit build and host opt-in)

Provider events are compiled only with `-define:EVM_PROVIDER_EVENTS=true`.
Without that define `provider_events.odin` emits no exports, imports, state or
runtime code, and default modules stay byte-for-byte in the original import and
export shape. Provider events are also a separate move-only session, not fields
on `Provider_Adapter` and not active by default. Opening one performs no
provider request, changes no provider or adapter state and never resolves a
global provider itself; it only attaches listeners to the provider already
resolved by an explicitly opened provider channel.

```odin
Provider_Event_Kind :: enum u8 {
	Connect, Disconnect, Accounts_Changed, Chain_Changed, Message,
}
Provider_Event_Mask :: bit_set[Provider_Event_Kind]
Provider_Event_Failure_Kind :: enum u8 {
	Invalid_Event, Event_Too_Large, Reentrant_Dropped, Allocation_Failed,
}
Provider_Event :: struct {
	kind: Provider_Event_Kind, chain_id: Maybe(u64), accounts: []types.Address,
	error_code: i64, message_type: string, message_data: string,
	failure: Maybe(Provider_Event_Failure_Kind),
}
Provider_Event_Proc :: proc(user: rawptr, event: Provider_Event)
Provider_Event_Options :: struct {
	user: rawptr, on_event: Provider_Event_Proc,
	mask: Provider_Event_Mask, max_event_bytes: int,
}
Provider_Event_Session :: struct { /* move-only handle */ }
provider_event_open(a: ^Provider_Adapter, options: Provider_Event_Options, allocator := context.allocator) -> (Provider_Event_Session, rpc.Error)
provider_event_close(e: ^Provider_Event_Session)
```

`Provider_Event` is borrowed for the callback only. Normal events leave
`failure` nil. `chain_id` is set only for `Connect` and `Chain_Changed`;
`accounts` holds validated raw 20-byte addresses for `Accounts_Changed`;
`error_code` is the safe-integer `error.code` for `Disconnect`; `Message`
carries the string `type` and `message_data` as bounded JSON-like text (empty
when `data` is `undefined`). A nil `on_event` fails `Decode_Error.Wrong_Type`.
`mask` selects the subscribed events; an empty mask attaches no listeners.
`max_event_bytes` defaults to `DEFAULT_PROVIDER_EVENT_BYTES` (4 MiB) when zero,
rejects negative values with `Decode_Error.Wrong_Type` and values above
`max(i32)` with `Decode_Error.Overflow`.

Invalid, oversize, dropped reentrant and JS transfer/serializer allocation
failures are reported visibly through the same callback with `failure` set to
the matching `Provider_Event_Failure_Kind`; `kind` identifies the originating
subscription and all payload fields are empty. Failure notifications are queued
in fixed bounded storage and drained iteratively after the current callback
returns, never recursively inside it. A reentrant provider emit while an event
callback or failure report is active is dropped and queued as
`Reentrant_Dropped`. Failure reporting uses a scalar export with no transfer
buffer allocation, so allocation failures remain reportable.

`provider_event_open` returns `Not_Configured` for a nil/destroyed adapter or
missing provider channel, `Unsupported_Transport` when the explicit host wrapper
or `provider.on`/`provider.removeListener` support is absent, `Custom_Failed`
when listener setup fails or an event session is already active on that
provider channel, and `Allocation_Failed` if local state/route storage fails.
Only one active event session is allowed per provider channel; close it before
reopening. `provider_event_close` is idempotent, safe on a zero session,
unregisters routing before calling the host, attempts host listener removal
immediately, and defers freeing state until an in-flight callback returns if
called reentrantly from inside that callback. A throwing `removeListener` is
contained: listeners are marked inactive first, so stale calls are dropped. No
callback is routed after close or after the provider adapter is destroyed. The
JS wrapper intercepts `bridge_channel_close` so destroying the adapter detaches
all event listeners immediately; the caller still owns closing the Odin session
to release its state.

Event delivery is synchronous and bounded. The pure codec validates chain ids
as canonical `0x` quantities up to u64, `accountsChanged` entries as 20-byte
hex addresses and `disconnect.error.code` as a safe integer. Message data is
serialized incrementally with a manual UTF-8/JSON encoder into capped chunks:
it checks byte budget before final payload allocation, rejects oversized
strings/arrays/keys early, enforces a depth bound (64), detects cycles, catches
hostile getters/proxies/serialization errors and never calls unbounded
`JSON.stringify`. Malformed or hostile events never escape into the provider or
WASM call. The host validates the encoded total is `0 < total <= min(max_event_bytes, max(i32))`
before allocation or any Odin pointer conversion, checks the allocated pointer
lies within the WASM memory buffer before creating the view, and calls
`onaz_rpc_browser_free` if bounds validation or the copy fails. Odin verifies
the ABI byte length against the session max before converting the pointer to a
slice and frees the transfer buffer on stale-route, oversize and decode-failure
paths as well as after successful callbacks. Default adapter init and the
default build allocate nothing and add no listeners or exports.

### WebSocket subscription notifications (explicit build opt-in)

Live `eth_subscription` notification callbacks are compiled into JS builds only
with `-define:EVM_WS_SUBSCRIPTIONS=true`. Without that define `ws.odin` keeps
its original state layout and frame path, notifications stay ignored and no
callback code or exports are emitted. The pure parsing/decoding helpers in
`ws_subscription.odin` remain available on native targets for offline tests.

```odin
Ws_Notification :: struct {
	subscription_id: string, // borrowed for the callback
	result:          string, // raw JSON params.result, borrowed
	err:             rpc.Error, // nil on success, parse/size error on failure
}
Ws_Notification_Proc :: proc(user: rawptr, notification: Ws_Notification)
ws_adapter_set_notification_callback(
	a: ^Ws_Adapter,
	user: rawptr,
	on_notification: Ws_Notification_Proc,
	max_notification_bytes: u64 = 0,
) -> rpc.Error
ws_subscription_parse_notification(data: string, max_bytes: u64 = 0, allocator := context.allocator) -> (subscription_id, result_raw: string, err: rpc.Error)
ws_subscription_decode_new_heads(result_raw: string, allocator := context.allocator) -> (rpc.Block_Header, rpc.Error)
ws_subscription_decode_log(result_raw: string, allocator := context.allocator) -> (rpc.Log, rpc.Error)
```

A nil callback clears registration and restores default ignore behavior with
zero allocations. `max_notification_bytes` zero uses the adapter's
`max_response_bytes`; values above `max(i32)` return `Decode_Error.Overflow`.
Frames are size-checked against the limit, scanned to JSON depth 64, and parsed
by the existing `rpc.parse_subscription_notification` envelope decoder into
owned `(subscription_id, raw_result)` strings that are freed immediately after
the callback returns. Malformed `eth_subscription` envelopes (including
top-level `result`/`error`) are reported to the callback with `err` set while
the channel and pending request matching stay intact. Oversized frames still
use the existing host `Response_Too_Large` close path. Callbacks may destroy
the adapter: all state and strings used by the delivery path are captured
before the callback, and cleanup never touches freed adapter state.
`ws_subscription_decode_new_heads` mirrors the native subscription header
fields using the public `rpc` quantity/hash/address parsers;
`ws_subscription_decode_log` reuses the existing `rpc` log decoder and returns
an owned `Log` released with `rpc.log_destroy`.

## JS host integration

Include `host.js` after Odin's `core/sys/wasm/js/odin.js`. `host.js` is a UMD
module exposing `onazRpcHost` (and `module.exports` in Node):

```js
const wmi = new odin.WasmMemoryInterface();
wmi.setIntSize(4);
const imports = {
	...odin.setupDefaultImports(wmi, null, wmi.memory),
	...onazRpcHost.create_imports(wmi, { provider: injectedProvider }),
};
const { instance } = await WebAssembly.instantiate(wasmBytes, imports);
wmi.setExports(instance.exports);
wmi.setMemory(instance.exports.memory);
instance.exports._start();
```

`create_imports(wmi, options)` installs the `onaz_rpc_bridge` import module.
Set `wmi` exports and memory before calling `_start()`. Odin's exported
callbacks take the hidden Odin context argument, which `host.js` supplies via
`default_context_ptr()`. Options: `provider` (EIP-1193 object or getter;
defaults to `globalThis.ethereum`), `fetch` override, and `WebSocket`
constructor override. The bridge owns the `onaz_rpc_browser_alloc`,
`onaz_rpc_browser_free`, `onaz_rpc_browser_deliver`,
`onaz_rpc_browser_ws_frame` and `onaz_rpc_browser_ws_closed` exports; script
runtime must supply the matching JS import module or instantiate fails. The
default `host.js` has no provider-event code, options or overhead.

When using the opt-in event build, load `provider_events_codec.js` and
`provider_events_host.js` (browser globals `onazProviderEventsCodec` and
`onazProviderEventsHost`; Node `require("./provider_events_host.js")` loads the
codec automatically), then use the wrapper's `create_imports` instead of
calling `host.js` directly:

```html
<script src="/odin.js"></script>
<script src="/host.js"></script>
<script src="/provider_events_codec.js"></script>
<script src="/provider_events_host.js"></script>
```

```js
const providerEvents = onazProviderEventsHost.create_imports(wmi, {
	provider: explicitProvider, // explicit object or getter; required
});
const bridge = providerEvents;
```

`provider_events_codec.js` contains only pure validation and bounded manual
UTF-8/JSON encoding. `provider_events_host.js` owns provider resolution,
listener/session lifecycle, failure queueing and the destroy hook; it adds only
the event bridge imports (the opt-in Odin build exports the scalar failure
callback) and wraps `bridge_provider_open`/`bridge_channel_close` so adapter
destroy detaches listeners reliably. Default modules that do not import event
symbols never need or load these files. The opt-in wrapper requires an explicit
`provider` object or getter: when `provider` is omitted, undefined or null it
returns `Not_Configured` from provider adapter init and never reads
`globalThis.ethereum` as an accidental fallback. It resolves the configured
provider once per provider-channel open; only the explicit channel's provider
receives `.on`/`.removeListener` calls when `provider_event_open` runs. Event
symbols and exports are compiled only into a WASM module built with
`-define:EVM_PROVIDER_EVENTS=true`.

### Manifest V3 service workers

Bundle the WASM binary, `odin.js` and `host.js` with the extension. The
tested Odin runtime assigns `window.odin` at load time. In a classic
service worker, set up that name before loading the scripts:

```js
globalThis.window = globalThis;
importScripts("odin.js", "host.js");
```

Use the host integration above inside the worker, with the packaged
WASM bytes. Event builds also bundle and `importScripts` `provider_events_codec.js`
and `provider_events_host.js` in that order. The example page's `loader.js`
requires a DOM. Pass `provider: null` to disable provider lookup, or supply a
trusted provider explicitly; opt-in event wrappers require an explicit provider
and never fall back to a global injected provider. A page's injected provider
is outside the worker.

Allow WASM in the [extension policy](https://developer.chrome.com/docs/extensions/reference/manifest/content-security-policy).
For cross-origin requests without CORS support, grant access only to
the intended endpoint hosts. This manifest fragment covers the local fixture:

```json
{
  "content_security_policy": {
    "extension_pages": "script-src 'self' 'wasm-unsafe-eval'; object-src 'self'"
  },
  "host_permissions": ["http://127.0.0.1/*"]
}
```

Treat a worker restart as a new session. In-memory requests, grants and
subscriptions do not survive termination. Reconcile outstanding transactions
before considering resubmission.

## Limitations

- Only single JSON-RPC requests are adapted, matching `async.odin`; batches
  are not sent. WebSocket responses must be single objects with unsigned
  numeric ids and exactly one of `result` or `error`. Valid id-less
  notifications (string `method`, no `result`/`error`) are ignored; malformed
  frames close the channel and fail all pending WebSocket requests with
  `Ws_Failed`.
- No timeout, retry, reconnect backoff, custom HTTP headers, or subscription
  API in these request adapters. Use application code for those. Browser CORS,
  mixed-content and CSP rules apply to `fetch` and `WebSocket`.
- By default id-less notifications are ignored. With
  `-define:EVM_WS_SUBSCRIPTIONS=true` a registered `Ws_Notification_Proc`
  receives decoded `eth_subscription` `(subscription_id, raw_result)` pairs
  and parse failures; other id-less notifications stay ignored. Native targets
  still type-check only the pure subscription helper file, not the JS adapters.
- EIP-1193 has no request abort, so `provider_adapter_cancel` drops the id and
  ignores the eventual promise result while the wallet request continues.
  WebSocket cancellation removes an unsent queued frame; an already-sent
  request's late reply is ignored.
- A malformed WebSocket frame or oversized WS frame closes the channel and
  fails all pending requests on that adapter. Fetch/provider frames are
  isolated per request.
- Only `js_wasm32` builds include adapter code. Native targets type-check only
  the pure sans-I/O subscription helpers; use `Mock_Transport`/`Custom_Transport`
  in `evm/rpc` there.
- `host.js` reads request bytes from wasm views that fetch/parse/send APIs
  consume synchronously; do not retain those views. Response bytes are copied
  once into Odin-owned transfer storage and freed by the exported callback.
- Provider event delivery is not a queue: callbacks are synchronous and
  provider emits while an event callback or failure report is active are
  dropped and reported as `Reentrant_Dropped` from a fixed 64-entry failure
  queue drained iteratively (up to 256 rounds per listener turn); failures
  beyond those caps are dropped to keep memory and recursion bounded.
  Per-event JS-to-WASM transfer allocation/bounds/copy failures are reported as
  `Allocation_Failed` and free any allocated transfer buffer; open/listener
  support/attach failures are returned visibly by `provider_event_open`.
  Message data serialization is incremental and bounded but still rejects
  non-JSON-like values (`BigInt`, symbols/functions at the root) and does not
  invoke `toJSON`. Untrusted object enumeration and Proxy traps (`for...in`,
  `ownKeys`/`getOwnPropertyDescriptor`, getters, custom serialization hooks) run
  inside the JS engine before the encoder sees their results: the wrapper caps
  output bytes, depth (64), cycles and its own chunk allocations, but cannot cap
  CPU/memory spent inside hostile Proxy traps or provider-owned event objects and
  strings before the event boundary. Discovery (EIP-6963) and client wallet
  routing events are not part of this event API.

## Files

| File | Purpose |
| --- | --- |
| `adapter.odin` | Shared options, callback, bounded session core, stale-safe delivery, fail-all |
| `bridge.odin` | JS ABI declarations, route registry, exported event entry points, transfer alloc/free |
| `fetch.odin` | Fetch adapter |
| `ws.odin` | WebSocket adapter, frame id routing, close/reconnect handling, opt-in notification hook |
| `ws_subscription.odin` | Bounded `eth_subscription` parsing, header/log decode helpers, opt-in callback registration |
| `ws_subscription_test.odin` | Native offline tests for notification parsing, bounds, and header/log decoding |
| `provider.odin` | Optional injected EIP-1193 provider adapter |
| `provider_events.odin` | `EVM_PROVIDER_EVENTS`-gated event sessions, bounded decode/failure reporting, safe close/destroy routing |
| `host.js` | Dependency-free native fetch/WebSocket/provider bridge (no DOM, no secrets, unchanged default) |
| `provider_events_codec.js` | Pure opt-in event validation and bounded manual UTF-8/JSON encoder |
| `provider_events_host.js` | Optional opt-in wrapper: explicit provider resolution, event listeners, failure queue, transfer bounds/free, destroy detach |
| `README.md` | This document |

## Run and test

See [`examples/evm_browser/README.md`](../../../../../examples/evm_browser/README.md)
for a complete `js_wasm32` sample, local Node fixture server and runtime test
commands. The dedicated opt-in event regression suite is in
`examples/evm_browser/provider_events_test/`:

```sh
node examples/evm_browser/provider_events_test/run_node.cjs
```

It builds its own `js_wasm32` module with `-define:EVM_PROVIDER_EVENTS=true`,
a generated test-file overlay and the optional codec/host wrapper modules, then
checks event delivery, failure reporting, bounded serialization, transfer
bounds/free failures, explicit-provider enforcement, reentrant close/reopen,
stale listener containment, adapter destroy detach and measurement output
without touching default modules.
