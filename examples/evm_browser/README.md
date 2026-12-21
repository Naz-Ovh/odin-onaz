# evm_browser

End-to-end `js_wasm32` sample for `onaz:chain/evm/rpc/browser`. It exercises
Fetch, WebSocket and optional injected EIP-1193 provider adapters against
local fixtures only. No live chain, wallet, network service or secret is used.

The default build is the original lightweight sample (22 jobs with the fixture
provider, 18 without). Typed reads, signed EIP1559 lifecycle and pushed-head
receipt checks are an additive compile-time opt-in built with `--with-client`
(27/23 jobs). `api.odin` is excluded from the default module by the build
overlay and all client references are inside `when EVMB_CLIENT`, so default
state, imports, module size and initial memory stay unchanged.

## Files

| File | Purpose |
| --- | --- |
| `main.odin` (`#+build js`) | Sample driver using all three adapters, cancellation, limits, reconnect and provider checks |
| `api.odin` (`#+build js`) | Opt-in `--with-client` typed reads, signed EIP1559 lifecycle and pushed-head receipt handoff |
| `main_native.odin` (`#+build !js`) | Native-safe entry point for the repository gate |
| `host_bridge` | `../lib/chain/evm/rpc/browser/host.js` (shared JS bridge) |
| `fixture_server.cjs` | Dependency-free local HTTP + WebSocket JSON-RPC fixture and static server |
| `fixture_evm.cjs` | Deterministic ERC20, fee, receipt and signed EIP1559 fixture values |
| `loader.js`, `index.html` | Browser sample page; no secrets or external deps |
| `run_node.cjs` | Node runtime test using Odin's `core/sys/wasm/js/odin.js` runtime |
| `build_wasm.cjs` | Builds the sample with a test-file overlay; `--with-client` includes `api.odin` |

## Prerequisites

- Odin `dev-2026-12+` on `PATH` (or set `ODIN_ROOT`).
- Node.js 22+ (tested on Node 26) for the local fixture server, runtime test
  and build helper. `fetch`, `WebSocket` and `AbortController` are native
  globals; no npm packages are installed.

## Build

Default lightweight sample (`EVMB_CLIENT=false`, `api.odin` overlaid out):

```sh
node examples/evm_browser/build_wasm.cjs
node examples/evm_browser/build_wasm.cjs --strict
node examples/evm_browser/build_wasm.cjs --strict --out:/tmp/opencode/evm_browser.wasm
```

Opt-in client integration (`EVMB_CLIENT=true`, includes `api.odin`):

```sh
node examples/evm_browser/build_wasm.cjs --strict --with-client --out:/tmp/opencode/evm_browser_client.wasm
```

Default output is `examples/evm_browser/evm_browser.wasm` (git-ignored). Use
separate `--out` paths to keep both mode binaries independently testable.

## Run in a browser

Default lightweight module:

```sh
node examples/evm_browser/fixture_server.cjs
# open the printed http://127.0.0.1:<port>/ URL
# optional provider adapter exercise: append ?provider=fixture
```

The default page logs `completed=18` without the provider query and
`completed=22` with `?provider=fixture`.

Opt-in client module (serve it through the same fixture server with `--wasm`):

```sh
node examples/evm_browser/fixture_server.cjs --wasm /tmp/opencode/evm_browser_client.wasm
# open the printed URL; logged result: completed=23 without query, 27 with ?provider=fixture
```

The fixture server serves the page, wasm, `odin.js`, `host.js`, `/rpc`,
`/rpc-big`, `/rpc-status500` and a local `/ws` WebSocket endpoint. It binds
`127.0.0.1` only. The sample loader uses the local fixture provider only with
explicit opt-in `?provider=fixture`. It never reads or auto-uses a live
`window.ethereum` wallet provider; without the query it passes `provider: null`
to the host bridge and verifies `provider_adapter_init` returns
`Not_Configured`.

Existing `?fetch=`, `?fetchBig=`, `?fetch500=` and `?ws=` URL overrides keep
working for the default fetch/WebSocket checks, including custom non-loopback
URLs. Signed lifecycle traffic is separate: the loader derives `URL_TX` only
from the same-origin loopback `/rpc` path and returns no signed URL on
non-loopback origins. Only when the opt-in module reads `URL_TX` does the
sample's JS host wiring install a fetch wrapper for that exact fixture URL;
the wrapper forces `redirect: "error"` before calling fetch so a 307/308
cannot forward the signed POST. Unrelated URLs and default-mode fetches get
no wrapper and are untouched. This boundary covers fetch redirects from the
exact fixture `tx_url` only; provider/WebSocket traffic and page code that
replaces `fetch` before opt-in activation are outside it. The Node runner
passes its local loopback fixture `txUrl` over `URL_TX` only when
`--with-client` is used.

## Run the Node runtime test

Default lightweight module (expects 22/18 jobs):

