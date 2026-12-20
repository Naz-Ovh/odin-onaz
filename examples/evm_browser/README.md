# evm_browser

End-to-end `js_wasm32` sample for `onaz:chain/evm/rpc/browser`. It exercises
Fetch, WebSocket and optional injected EIP-1193 provider adapters against
local fixtures only. No live chain, wallet, network service or secret is used.

## Files

| File | Purpose |
| --- | --- |
| `main.odin` (`#+build js`) | Sample driver using all three adapters, cancellation, limits, reconnect and provider checks |
| `main_native.odin` (`#+build !js`) | Native-safe entry point for the repository gate |
| `host_bridge` | `../lib/chain/evm/rpc/browser/host.js` (shared JS bridge) |
| `fixture_server.cjs` | Dependency-free local HTTP + WebSocket JSON-RPC fixture and static server |
| `loader.js`, `index.html` | Browser sample page; no secrets or external deps |
| `run_node.cjs` | Node runtime test using Odin's `core/sys/wasm/js/odin.js` runtime |
| `build_wasm.cjs` | Builds the sample with a test-file overlay (required because imported packages have `*_test.odin`) |

## Prerequisites

- Odin `dev-2026-12+` on `PATH` (or set `ODIN_ROOT`).
- Node.js 22+ (tested on Node 26) for the local fixture server, runtime test
  and build helper. `fetch`, `WebSocket` and `AbortController` are native
  globals; no npm packages are installed.

## Build

```sh
node examples/evm_browser/build_wasm.cjs
# optional strict build:
node examples/evm_browser/build_wasm.cjs --strict
# custom output:
node examples/evm_browser/build_wasm.cjs --out:/tmp/opencode/evm_browser.wasm
```

Default output is `examples/evm_browser/evm_browser.wasm` (git-ignored).

## Run in a browser

```sh
node examples/evm_browser/fixture_server.cjs
# open the printed http://127.0.0.1:<port>/ URL
# optional provider adapter exercise: append ?provider=fixture
```

The fixture server serves the page, wasm, `odin.js`, `host.js`, `/rpc`,
`/rpc-big`, `/rpc-status500` and a local `/ws` WebSocket endpoint. It binds
`127.0.0.1` only. The page logs:

```text
result: ok=1 completed=22 failed=0
```

The sample loader uses the local fixture provider only with explicit opt-in
`?provider=fixture`. It never reads or auto-uses a live `window.ethereum`
wallet provider; without the query it passes `provider: null` to the host
bridge, verifies `provider_adapter_init` returns `Not_Configured`, and
completes 18 fetch + WebSocket jobs.

## Run the Node runtime test

Build first, then:

```sh
node examples/evm_browser/run_node.cjs examples/evm_browser/evm_browser.wasm
# fetch + WebSocket only (provider adapter absence path):
node examples/evm_browser/run_node.cjs --no-provider examples/evm_browser/evm_browser.wasm
```

The runner starts the local fixture server, loads Odin's
`core/sys/wasm/js/odin.js`, injects `onaz_rpc_bridge` from `host.js` and a
fixture provider, runs the sample, asserts all 22 jobs pass, then checks the
fixture observed HTTP requests, a fetch abort, WebSocket reconnects/messages,
server-side closes and provider calls. It also checks that `loader.js` has no
implicit live-provider lookup. `--no-provider` expects 18 jobs and verifies
that `provider_adapter_init` returns `Not_Configured` when no provider exists.

The runner prints a resource/CPU baseline on every run:

```text
evm_browser: baseline wall_ms=... cpu_user_ms=... cpu_system_ms=...
cpu_total_ms=... cpu_us_per_request=... requests=...
wasm_memory_before=... wasm_memory_after=... wasm_growth=...
process_rss_before=... process_rss_after=...
```

Strict local check commands used for the sample and package:

```sh
node examples/evm_browser/build_wasm.cjs --check --strict
VET="-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"
odin check lib/chain/evm/rpc/browser -collection:onaz=lib -no-entry-point $=VET
odin check examples/evm_browser -collection:onaz=lib $=VET
```

The `js_wasm32` check uses the same `*_test.odin` overlay as the build helper
because imported packages ship native test files; the native checks cover the
empty `#+build js` package and `main_native.odin`.

## What the sample covers

- Bounds: response/pending options above `max(i32)` return
  `Decode_Error.Overflow` before allocating or opening a channel.
- Fetch: concurrent out-of-order replies, JSON-RPC error object parsing,
  delayed cancellation with abort reaching the fixture, stale reply ignored,
  HTTP 500 -> `Http_Status`, response over limit -> `Response_Too_Large`.
- WebSocket: notification frames ignored, concurrent out-of-order replies,
  delayed cancellation with late reply ignored, server close -> `Ws_Failed`,
  lazy reconnect, response over limit -> `Response_Too_Large`.
- WebSocket fail-all: two pending requests fail when the socket closes while
  the first callback destroys the adapter; the second callback still runs and
  the deferred release completes after fan-out.
- WebSocket malformed frames: id-less malformed object, id-less non-string
  method, and invalid JSON each close/unregister the JS channel before failing
  the request; the next request reconnects cleanly.
- Provider: concurrent out-of-order replies, delayed cancellation with late
  promise ignored, rejection mapped to `Rpc_Error` code 4001, absence ->
  `Not_Configured`.

## Resource baseline

Local measurement on Linux with Node 26.14.0 and Odin
`dev-2026-12-nightly:709b1cf` (fixture provider mode: 22 jobs, 25 requests =
7 HTTP + 13 WebSocket messages + 5 provider calls; five runs, median values):

| Metric | Value |
| --- | --- |
| Wall time | ~256 ms (includes fixture delays of 20–220 ms) |
| Process CPU (user + system) | ~136 ms total, ~5.4 ms per request |
| WASM linear memory before/after | 1,114,112 / 1,179,648 bytes (64 KiB growth) |
| Node process RSS before/after | ~59.7 MB / ~82.5 MB |

Process CPU and RSS include the same-process fixture server, Node native
`fetch`/`WebSocket`, JSON fixture work and Odin's `odin.js` runtime as well as
the WASM module. The measured WASM memory growth is linear-memory pages after
shutdown (the wasm allocator frees internally but does not release pages back
to the runtime). Run `run_node.cjs` to reproduce the baseline on the current
machine; the test guards the observed request counts and bounds WASM growth
below 16 MiB.

## Limitations

See the package README at
[`lib/chain/evm/rpc/browser/README.md`](../../lib/chain/evm/rpc/browser/README.md).
No live RPC, secrets, wallet signing, subscriptions, retries or timeouts are
included.
