# onaz:chain/evm/rpc/browser

Browser host adapters for the sans-I/O async RPC session in
`onaz:chain/evm/rpc` (`async.odin`). They support native `fetch`, native
`WebSocket`, and an optional injected EIP-1193 provider on `js_wasm32`.

The Odin package is `evm_rpc_browser`; all Odin files carry `#+build js`.
`host.js` is the complete dependency-free JS bridge. It uses only
`globalThis`, `fetch`, `WebSocket`, `AbortController`, `TextEncoder` and
`TextDecoder`, so it also works in extension workers without DOM globals.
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
- `Ws_Adapter`: same names with the `ws_adapter_` prefix and
  `ws_adapter_init(url, options, allocator)`. The adapter lazily reopens the
  JS WebSocket channel after a close/error event; in-flight ids fail with
  `Ws_Failed` (or `Response_Too_Large` for an oversized frame).
- `Provider_Adapter`: `provider_adapter_init(options, allocator)` plus
  `provider_adapter_begin`, `provider_adapter_begin_builder`,
  `provider_adapter_cancel`, `provider_adapter_pending`,
  `provider_adapter_destroy`. Init returns `Transport_Error.Not_Configured`
  when no provider is available.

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
runtime must supply the matching JS import module or instantiate fails.

### Manifest V3 service workers

Bundle the WASM binary, `odin.js` and `host.js` with the extension. The
tested Odin runtime assigns `window.odin` at load time. In a classic
service worker, set up that name before loading the scripts:

```js
globalThis.window = globalThis;
importScripts("odin.js", "host.js");
```

Use the host integration above inside the worker, with the packaged
WASM bytes. The example page's `loader.js` requires a DOM. Pass
`provider: null` to disable provider lookup, or supply a trusted
provider explicitly. A page's injected provider is outside the worker.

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
- EIP-1193 has no request abort, so `provider_adapter_cancel` drops the id and
  ignores the eventual promise result while the wallet request continues.
  WebSocket cancellation removes an unsent queued frame; an already-sent
  request's late reply is ignored.
- A malformed WebSocket frame or oversized WS frame closes the channel and
  fails all pending requests on that adapter. Fetch/provider frames are
  isolated per request.
- Only `js_wasm32` builds include adapter code. Native targets type-check the
  package as empty; use `Mock_Transport`/`Custom_Transport` in `evm/rpc` there.
- `host.js` reads request bytes from wasm views that fetch/parse/send APIs
  consume synchronously; do not retain those views. Response bytes are copied
  once into Odin-owned transfer storage and freed by the exported callback.

## Files

| File | Purpose |
| --- | --- |
| `adapter.odin` | Shared options, callback, bounded session core, stale-safe delivery, fail-all |
| `bridge.odin` | JS ABI declarations, route registry, exported event entry points, transfer alloc/free |
| `fetch.odin` | Fetch adapter |
| `ws.odin` | WebSocket adapter, frame id routing, close/reconnect handling |
| `provider.odin` | Optional injected EIP-1193 provider adapter |
| `host.js` | Dependency-free native fetch/WebSocket/provider bridge (no DOM, no secrets) |
| `README.md` | This document |

## Run and test

See [`examples/evm_browser/README.md`](../../../../../examples/evm_browser/README.md)
for a complete `js_wasm32` sample, local Node fixture server and runtime test
commands.