```sh
node examples/evm_browser/run_node.cjs examples/evm_browser/evm_browser.wasm
node examples/evm_browser/run_node.cjs --no-provider examples/evm_browser/evm_browser.wasm
```

Opt-in client module (expects 27/23 jobs and exact wire/hash assertions):

```sh
node examples/evm_browser/run_node.cjs --with-client /tmp/opencode/evm_browser_client.wasm
node examples/evm_browser/run_node.cjs --with-client --no-provider /tmp/opencode/evm_browser_client.wasm
```

The runner starts the local fixture server, loads Odin's
`core/sys/wasm/js/odin.js`, injects `onaz_rpc_bridge` from `host.js` and a
fixture provider, runs the sample, asserts all expected jobs pass, then checks
the fixture observed HTTP requests, a fetch abort, WebSocket
reconnects/messages, server-side closes and provider calls. It also checks that
`loader.js` has no implicit live-provider lookup and keeps signed transaction
URLs loopback-only. In `--with-client` mode, additional assertions check typed
`eth_call` traffic, `eth_feeHistory`, exactly one `eth_sendRawTransaction` with
the exact `fixture_evm.cjs` wire bytes, two `eth_getTransactionReceipt` calls,
and that signed lifecycle methods never reach the provider. `--no-provider`
verifies that `provider_adapter_init` returns `Not_Configured`.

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
node examples/evm_browser/build_wasm.cjs --check --strict --with-client
VET="-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"
odin check lib/chain/evm/rpc/browser -collection:onaz=lib -no-entry-point $=VET
odin check examples/evm_browser -collection:onaz=lib $=VET
```

The `js_wasm32` check uses the overlay to exclude `*_test.odin` files, and the
default build overlay also excludes `api.odin`; the native checks cover the
empty `#+build js` package and `main_native.odin`.

## What the sample covers

Default sample (22/18 jobs):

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

Additive opt-in (`--with-client`, values in `fixture_evm.cjs`; adds 5 jobs in
both modes, bringing 22/18 to 27/23):

- Typed reads via the loopback fetch adapter: `client.async_balance_request`
  and `async_erc20_balance_request` decode `10^18` with
  `async_balance_result` / `async_erc20_balance_result`; malformed ERC20 fixture
  result `0x1234` is rejected with `types.Error.Invalid_Length`.
- Signed EIP1559 lifecycle: `async_tx_start`, `async_tx_begin_host`,
  `async_tx_on_sent`, `async_tx_on_reply`, `async_tx_approval_view` and
  `async_tx_approve` fill from fixtures (chain 31337, nonce 42, gas 21000,
  2 gwei priority, 4 gwei max fee), sign with the public Anvil test key #0,
  submit `eth_sendRawTransaction` only to the loopback fixture through fetch,
  and verify the exact signed wire bytes and hash. The returned hash is handed
  to `Receipt_Tracker` in Push mode; a deterministic synthetic pushed head
  triggers the second receipt request and confirms block 16 without timers or
  polling.

## Resource baseline

Original default lightweight build measurement on Linux with Node 26.14.0 and
Odin `dev-2026-12-nightly:709b1cf` (fixture provider mode: 22 jobs, 25 requests
= 7 HTTP + 13 WebSocket messages + 5 provider calls; five runs, median values):

| Metric | Default value |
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

Additive `--with-client` opt-in measurement (same host and toolchain, three
sequential runs per mode, median values with ranges in parentheses). Strict
wasm module size is 1,211,320 bytes versus 554,832 bytes for the original
default module (adds client/signer/crypto closure and 518 lines of opt-in code).

| Metric | Opt-in provider mode (27 jobs) | Opt-in `--no-provider` (23 jobs) |
| --- | --- | --- |
| Requests | 37 = 19 HTTP + 13 WS + 5 provider | 32 = 19 HTTP + 13 WS |
| Wall time | ~278 ms (275–282) | ~280 ms (271–287) |
| Process CPU (user + system) | ~237 ms (209–240) | ~253 ms (206–270) |
| WASM linear memory before/after | 1,376,256 / 1,441,792 bytes | same |
| Node process RSS before/after | ~60.9 / ~87.6 MB | ~60.9 / ~86.9 MB |

Initial linear memory in the opt-in build is 262,144 bytes (four 64 KiB pages)
above the default baseline (1,114,112 → 1,376,256 bytes); growth during the
run itself remains one page (65,536 bytes, 1,376,256 → 1,441,792 bytes).
The default module keeps its original 22/18 behavior, state, imports, size and
initial memory.

## Limitations

See the package README at
[`lib/chain/evm/rpc/browser/README.md`](../../lib/chain/evm/rpc/browser/README.md).
The default sample includes no live RPC, secrets, wallet signing, subscriptions,
retries or timeouts. The opt-in `--with-client` mode adds only the public Anvil
test key #0 and loopback signed fixture tests; no live RPC, real wallet,
provider signing, funds or polling timeouts are used.
